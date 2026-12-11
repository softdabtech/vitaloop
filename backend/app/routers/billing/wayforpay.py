"""WayForPay checkout + webhook for the UA cabinet's Premium plan.

See app/services/wayforpay_service.py for the signature/payload logic this
router only wires up to HTTP. Kept deliberately thin: no subscription-state
decisions live here beyond "is this webhook's signature valid and is the
status Approved" -- everything else is in the service module so it stays
unit-testable without a live request.
"""
from __future__ import annotations

import logging

from fastapi import APIRouter, Depends, HTTPException, Request
from pydantic import BaseModel

from app.dependencies import get_current_user
from app.services import supabase_service as svc
from app.services import wayforpay_service as wfp

logger = logging.getLogger("uvicorn.error")

router = APIRouter(prefix="/wayforpay", tags=["billing"])


class CheckoutRequest(BaseModel):
    plan: str  # "monthly" | "yearly"


def _assert_ua_origin(request: Request) -> None:
    """WayForPay checkout is exclusive to ua.vitaloop.today.

    Webhooks intentionally do not use this check: they are signed
    server-to-server calls from WayForPay, not browser requests.
    """
    origin = (request.headers.get("origin") or "").lower()
    if origin and "ua.vitaloop.today" not in origin:
        raise HTTPException(status_code=403, detail="WayForPay checkout is available only for the Ukrainian service")


