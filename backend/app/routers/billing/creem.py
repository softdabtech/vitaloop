"""Creem checkout, customer portal, and signed webhook endpoints.

Creem's hosted checkout owns all card handling. VITALOOP only sends the
minimum account/billing metadata needed to connect a payment to an existing
user; health data is never included in a checkout or webhook request.
"""
from __future__ import annotations

import hashlib
import hmac
import json
import time
from datetime import datetime, timezone
import logging
from typing import Any, Optional
from urllib.parse import urlparse

import httpx
from fastapi import APIRouter, Depends, HTTPException, Request, status
from pydantic import BaseModel

from app.config import settings
from app.dependencies import get_current_user
from app.services import supabase_service as svc

logger = logging.getLogger("uvicorn.error")
router = APIRouter(prefix="/creem", tags=["billing"])


class CheckoutRequest(BaseModel):
    # One of the three canonical paid tiers. The old Premium-only checkout
    # is not accepted for new purchases because its Creem products are archived.
    tier: str
    plan: str  # monthly | yearly


def _product_id_for(tier: str, plan: str) -> str:
    products = {
        ("essential", "monthly"): settings.creem_essential_monthly_product_id,
        ("essential", "yearly"): settings.creem_essential_annual_product_id,
        ("biohacker", "monthly"): settings.creem_biohacker_monthly_product_id,
        ("biohacker", "yearly"): settings.creem_biohacker_annual_product_id,
        ("nutritionist", "monthly"): settings.creem_nutritionist_monthly_product_id,
        ("nutritionist", "yearly"): settings.creem_nutritionist_annual_product_id,
    }
    product_id = products.get((tier, plan))
    if not product_id:
        raise HTTPException(status_code=400, detail="Unknown or unavailable subscription plan")
    return product_id


def _safe_success_url(request: Request, tier: str = "") -> str:
    """Return only to an allowlisted EN cabinet; tier is navigation-only."""
    origin = (request.headers.get("origin") or "").rstrip("/")
    allowed = {item.rstrip("/") for item in settings.origins_list}
    if origin in allowed and urlparse(origin).scheme == "https":
        target = origin
    else:
        target = settings.end_user_app_base_url.rstrip("/")
    # A tier expectation prevents an old, still-active subscription from
    # redirecting before the newly purchased tier has been verified.
    suffix = f"&expect_tier={tier}" if tier in {"essential", "biohacker", "nutritionist"} else ""
    return f"{target}/subscription?upgraded=true{suffix}"


def _reject_ua_origin(request: Request) -> None:
    """Creem is international-only; UA checkout is owned by WayForPay."""
    origin = (request.headers.get("origin") or "").lower()
    if "ua.vitaloop.today" in origin:
        raise HTTPException(status_code=403, detail="Creem checkout is unavailable for the Ukrainian service")


async def _creem_request(method: str, path: str, *, payload: Optional[dict[str, Any]] = None) -> dict[str, Any]:
    if not settings.creem_api_key:
        raise HTTPException(status_code=503, detail="Billing is not configured")
    try:
        async with httpx.AsyncClient(timeout=20.0) as client:
            response = await client.request(
                method,
                f"{settings.creem_api_base_url.rstrip('/')}/v1{path}",
                headers={"x-api-key": settings.creem_api_key},
                json=payload,
            )
    except httpx.HTTPError as exc:
        logger.error("creem_api_transport_error path=%s error=%r", path, exc)
        raise HTTPException(status_code=502, detail="Could not reach the billing provider") from exc

    if response.is_error:
        logger.error("creem_api_error path=%s status=%s", path, response.status_code)
        raise HTTPException(status_code=502, detail="Billing provider rejected the request")
    try:
        return response.json()
    except ValueError as exc:
        logger.error("creem_api_invalid_json path=%s", path)
        raise HTTPException(status_code=502, detail="Billing provider returned an invalid response") from exc


