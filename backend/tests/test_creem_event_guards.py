from datetime import datetime,timezone,timedelta
from unittest.mock import AsyncMock
import pytest
from app.config import settings
from app.routers.billing import creem

def req():
    class R:
        headers={"origin":"https://app.vitaloop.today"}
    return R()

@pytest.mark.asyncio
async def test_creem_checkout_deduplicates_5min_but_allows_future_attempt(monkeypatch):
    monkeypatch.setattr(settings,"creem_essential_monthly_product_id","prod_month")
    posted=[]
    async def api(method,path,*,payload=None):
        posted.append(payload)
        return {"checkout_url":"https://checkout.creem.io/qa-only","id":"test_checkout"}
    monkeypatch.setattr(creem,"_creem_request",api)
    async def first_time(_user_id):
        return [{"plan_name": "free", "status": "active"}]
    monkeypatch.setattr(creem.svc, "get_user_subscription_history", first_time)
    monkeypatch.setattr(creem.time,"time",lambda:1800000000)
    await creem.create_checkout(creem.CheckoutRequest(tier="essential",plan="monthly"),req(),{"sub":"test-user","email":"test@example.invalid"})
    await creem.create_checkout(creem.CheckoutRequest(tier="essential",plan="monthly"),req(),{"sub":"test-user","email":"test@example.invalid"})
    monkeypatch.setattr(creem.time,"time",lambda:1800000310)
    await creem.create_checkout(creem.CheckoutRequest(tier="essential",plan="monthly"),req(),{"sub":"test-user","email":"test@example.invalid"})
    assert posted[0]["request_id"]==posted[1]["request_id"]
    assert posted[2]["request_id"]!=posted[1]["request_id"]

@pytest.mark.asyncio
async def test_creem_old_paid_event_cannot_shorten_period(monkeypatch):
    calls=[]
    async def existing(sid):
        return {"user_id":"user-a","plan_name":"personal","current_period_end":"2027-01-01T00:00:00Z"}
    async def write(*args,**kwargs):calls.append(args)
    monkeypatch.setattr(settings,"creem_monthly_product_id","prod_month")
    monkeypatch.setattr(creem.svc,"get_subscription_by_creem_subscription_id",existing)
    monkeypatch.setattr(creem.svc,"upsert_user_subscription_row",write)
    await creem._apply_paid_subscription({"metadata":{"vitaloop_user_id":"user-a"},
        "subscription":{"id":"sub_1","current_period_end_date":"2026-12-10T00:00:00Z"},"product":{"id":"prod_month"}})
    assert not calls

@pytest.mark.asyncio
async def test_creem_different_user_cannot_hijack_subscription(monkeypatch):
    calls=[]
    async def existing(sid):
        return {"user_id":"actual-user","plan_name":"personal","current_period_end":"2026-11-01T00:00:00Z"}
    async def write(*args,**kwargs):calls.append(args)
    monkeypatch.setattr(settings,"creem_monthly_product_id","prod_month")
    monkeypatch.setattr(creem.svc,"get_subscription_by_creem_subscription_id",existing)
    monkeypatch.setattr(creem.svc,"upsert_user_subscription_row",write)
    await creem._apply_paid_subscription({"metadata":{"vitaloop_user_id":"attacker-user"},
        "subscription":{"id":"sub_1","current_period_end_date":"2027-01-01T00:00:00Z"},"product":{"id":"prod_month"}})
    assert not calls

@pytest.mark.asyncio
async def test_creem_checkout_missing_paid_period_does_not_create_open_ended_access(monkeypatch):
    calls=[]
    async def existing(sid):return None
    async def write(*args,**kwargs):calls.append(args)
    monkeypatch.setattr(settings,"creem_monthly_product_id","prod_month")
    monkeypatch.setattr(creem.svc,"get_subscription_by_creem_subscription_id",existing)
    monkeypatch.setattr(creem.svc,"upsert_user_subscription_row",write)
    await creem._apply_paid_subscription({"metadata":{"vitaloop_user_id":"user-a"},
        "subscription":{"id":"sub_1"},"product":{"id":"prod_month"}})
    assert not calls

@pytest.mark.asyncio
async def test_creem_newer_paid_renewal_updates_period(monkeypatch):
    calls=[]
    async def existing(sid):
        return {"user_id":"user-a","plan_name":"personal","current_period_end":"2026-11-01T00:00:00Z"}
    async def write(*args,**kwargs):calls.append((args,kwargs))
    monkeypatch.setattr(settings,"creem_monthly_product_id","prod_month")
    monkeypatch.setattr(creem.svc,"get_subscription_by_creem_subscription_id",existing)
    monkeypatch.setattr(creem.svc,"upsert_user_subscription_row",write)
    await creem._apply_paid_subscription({"metadata":{"vitaloop_user_id":"user-a"},
        "subscription":{"id":"sub_1","current_period_end_date":"2027-01-01T00:00:00Z"},"product":{"id":"prod_month"}})
    assert len(calls)==1
    assert calls[0][1]["current_period_end"]=="2027-01-01T00:00:00Z"


@pytest.mark.asyncio
async def test_creem_first_checkout_receives_three_day_trial(monkeypatch):
    monkeypatch.setattr(settings, "creem_essential_monthly_product_id", "prod_essential")
    payloads = []

    async def api(method, path, *, payload=None):
        payloads.append(payload)
        return {"checkout_url": "https://checkout.creem.io/test"}

    async def history(_user_id):
        return [{"plan_name": "free", "status": "active"}]

    monkeypatch.setattr(creem, "_creem_request", api)
    monkeypatch.setattr(creem.svc, "get_user_subscription_history", history)
    await creem.create_checkout(
        creem.CheckoutRequest(tier="essential", plan="monthly"),
        req(),
        {"sub": "fresh-account", "email": "new@example.invalid"},
    )
    assert payloads[0]["trial_period_days"] == 3
    assert payloads[0]["product_id"] == "prod_essential"


@pytest.mark.asyncio
async def test_creem_previous_paid_customer_cannot_repeat_trial(monkeypatch):
    monkeypatch.setattr(settings, "creem_biohacker_annual_product_id", "prod_biohacker")
    payloads = []

    async def api(method, path, *, payload=None):
        payloads.append(payload)
        return {"checkout_url": "https://checkout.creem.io/test"}

    async def history(_user_id):
        return [{"plan_name": "essential", "status": "cancelled"}]

    monkeypatch.setattr(creem, "_creem_request", api)
    monkeypatch.setattr(creem.svc, "get_user_subscription_history", history)
    await creem.create_checkout(
        creem.CheckoutRequest(tier="biohacker", plan="yearly"),
        req(),
        {"sub": "former-subscriber", "email": "old@example.invalid"},
    )
    assert "trial_period_days" not in payloads[0]


@pytest.mark.asyncio
async def test_ua_host_cannot_start_creem_checkout_even_with_valid_tier():
    class UaRequest:
        headers = {"origin": "https://ua.vitaloop.today"}

    with pytest.raises(Exception) as exc:
        await creem.create_checkout(
            creem.CheckoutRequest(tier="essential", plan="monthly"),
            UaRequest(),
            {"sub": "ua-user", "email": "ua@example.invalid"},
        )
    assert exc.value.status_code == 403
