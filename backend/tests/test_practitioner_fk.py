from uuid import uuid4
from types import SimpleNamespace
import pytest
from fastapi import HTTPException
from app.dependencies_crm import UserContext
from app.dependencies_practitioner import get_practitioner_context
from app.services.crm_service import PractitionerService
from app import dependencies_practitioner as deps

@pytest.mark.asyncio
async def test_assignment_uses_practitioner_row_id_but_consent_uses_auth_user_id(monkeypatch):
    owner=uuid4()
    record=uuid4()
    client=uuid4()
    org=uuid4()
    assert owner!=record
    actor=UserContext(owner,"practitioner",{"sub":str(owner)},plan_type="nutritionist",clients_enabled=True)
    checked={}
    class Q:
        def __init__(self,t):self.t=t;self.filters={}
        def select(self,*a):return self
        def eq(self,k,v):self.filters[k]=v;return self
        def limit(self,*a):return self
        def execute(self):
            checked[self.t]=self.filters.copy()
            if self.t=="practitioner_assignments":
                return SimpleNamespace(data=[{"organization_id":str(org),"status":"active"}])
            if self.t=="practitioner_client_consents":
                return SimpleNamespace(data=[{"id":str(uuid4())}])
            raise AssertionError(self.t)
    class SB:
        def table(self,t):return Q(t)
    monkeypatch.setattr(deps.svc,"_get_supabase",lambda:SB())
    async def run(fn):return fn()
    monkeypatch.setattr(deps.svc,"_run",run)
    async def profile(self,user_id):
        assert user_id==owner
        return {"id":str(record),"max_clients":10,"current_clients":1}
    async def reconcile(self,user_id,profile):
        assert user_id==owner and profile["id"]==str(record)
        return profile
    monkeypatch.setattr(PractitionerService,"get_practitioner_for_user",profile)
    monkeypatch.setattr(PractitionerService,"reconcile_entitled_capacity",reconcile)
    context=await get_practitioner_context(client,actor)
    assert context.client_id==str(client)
    assert context.practitioner_id==str(owner)
    assert checked["practitioner_assignments"]["practitioner_id"]==str(record)
    assert checked["practitioner_client_consents"]["practitioner_id"]==str(owner)
    assert checked["practitioner_assignments"]["client_user_id"]==str(client)
    assert checked["practitioner_client_consents"]["organization_id"]==str(org)

@pytest.mark.asyncio
async def test_missing_practitioner_row_fails_before_assignment_lookup(monkeypatch):
    actor=UserContext(uuid4(),"practitioner",{"sub":"test"})
    async def profile(self,user_id):return None
    monkeypatch.setattr(PractitionerService,"get_practitioner_for_user",profile)
    def forbidden_query():raise AssertionError("must not read assignments")
    monkeypatch.setattr(deps.svc,"_get_supabase",forbidden_query)
    with pytest.raises(HTTPException) as ex:
        await get_practitioner_context(uuid4(),actor)
    assert ex.value.status_code==403
