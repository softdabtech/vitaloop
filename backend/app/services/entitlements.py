from __future__ import annotations

from datetime import datetime, timezone
from typing import Any, Dict, Optional

from app.services import supabase_service as svc
from app.utils.roles import normalize_global_role, as_bool


PLAN_DEFINITIONS: Dict[str, Dict[str, Any]] = {
    "free": {
        "uploads_per_month": 1,
        "profiles": 1,
        "clinical_engine": "basic",
        "cab2_access": False,
    },
    "essential": {
        "uploads_per_month": 3,
        "profiles": 1,
        "clinical_engine": "basic",
        "cab2_access": False,
    },
    "biohacker": {
        "uploads_per_month": "unlimited",
        "profiles": 1,
        "clinical_engine": "full",
        "cab2_access": True,
    },
    "nutritionist": {
        "uploads_per_month": "unlimited",
        "profiles": 10,
        "clinical_engine": "full",
        "cab2_access": True,
    },
}


def _canonical_plan_key(plan_key: str) -> str:
    """Map historical billing names without changing existing paid access."""
    normalized = str(plan_key or "").strip().lower()
    if normalized in {"personal", "premium", "personal_pro"}:
        return "biohacker"
    if normalized in {"practitioner", "practitioner_premium", "pro", "pro_premium", "enterprise"}:
        return "nutritionist"
    return normalized if normalized in PLAN_DEFINITIONS else "free"


def nutritionist_client_capacity(entitlements: Dict[str, Any]) -> Optional[int]:
    """Return the server-authoritative client capacity for Nutritionist.

    ``profiles`` is intentionally read from the resolved entitlement rather
    than copied into practitioner provisioning code.  A capacity exists only
    while a verified, active (including trialing) Nutritionist subscription is
    entitled to practitioner access.  Other plans must retain their existing
    CRM semantics instead of inheriting this commercial limit.
    """
    if (
        entitlements.get("plan_key") != "nutritionist"
        or not entitlements.get("has_active_subscription")
        or not entitlements.get("clients_enabled")
    ):
        return None

    profiles = (entitlements.get("features") or {}).get("profiles")
    try:
        capacity = int(profiles)
    except (TypeError, ValueError):
        return None
    return capacity if capacity > 0 else None


def _is_paid_subscription(active_sub: Optional[Dict[str, Any]], account: Dict[str, Any]) -> tuple[bool, str, str, str, bool]:
    # Deprecated compatibility source; prefer canonical subscriptions rows.
    explicit_subscription_status = str(account.get('subscription_status') or '').strip().lower()
    legacy_sub_status = str(account.get('sub_status') or '').strip().lower()
    subscription_status = explicit_subscription_status or legacy_sub_status
    account_plan = str(account.get('plan_tier') or '').strip().lower()

    sub_table_status = str((active_sub or {}).get('status') or 'free').lower()
    sub_table_plan = str((active_sub or {}).get('plan_name') or '').strip().lower()
    cancel_at_period_end = bool((active_sub or {}).get('cancel_at_period_end', False))

    period_end = (active_sub or {}).get('current_period_end')
    provider_managed = (active_sub or {}).get('billing_provider') in {'creem', 'wayforpay'}
    try:
        paid_through_current_period = bool(period_end) if provider_managed else True
        if period_end:
            paid_through_current_period = (
                datetime.fromisoformat(str(period_end).replace('Z', '+00:00'))
                > datetime.now(timezone.utc)
            )
    except (ValueError, TypeError):
        # External paid access always requires a valid paid-through date.
        # Only legacy manual grants retain the old permissive fallback.
        paid_through_current_period = not provider_managed

    paid_from_sub_table = bool(
        active_sub
        and sub_table_status in {'active', 'trialing'}
        and sub_table_plan
        and sub_table_plan != 'free'
        and paid_through_current_period
    )
    paid_from_account = bool(
        subscription_status == 'active'
        and account_plan != 'free'
        and (
            bool(account_plan)
            or not explicit_subscription_status
            or explicit_subscription_status == 'active'
        )
    )
    if provider_managed and not paid_from_sub_table:
        # An expired or paused provider subscription must not be resurrected
        # by an outdated users.subscription_status/plan_tier value.
        paid_from_account = False
    is_paid = paid_from_sub_table or paid_from_account

    if paid_from_sub_table:
        billing_status = sub_table_status
        plan_key = sub_table_plan or account_plan or 'personal'
        source = 'subscriptions'
    elif paid_from_account:
        billing_status = 'active'
        plan_key = account_plan or 'personal'
        source = 'users'
    elif active_sub:
        if sub_table_plan == 'free' and sub_table_status == 'active':
            billing_status = 'free'
        else:
            billing_status = sub_table_status if sub_table_status in {'active', 'past_due', 'paused', 'cancelled', 'free'} else 'free'
        plan_key = sub_table_plan or account_plan or 'free'
        source = 'subscriptions'
    else:
        billing_status = 'free' if subscription_status == 'active' and (not account_plan or account_plan == 'free') else (subscription_status or 'free')
        plan_key = account_plan or 'free'
        source = 'users'

    return is_paid, billing_status, plan_key, source, cancel_at_period_end