@router.post("/checkout")
async def create_checkout(
    body: CheckoutRequest,
    request: Request,
    current_user: dict = Depends(get_current_user),
):
    """Create a hosted Creem checkout for the authenticated VITALOOP user."""
    user_id = str(current_user.get("sub") or "").strip()
    _reject_ua_origin(request)
    email = str(current_user.get("email") or "").strip()
    if not user_id or not email:
        raise HTTPException(status_code=400, detail="Account identity is incomplete")

    product_id = _product_id_for(body.tier, body.plan)
    # Only first-time subscribers qualify for the 3-day trial. An existing
    # paid or former trial subscription must never receive another trial.
    history = await svc.get_user_subscription_history(user_id)
    trial_eligible = not any(
        str(row.get("plan_name") or "").strip().lower() not in {"", "free"}
        for row in history
    )
    checkout_payload = {
        "product_id": product_id,
        # Dedupe accidental repeated clicks for five minutes, but allow a
        # genuinely new checkout on a later visit (including future renewals).
        "request_id": f"vitaloop:{user_id}:{body.tier}:{body.plan}:{int(time.time() // 300)}",
        "customer": {"email": email},
        "success_url": _safe_success_url(request, body.tier),
        "metadata": {"vitaloop_user_id": user_id, "tier": body.tier, "plan": body.plan},
        "custom_fields": [{
            "type": "checkbox",
            "key": "termsAccepted",
            "label": "Terms acceptance",
            "optional": False,
            "checkbox": {
                "label": "I agree to the [VITALOOP Terms](https://vitaloop.today/terms/), [Privacy Policy](https://vitaloop.today/privacy-policy/), [Refund Policy](https://vitaloop.today/refund-policy/), and [Creem Buyer Terms](https://www.creem.io/buyer-terms)",
            },
        }],
    }
    if trial_eligible:
        # Supported by Creem's per-checkout trial option; card collection is
        # managed by Creem, never by VITALOOP.
        checkout_payload["trial_period_days"] = 3
    checkout = await _creem_request("POST", "/checkouts", payload=checkout_payload)
    checkout_url = checkout.get("checkout_url")
    if not checkout_url:
        logger.error("creem_checkout_missing_url user_id=%s", user_id)
        raise HTTPException(status_code=502, detail="Billing provider did not return a checkout URL")
    logger.info("creem_checkout_created user_id=%s tier=%s plan=%s checkout_id=%s", user_id, body.tier, body.plan, checkout.get("id"))
    return {"checkout_url": checkout_url}


@router.post("/portal")
async def create_customer_portal(
    request: Request,
    current_user: dict = Depends(get_current_user),
):
    """Return Creem's hosted billing portal for an active Creem customer."""
    _reject_ua_origin(request)
    active_sub = await svc.get_user_active_subscription(str(current_user.get("sub") or ""))
    if not active_sub or active_sub.get("billing_provider") != "creem" or not active_sub.get("creem_customer_id"):
        raise HTTPException(status_code=404, detail="No Creem subscription found")
    portal = await _creem_request("POST", "/customers/billing", payload={
        "customer_id": active_sub["creem_customer_id"],
    })
    portal_url = portal.get("customer_portal_link")
    if not portal_url:
        raise HTTPException(status_code=502, detail="Billing provider did not return a portal URL")
    return {"portal_url": portal_url}


def _verify_signature(raw_body: bytes, signature: str) -> bool:
    if not signature or not settings.creem_webhook_secret:
        return False
    expected = hmac.new(settings.creem_webhook_secret.encode("utf-8"), raw_body, hashlib.sha256).hexdigest()
    return hmac.compare_digest(expected, signature)


def _entity_id(value: Any) -> str:
    return str(value.get("id") or "") if isinstance(value, dict) else str(value or "")


def _plan_for_product(product_id: str) -> Optional[str]:
    if not product_id:
        return None
    product_map = {
        settings.creem_essential_monthly_product_id: "essential",
        settings.creem_essential_annual_product_id: "essential",
        settings.creem_biohacker_monthly_product_id: "biohacker",
        settings.creem_biohacker_annual_product_id: "biohacker",
        settings.creem_nutritionist_monthly_product_id: "nutritionist",
        settings.creem_nutritionist_annual_product_id: "nutritionist",
    }
    # Remove unset keys. Empty ID must never accidentally map to a paid tier.
    product_map.pop("", None)
    if product_id in product_map:
        return product_map[product_id]
    if product_id in {settings.creem_monthly_product_id, settings.creem_annual_product_id}:
        # Old archived Premium: only existing, previously owned subscriptions
        # may be renewed/cancelled under legacy biohacker entitlement.
        return "personal"
    return None


