import pytest
from types import SimpleNamespace
from fastapi import HTTPException
from app.config import settings
from app.routers.billing import creem
from app.services import supabase_service as svc

@pytest.fixture(autouse=True)
def six_catalog(monkeypatch):
    for tier in ("essential","biohacker","nutritionist"):
        for period in ("monthly","annual"):
            monkeypatch.setattr(settings,f"creem_{tier}_{period}_product_id",f"prod_{tier}_{period}")
    monkeypatch.setattr(settings,"creem_monthly_product_id","prod_archived_m")
    monkeypatch.setattr(settings,"creem_annual_product_id","prod_archived_y")

@pytest.mark.parametrize("tier",["essential","biohacker","nutritionist"])
@pytest.mark.parametrize("period",["monthly","yearly"])
def test_live_product_lookup(tier,period):
    key="monthly" if period=="monthly" else "annual"
    assert creem._product_id_for(tier,period)==f"prod_{tier}_{key}"
    assert creem._plan_for_product(f"prod_{tier}_{key}")==tier

def test_reject_missing_tier():
    with pytest.raises(Exception):
        creem.CheckoutRequest(plan="monthly")

@pytest.mark.parametrize("tier,period",[("premium","monthly"),("essential","weekly"),("nutritionist","annual"),("free","yearly")])
def test_reject_legacy_or_invalid_checkout(tier,period):
    with pytest.raises(HTTPException) as exc:
        creem._product_id_for(tier,period)
    assert exc.value.status_code==400

@pytest.mark.asyncio
async def test_paid_event_correct_nutritionist_entitlement(monkeypatch):
    saved=[]
    async def none(_):return None
    async def upsert(uid,**kw):saved.append((uid,kw))
    monkeypatch.setattr(creem.svc,"get_subscription_by_creem_subscription_id",none)
    monkeypatch.setattr(creem.svc,"upsert_user_subscription_row",upsert)
    provisioned=[]
    async def provision(user_id):provisioned.append(user_id)
    monkeypatch.setattr(creem,"_ensure_paid_nutritionist_workspace",provision)
    await creem._apply_paid_subscription({
        "metadata":{"vitaloop_user_id":"user-1","tier":"essential"},
        "product":{"id":"prod_nutritionist_annual"},
        "subscription":{"id":"subscription-1","current_period_start_date":"2026-12-10T00:00:00Z","current_period_end_date":"2027-12-10T00:00:00Z"}
    })
    assert saved[0][1]["plan_name"]=="nutritionist"
    assert saved[0][1]["creem_product_id"]=="prod_nutritionist_annual"
    assert provisioned==["user-1"]

@pytest.mark.asyncio
async def test_archived_product_cannot_create_new_paid_relationship(monkeypatch):
    saved=[]
    async def none(_):return None
    async def upsert(uid,**kw):saved.append(kw)
    monkeypatch.setattr(creem.svc,"get_subscription_by_creem_subscription_id",none)
    monkeypatch.setattr(creem.svc,"upsert_user_subscription_row",upsert)
    await creem._apply_paid_subscription({
        "metadata":{"vitaloop_user_id":"user-1"},
        "product":{"id":"prod_archived_m"},
        "subscription":{"id":"new-old-product","current_period_end_date":"2027-12-10T00:00:00Z"}
    })
    assert not saved

@pytest.mark.asyncio
async def test_new_creem_subscription_does_not_update_manual_row(monkeypatch):
    calls=[]
    class Q:
        def __init__(self,t):self.t=t;self.select_conditions=[]
        def select(self,*a):return self
        def eq(self,k,v):self.select_conditions.append((k,v));return self
        def neq(self,*a):return self
        def order(self,*a,**kw):return self
        def limit(self,*a):return self
        def update(self,payload):calls.append(("update",payload));return self
        def insert(self,payload):calls.append(("insert",payload));return self
        def execute(self):
            if self.select_conditions and not calls:
                calls.append(("conditions",self.select_conditions.copy()))
                return SimpleNamespace(data=[])
            return SimpleNamespace(data=[{"id":"new"}])
    class DB:
        def table(self,t):
            assert t=="subscriptions"
            return Q(t)
    monkeypatch.setattr(svc,"_get_supabase",lambda:DB())
    async def run(fn):return fn()
    monkeypatch.setattr(svc,"_run",run)
    await svc.upsert_user_subscription_row("user-1",plan_name="essential",status="active",billing_provider="creem",creem_subscription_id="sub-new")
    conditions=dict(calls)["conditions"]
    assert ("creem_subscription_id","sub-new") in conditions
    assert any(c[0]=="insert" for c in calls)
    assert not any(c[0]=="update" for c in calls)