def resolve_entitlements_from_data(
    *,
    user_id: str,
    account: Dict[str, Any],
    active_sub: Optional[Dict[str, Any]],
    jwt_role: str = "",
) -> Dict[str, Any]:
    """Pure, batch-compatible core of resolve_user_entitlements() — takes
    already-fetched `account` (a users row) and `active_sub` (a subscriptions
    row) instead of fetching them itself. This is the SAME rule
    resolve_user_entitlements() uses, extracted so a caller that needs
    entitlements for MANY users at once (e.g. CRM member/client lists) can
    batch-fetch users + subscriptions once and call this per row with zero
    additional DB round-trips — not a second entitlement resolver, just this
    one made reusable without the N+1 per-user fetch pattern.
    """
    global_role = normalize_global_role(account.get('global_role'), jwt_role)

    is_paid, billing_status, plan_key, source, cancel_at_period_end = _is_paid_subscription(active_sub, account)
    # The account routing state is set only by a verified payment webhook.
    # Prefer it for UI/cabinet routing while retaining subscriptions as the
    # source of billing truth.
    account_plan_type = _canonical_plan_key(str(account.get('plan_type') or ''))
    # Signed Creem and WayForPay billing rows take precedence over stale
    # registration-era plan_type on upgrades/downgrades. Legacy manual grants
    # keep their established account-plan routing semantics.
    verified_provider_plan = bool(
        is_paid and source == 'subscriptions'
        and (active_sub or {}).get('billing_provider') in {'creem', 'wayforpay'}
    )
    if verified_provider_plan:
        plan_key = _canonical_plan_key(str((active_sub or {}).get('plan_name') or 'free'))
    else:
        plan_key = account_plan_type if account_plan_type != 'free' else _canonical_plan_key(plan_key)
    is_premium = bool(global_role != 'end_user' or is_paid)
    is_trial = billing_status == 'trialing'
    is_past_due = billing_status == 'past_due'

    plan_definition = PLAN_DEFINITIONS[plan_key if is_paid else "free"]
    upload_limit = plan_definition['uploads_per_month']
    # Operations and CRM roles retain unrestricted access independently of
    # consumer billing, but receive the same stable contract as paid plans.
    if global_role != 'end_user':
        upload_limit = "unlimited"

    features = {
        **plan_definition,
        # Existing clients rely on None to render an unlimited limit.
        'upload_limit': None if upload_limit == "unlimited" else upload_limit,
        'lab_history': True,
        'trend_analysis': plan_definition['clinical_engine'] == 'full' or global_role != 'end_user',
        'advanced_protocol': plan_definition['clinical_engine'] == 'full' or global_role != 'end_user',
        'symptom_lab_plan': True,
        'checkins': True,
    }

    return {
        'user_id': user_id,
        'role': global_role,
        'plan_key': plan_key,
        'billing_status': billing_status,
        'is_premium': is_premium,
        'is_trial': is_trial,
        'is_past_due': is_past_due,
        'cancel_at_period_end': cancel_at_period_end,
        'has_active_subscription': is_paid,
        'source': source,
        'cab_version': (
            'cab2' if plan_key in {'biohacker', 'nutritionist'} else 'cab1'
        ) if verified_provider_plan else str(
            account.get('cab_version') or ('cab2' if plan_key in {'biohacker', 'nutritionist'} else 'cab1')
        ),
        'clients_enabled': (plan_key == 'nutritionist') if verified_provider_plan else bool(
            account.get('clients_enabled', plan_key == 'nutritionist')
        ),
        'trial_ends_at': account.get('trial_ends_at'),
        'trial_plan': account.get('trial_plan'),
        'needs_sync': bool(source == 'users' and active_sub),
        'features': features,
    }


async def resolve_user_entitlements(user_id: str, current_user: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    current_user = current_user or {}

    account = await svc.get_user_account(user_id)
    profile = await svc.get_user_profile(user_id)
    active_sub = await svc.get_user_active_subscription(user_id)

    jwt_role = str(current_user.get('global_role') or current_user.get('role') or '').lower()
    result = resolve_entitlements_from_data(user_id=user_id, account=account, active_sub=active_sub, jwt_role=jwt_role)
    result['profile'] = {
        'onboarding_complete': as_bool(profile.get('onboarding_complete')),
    }
    return result