async def _ensure_paid_nutritionist_workspace(user_id: str) -> None:
    """Provision the practitioner's own profile after verified paid access.

    This does NOT create clients, assignments, or consent grants. A unique
    practitioners.user_id DB constraint prevents duplicate profiles.
    """
    from uuid import UUID
    from app.services.crm_service import PractitionerService

    service = PractitionerService()
    subject = UUID(user_id)
    record = await service.get_practitioner_for_user(subject)
    if record:
        await service.reconcile_entitled_capacity(subject, record)
        return
    try:
        await service.create_practitioner(
            user_id=subject,
            specialization="nutrition",
            bio=None,
            max_clients=10,
        )
    except Exception:
        # Concurrent valid deliveries can race on the unique user_id. Accept
        # only if the required record now actually exists.
        record = await service.get_practitioner_for_user(subject)
        if record:
            await service.reconcile_entitled_capacity(subject, record)
            return
        raise


async def _apply_paid_subscription(payload: dict[str, Any], *, trialing: bool = False) -> None:
    product = payload.get("product") or {}
    subscription = payload.get("subscription") or payload
    customer = payload.get("customer") or {}
    metadata = payload.get("metadata") or subscription.get("metadata") or {}
    product_id = _entity_id(product)
    subscription_id = _entity_id(subscription)
    presented_user = str(metadata.get("vitaloop_user_id") or "")
    existing = await svc.get_subscription_by_creem_subscription_id(subscription_id) if subscription_id else None

    # Never rebind an already-owned subscription to another user's metadata.
    if existing and presented_user and presented_user != str(existing.get("user_id") or ""):
        logger.error("creem_webhook_user_binding_mismatch subscription_id=%s", subscription_id)
        return
    user_id = str((existing or {}).get("user_id") or presented_user)
    plan_name = _plan_for_product(product_id)
    legacy_product = bool(product_id and product_id in {
        settings.creem_monthly_product_id, settings.creem_annual_product_id,
    })
    if legacy_product and not existing:
        logger.warning("creem_legacy_product_no_existing_subscription subscription_id=%s", subscription_id)
        return
    # An existing subscription is the only safe fallback for events where the
    # provider omitted product; never infer a plan from arbitrary metadata.
    if not plan_name and existing:
        plan_name = str(existing.get("plan_name") or "")
    if not user_id or not plan_name or not subscription_id:
        logger.warning("creem_webhook_unmatched_paid_subscription subscription_id=%s product_id=%s", subscription_id, product_id)
        if trialing:
            # An out-of-order trial event must be retried, not acknowledged.
            raise HTTPException(status_code=503, detail="Trial event cannot be associated with an account")
        return

    period_end = subscription.get("current_period_end_date")
    # A checkout.completed payload often has no paid-through date. Do not
    # create an effectively indefinite active subscription from that event;
    # subscription.paid carries the actual server-side billing period.
    if not period_end:
        # A trial checkout may complete before Creem sends subscription.trialing.
        # Persist the signed checkout's user/subscription binding without granting
        # access: provider-managed entitlement requires a valid period end.
        # The later signed subscription.trialing event can now resolve its owner
        # even when Creem omits user metadata on subscription events.
        if trialing and presented_user and not existing:
            await svc.upsert_user_subscription_row(
                user_id,
                plan_name=plan_name,
                status="trialing",
                billing_provider="creem",
                creem_customer_id=_entity_id(customer),
                creem_subscription_id=subscription_id,
                creem_product_id=product_id,
            )
            logger.info("creem_trial_pending_period_linked subscription_id=%s", subscription_id)
            return
        if trialing:
            # A trial without a provider-authoritative expiry grants no access.
            # If no checkout binding exists yet, retry this event.
            if not existing:
                raise HTTPException(status_code=503, detail="Trial period is not available yet")
            return
        logger.warning("creem_paid_event_missing_period subscription_id=%s", subscription_id)
        return
    try:
        end_dt = datetime.fromisoformat(str(period_end).replace("Z", "+00:00"))
        if end_dt.tzinfo is None:
            raise ValueError("naive timestamp")
    except (ValueError, TypeError):
        logger.warning("creem_paid_event_invalid_period subscription_id=%s", subscription_id)
        return

    if trialing and existing and str(existing.get("status") or "").lower() == "active":
        # Delayed trial notifications cannot demote an already paid renewal.
        return
    existing_end = (existing or {}).get("current_period_end")
    if existing_end:
        try:
            old_dt = datetime.fromisoformat(str(existing_end).replace("Z", "+00:00"))
            if old_dt.tzinfo is None:
                old_dt = old_dt.replace(tzinfo=timezone.utc)
            # Delayed or duplicate paid webhooks must not shorten a newer
            # paid period or clear a cancellation marker on the same period.
            if end_dt <= old_dt:
                logger.info("creem_paid_event_not_newer subscription_id=%s", subscription_id)
                if plan_name == "nutritionist" and end_dt > datetime.now(timezone.utc):
                    await _ensure_paid_nutritionist_workspace(user_id)
                return
        except (ValueError, TypeError):
            pass

    await svc.upsert_user_subscription_row(
        user_id,
        plan_name=plan_name,
        status="trialing" if trialing else "active",
        current_period_start=subscription.get("current_period_start_date"),
        current_period_end=period_end,
        cancel_at_period_end=False,
        billing_provider="creem",
        creem_customer_id=_entity_id(customer),
        creem_subscription_id=subscription_id,
        creem_product_id=product_id,
    )
    if plan_name == "nutritionist" and end_dt > datetime.now(timezone.utc):
        await _ensure_paid_nutritionist_workspace(user_id)


