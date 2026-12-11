from datetime import datetime,timedelta,timezone
from uuid import uuid4
import pytest
from fastapi import HTTPException
from app.services.entitlements import resolve_entitlements_from_data
from app.dependencies_crm import UserContext,require_practitioner
from app import dependencies_crm

FUTURE=(datetime.now(timezone.utc)+timedelta(days=90)).isoformat()

def account():
    return {
        "global_role":"end_user",
        "plan_type":"biohacker",
        "plan_tier":"biohacker",
        "cab_version":"cab2",
        "clients_enabled":False,
        "subscription_status":"active",
    }

def paid(plan):
    return {
        "billing_provider":"creem",
        "plan_name":plan,
        "status":"active",
        "current_period_end":FUTURE,
        "cancel_at_period_end":False,
    }

def test_verified_nutritionist_tier_overrides_old_biohacker_account():
    e=resolve_entitlements_from_data(user_id=str(uuid4()),account=account(),active_sub=paid("nutritionist"))
    assert e["plan_key"]=="nutritionist"
    assert e["features"]["profiles"]==10
    assert e["clients_enabled"] is True
    assert e["cab_version"]=="cab2"
    assert e["has_active_subscription"] is True

def test_verified_essential_downgrade_closes_cab2_and_caps_uploads():
    a=account()
    a["plan_type"]="nutritionist"
    a["clients_enabled"]=True
    e=resolve_entitlements_from_data(user_id=str(uuid4()),account=a,active_sub=paid("essential"))
    assert e["plan_key"]=="essential"
    assert e["features"]["profiles"]==1
    assert e["features"]["upload_limit"]==3
    assert e["clients_enabled"] is False
    assert e["cab_version"]=="cab1"

@pytest.mark.asyncio
async def test_verified_nutritionist_billing_grants_practitioner_gate(monkeypatch):
    async def entitlement(uid,payload):
        return {"plan_key":"nutritionist","has_active_subscription":True,"clients_enabled":True}
    monkeypatch.setattr(dependencies_crm,"resolve_user_entitlements",entitlement)
    ctx=UserContext(uuid4(),"end_user",{"sub":"test"},plan_type="free",clients_enabled=False)
    result=await require_practitioner(ctx)
    assert result is ctx
    assert result.plan_type=="nutritionist" and result.clients_enabled

@pytest.mark.asyncio
async def test_essential_cannot_pass_practitioner_gate(monkeypatch):
    async def entitlement(uid,payload):
        return {"plan_key":"essential","has_active_subscription":True,"clients_enabled":False}
    monkeypatch.setattr(dependencies_crm,"resolve_user_entitlements",entitlement)
    ctx=UserContext(uuid4(),"end_user",{"sub":"test"},plan_type="nutritionist",clients_enabled=True)
    with pytest.raises(HTTPException) as ex:
        await require_practitioner(ctx)
    assert ex.value.status_code==403

@pytest.mark.asyncio
async def test_expired_nutritionist_cannot_pass_practitioner_gate(monkeypatch):
    async def entitlement(uid,payload):
        return {"plan_key":"nutritionist","has_active_subscription":False,"clients_enabled":False}
    monkeypatch.setattr(dependencies_crm,"resolve_user_entitlements",entitlement)
    ctx=UserContext(uuid4(),"end_user",{"sub":"test"},plan_type="nutritionist",clients_enabled=True)
    with pytest.raises(HTTPException):
        await require_practitioner(ctx)

def test_expired_creem_does_not_fall_back_to_stale_users_active_flag():
    past=(datetime.now(timezone.utc)-timedelta(days=5)).isoformat()
    old=paid("biohacker")
    old["current_period_end"]=past
    e=resolve_entitlements_from_data(user_id=str(uuid4()),account=account(),active_sub=old)
    assert e["has_active_subscription"] is False
    assert e["features"]["upload_limit"]==1

def test_active_manual_grant_still_preserved_without_period_end():
    old={"billing_provider":"manual","plan_name":"biohacker","status":"active","current_period_end":None}
    a=account()
    e=resolve_entitlements_from_data(user_id=str(uuid4()),account=a,active_sub=old)
    assert e["has_active_subscription"] is True
    assert e["plan_key"]=="biohacker"