@pytest.mark.asyncio
async def test_trialing_event_grants_time_bounded_nutritionist(monkeypatch):
    writes = []
    provisioned = []
    async def none(_): return None
    async def upsert(uid, **kwargs): writes.append((uid, kwargs))
    async def provision(uid): provisioned.append(uid)
    monkeypatch.setattr(creem.svc, "get_subscription_by_creem_subscription_id", none)
    monkeypatch.setattr(creem.svc, "upsert_user_subscription_row", upsert)
    monkeypatch.setattr(creem, "_ensure_paid_nutritionist_workspace", provision)
    await creem._apply_paid_subscription({
        "id": "sub_trial",
        "status": "trialing",
        "metadata": {"vitaloop_user_id": "new-practitioner"},
        "product": {"id": "prod_nutritionist_monthly"},
        "customer": {"id": "customer_1"},
        "current_period_end_date": "2099-01-03T00:00:00Z",
    }, trialing=True)
    assert writes[0][0] == "new-practitioner"
    assert writes[0][1]["status"] == "trialing"
    assert writes[0][1]["plan_name"] == "nutritionist"
    assert writes[0][1]["current_period_end"] == "2099-01-03T00:00:00Z"
    assert provisioned == ["new-practitioner"]


@pytest.mark.asyncio
async def test_unmatched_creem_trial_event_is_retryable(monkeypatch):
    async def none(_): return None
    monkeypatch.setattr(creem.svc, "get_subscription_by_creem_subscription_id", none)
    with pytest.raises(HTTPException) as exc:
        await creem._apply_paid_subscription({
            "id": "sub_missing_user",
            "product": {"id": "prod_essential_monthly"},
            "current_period_end_date": "2099-01-03T00:00:00Z",
        }, trialing=True)
    assert exc.value.status_code == 503


@pytest.mark.asyncio
async def test_delayed_trial_cannot_downgrade_paid_subscription(monkeypatch):
    writes = []
    async def existing(_):
        return {"user_id": "user-one", "plan_name": "biohacker",
                "status": "active", "current_period_end": "2027-12-11T00:00:00Z"}
    async def upsert(*args, **kwargs): writes.append(kwargs)
    monkeypatch.setattr(creem.svc, "get_subscription_by_creem_subscription_id", existing)
    monkeypatch.setattr(creem.svc, "upsert_user_subscription_row", upsert)
    await creem._apply_paid_subscription({
        "id": "sub_paid",
        "metadata": {"vitaloop_user_id": "user-one"},
        "product": {"id": "prod_biohacker_monthly"},
        "current_period_end_date": "2027-12-10T00:00:00Z",
    }, trialing=True)
    assert not writes


@pytest.mark.asyncio
async def test_checkout_links_trial_before_creem_sends_period(monkeypatch):
    writes = []
    async def none(_): return None
    async def upsert(uid, **kwargs): writes.append((uid, kwargs))
    monkeypatch.setattr(creem.svc, "get_subscription_by_creem_subscription_id", none)
    monkeypatch.setattr(creem.svc, "upsert_user_subscription_row", upsert)
    await creem._apply_paid_subscription({
        "status": "completed",
        "metadata": {"vitaloop_user_id": "first-user"},
        "product": {"id": "prod_essential_monthly"},
        "subscription": {"id": "sub_first", "status": "trialing"},
        "customer": {"id": "customer_first"},
    }, trialing=True)
    assert writes == [("first-user", {
        "plan_name": "essential",
        "status": "trialing",
        "billing_provider": "creem",
        "creem_customer_id": "customer_first",
        "creem_subscription_id": "sub_first",
        "creem_product_id": "prod_essential_monthly",
    })]
    # This row contains no current_period_end and must NOT grant paid access.
    from app.services.entitlements import resolve_entitlements_from_data
    result = resolve_entitlements_from_data(
        user_id="first-user",
        account={"global_role": "end_user"},
        active_sub={"billing_provider": "creem", "plan_name": "essential",
                    "status": "trialing", "current_period_end": None},
    )
    assert result["has_active_subscription"] is False


@pytest.mark.asyncio
async def test_trial_event_uses_checkout_link_when_metadata_absent(monkeypatch):
    writes = []
    async def existing(_):
        return {"user_id": "first-user", "plan_name": "essential",
                "status": "trialing", "creem_subscription_id": "sub_first",
                "current_period_end": None}
    async def upsert(uid, **kwargs): writes.append((uid, kwargs))
    monkeypatch.setattr(creem.svc, "get_subscription_by_creem_subscription_id", existing)
    monkeypatch.setattr(creem.svc, "upsert_user_subscription_row", upsert)
    await creem._apply_paid_subscription({
        "id": "sub_first",
        "status": "trialing",
        "product": {"id": "prod_essential_monthly"},
        "customer": {"id": "customer_first"},
        "current_period_end_date": "2099-01-03T00:00:00Z",
    }, trialing=True)
    assert writes[0][0] == "first-user"
    assert writes[0][1]["status"] == "trialing"
    assert writes[0][1]["current_period_end"] == "2099-01-03T00:00:00Z"