async def _apply_cancellation(payload: dict[str, Any]) -> None:
    subscription_id = _entity_id(payload)
    existing = await svc.get_subscription_by_creem_subscription_id(subscription_id)
    if not existing:
        logger.warning("creem_webhook_unmatched_cancellation subscription_id=%s", subscription_id)
        return
    # Creem supplies the paid-through date. Keep the row active until that
    # date so entitlement resolution honours the remaining paid access.
    await svc.upsert_user_subscription_row(
        str(existing["user_id"]),
        plan_name=str(existing.get("plan_name") or "personal"),
        status="active",
        current_period_start=payload.get("current_period_start_date") or existing.get("current_period_start"),
        current_period_end=payload.get("current_period_end_date") or existing.get("current_period_end"),
        cancel_at_period_end=True,
        billing_provider="creem",
        creem_customer_id=_entity_id(payload.get("customer")) or existing.get("creem_customer_id"),
        creem_subscription_id=subscription_id,
        creem_product_id=_entity_id(payload.get("product")) or existing.get("creem_product_id"),
    )


@router.post("/webhook", status_code=status.HTTP_200_OK)
async def creem_webhook(request: Request):
    """Process only signed Creem events; never grant access from redirects."""
    raw_body = await request.body()
    if not _verify_signature(raw_body, request.headers.get("creem-signature", "")):
        raise HTTPException(status_code=401, detail="Invalid webhook signature")
    try:
        event = json.loads(raw_body)
    except json.JSONDecodeError as exc:
        raise HTTPException(status_code=400, detail="Invalid webhook payload") from exc

    event_id = str(event.get("id") or "")
    event_type = str(event.get("eventType") or "")
    if not event_id or not event_type:
        raise HTTPException(status_code=400, detail="Webhook event is incomplete")
    if await svc.was_creem_webhook_processed(event_id):
        return {"status": "already_processed"}

    payload = event.get("object") or {}
    if event_type == "checkout.completed":
        subscription = payload.get("subscription") or {}
        if isinstance(subscription, dict) and subscription.get("status") == "trialing":
            await _apply_paid_subscription(payload, trialing=True)
        else:
            await _apply_paid_subscription(payload)
    elif event_type == "subscription.paid":
        await _apply_paid_subscription(payload)
    elif event_type == "subscription.trialing":
        await _apply_paid_subscription(payload, trialing=True)
    elif event_type == "subscription.canceled":
        await _apply_cancellation(payload)
    elif event_type in {"refund.created", "dispute.created"}:
        # These events must be reconciled against the provider, including
        # partial refunds and disputes affecting older transactions. Blind
        # revocation here could cancel a newer legitimate paid period.
        logger.warning("creem_billing_review_required event_id=%s event_type=%s", event_id, event_type)
    elif event_type in {"subscription.expired", "subscription.paused", "subscription.update", "subscription.active"}:
        logger.info("creem_webhook_received event_id=%s event_type=%s", event_id, event_type)
    else:
        logger.info("creem_webhook_ignored event_id=%s event_type=%s", event_id, event_type)

    await svc.mark_creem_webhook_processed(event_id, event_type)
    return {"status": "ok"}