@router.post("/checkout")
async def create_checkout(
    body: CheckoutRequest,
    request: Request,
    current_user: dict = Depends(get_current_user),
):
    """Returns the signed field set the UA Subscription page passes to
    wayforpay.run(). The secret key itself never leaves the backend --
    only merchantSignature, already computed with it, goes to the client."""
    _assert_ua_origin(request)
    user_id = current_user.get("sub")
    email = str(current_user.get("email") or "").strip()
    if not email:
        raise HTTPException(status_code=400, detail="Account has no email on file")

    try:
        payload = wfp.build_purchase_payload(
            user_id=user_id,
            plan=body.plan,
            client_email=email,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc

    # Reserve an immutable order BEFORE returning the signed merchant request.
    # On DB error the client receives no valid checkout payload.
    try:
        await svc._run(
            lambda: svc._get_supabase().table("wayforpay_checkout_orders")
            .insert({
                "order_reference": payload["orderReference"],
                "user_id": str(user_id),
                "plan": body.plan,
                "amount": payload["amount"],
                "currency": payload["currency"],
                "merchant_account": payload["merchantAccount"],
            }).execute()
        )
    except Exception as exc:
        logger.error("wayforpay_checkout_reservation_failed type=%s", type(exc).__name__)
        raise HTTPException(status_code=503, detail="Billing order could not be registered") from exc

    logger.info(
        "wayforpay_checkout_created user_id=%s plan=%s orderReference=%s",
        user_id, body.plan, payload["orderReference"],
    )
    return payload


@router.post("/webhook")
async def wayforpay_webhook(request: Request):
    """WayForPay's serviceUrl target. Public by design (WayForPay calls
    this directly, with no user session) -- authenticity comes entirely
    from verify_webhook_signature(), not from auth middleware. WayForPay
    retries for up to 4 days if it doesn't get back the exact ack shape
    build_webhook_ack() returns, so every path below -- including rejected
    ones -- must still return a well-formed ack for a request whose
    orderReference we can at least read, or WayForPay will keep hammering
    this endpoint for the same event."""
    try:
        payload = await request.json()
    except Exception:
        logger.warning("wayforpay_webhook_invalid_json")
        raise HTTPException(status_code=400, detail="Invalid JSON")

    order_reference = str(payload.get("orderReference") or "")

    if not wfp.verify_webhook_signature(payload):
        logger.warning(
            "wayforpay_webhook_signature_mismatch orderReference=%s", order_reference,
        )
        # Do not ack an unsigned/forged payload -- let it be retried (or
        # investigated) rather than silently accepted.
        raise HTTPException(status_code=400, detail="Invalid signature")

    transaction_status = str(payload.get("transactionStatus") or "")
    if transaction_status != wfp.APPROVED_STATUS:
        logger.info("wayforpay_webhook_non_approved orderReference=%s status=%s", order_reference, transaction_status)
        return wfp.build_webhook_ack(order_reference)

    # Crucial: the callback's user/plan/regularMode/recToken are NOT signing
    # authorities. Only the immutable, server-recorded checkout order is.
    try:
        amount = wfp.require_valid_amount(payload.get("amount"))
        result = await svc._run(
            lambda: svc._get_supabase().rpc(
                "finalize_wayforpay_initial_payment",
                {
                    "p_order_reference": order_reference,
                    "p_amount": str(amount),
                    "p_currency": str(payload.get("currency") or ""),
                    "p_merchant_account": str(payload.get("merchantAccount") or ""),
                },
            ).execute()
        )
        outcome = str(result.data or "")
    except ValueError as exc:
        raise HTTPException(status_code=400, detail="Invalid payment amount") from exc
    except Exception as exc:
        logger.error("wayforpay_webhook_finalization_failed type=%s", type(exc).__name__)
        # A transient storage failure is retryable; never acknowledge a write
        # that cannot be shown to have committed.
        raise HTTPException(status_code=503, detail="Payment confirmation temporarily unavailable") from exc

    if outcome not in {"applied", "already_processed"}:
        logger.warning("wayforpay_webhook_order_rejected outcome=%s orderReference=%s", outcome[:48],order_reference)
        raise HTTPException(status_code=409, detail="Unknown or inconsistent payment order")

    logger.info("wayforpay_webhook_verified orderReference=%s outcome=%s", order_reference, outcome)
    return wfp.build_webhook_ack(order_reference)



@router.post("/cancel")
async def cancel_subscription(request: Request, current_user: dict = Depends(get_current_user)):
    """Stops future recurring charges for the caller's WayForPay
    subscription. Never touches current access -- WayForPay's REMOVE call
    only stops the *next* scheduled charge, so this sets
    cancel_at_period_end=True and leaves status='active' until
    current_period_end actually passes (same UX the pre-existing
    mailto-cancel flow already promised: "keep Premium through the end of
    your current billing period")."""
    _assert_ua_origin(request)
    user_id = current_user.get("sub")
    active_sub = await svc.get_user_active_subscription(user_id)

    if not active_sub:
        raise HTTPException(status_code=404, detail="No active subscription found")

    if active_sub.get("billing_provider") != "wayforpay" or not active_sub.get("wayforpay_order_reference"):
        # Manually-activated or Stripe-era rows have nothing for WayForPay's
        # REMOVE call to act on -- the frontend falls back to the existing
        # email flow for these, this endpoint is WayForPay-subscriptions only.
        raise HTTPException(status_code=400, detail="This subscription is not managed by WayForPay")

    order_reference = active_sub["wayforpay_order_reference"]

    try:
        await wfp.remove_regular_payment(order_reference)
    except RuntimeError as exc:
        logger.error("wayforpay_cancel_failed user_id=%s orderReference=%s error=%s", user_id, order_reference, exc)
        raise HTTPException(status_code=502, detail=f"Could not cancel with WayForPay: {exc}") from exc

    await svc.upsert_user_subscription_row(
        user_id,
        plan_name=active_sub.get("plan_name") or "personal",
        status="active",
        current_period_end=active_sub.get("current_period_end"),
        cancel_at_period_end=True,
        billing_provider="wayforpay",
        wayforpay_order_reference=order_reference,
    )

    logger.info("wayforpay_cancel_succeeded user_id=%s orderReference=%s", user_id, order_reference)
    return {"status": "cancelled", "cancel_at_period_end": True, "current_period_end": active_sub.get("current_period_end")}
