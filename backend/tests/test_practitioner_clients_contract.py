import pytest
from types import SimpleNamespace
from uuid import uuid4
from httpx import ASGITransport, AsyncClient
from fastapi import HTTPException

from app.main import app
from app.dependencies_crm import require_practitioner, UserContext
from app.routers.practitioner import clients as route
from app.services.crm_service import PractitionerService


@pytest.fixture(autouse=True)
def clear_overrides():
    app.dependency_overrides.clear()
    yield
    app.dependency_overrides.clear()


async def send():
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http:
        return await http.get("/api/practitioner/clients")


@pytest.mark.asyncio
async def test_anonymous_fails_closed():
    response = await send()
    assert response.status_code == 401


@pytest.mark.asyncio
async def test_non_practitioner_rejected():
    async def deny():
        raise HTTPException(status_code=403, detail="Practitioner access required")
    app.dependency_overrides[require_practitioner] = deny
    response = await send()
    assert response.status_code == 403


@pytest.mark.asyncio
async def test_missing_practitioner_profile_denied(monkeypatch):
    async def as_practitioner():
        return UserContext(uuid4(), "practitioner", {"sub": "test"})
    app.dependency_overrides[require_practitioner] = as_practitioner
    async def missing(self, user_id):
        return None
    monkeypatch.setattr(PractitionerService, "get_practitioner_for_user", missing)
    response = await send()
    assert response.status_code == 403


@pytest.mark.asyncio
async def test_client_list_only_discloses_assigned_consented_clients(monkeypatch):
    owner = uuid4()
    practitioner_record_id = str(uuid4())
    client_yes = str(uuid4())
    client_no_consent = str(uuid4())
    client_other_org = str(uuid4())
    org = str(uuid4())
    other = str(uuid4())
    async def as_practitioner():
        return UserContext(owner, "practitioner", {"sub": str(owner)}, plan_type="nutritionist",clients_enabled=True)
    app.dependency_overrides[require_practitioner] = as_practitioner
    async def profile(self, user_id):
        assert user_id == owner
        return {"id": practitioner_record_id, "max_clients": 10, "current_clients": 88}
    monkeypatch.setattr(PractitionerService, "get_practitioner_for_user", profile)
    data = {
        "practitioner_assignments": [
            {"client_user_id":client_yes,"organization_id":org,"status":"active"},
            {"client_user_id":client_no_consent,"organization_id":org,"status":"active"},
            {"client_user_id":client_other_org,"organization_id":other,"status":"active"},
            {"client_user_id":str(uuid4()),"organization_id":org,"status":"completed"}
        ],
        "practitioner_client_consents":[
            {"client_user_id":client_yes,"organization_id":org,"scope":"clinical_summary","status":"granted"},
            {"client_user_id":client_no_consent,"organization_id":org,"scope":"clinical_summary","status":"revoked"},
            {"client_user_id":client_other_org,"organization_id":org,"scope":"clinical_summary","status":"granted"}
        ],
        "users":[
            {"id": client_yes, "full_name":"Allowed", "email":"yes@example.org"},
        ]
    }
    class Query:
        def __init__(self,t):self.t=t
        def select(self,*a):return self
        def eq(self,k,v):
            assert k=="practitioner_id"
            assert v==(practitioner_record_id if self.t=="practitioner_assignments" else str(owner))
            return self
        def in_(self,k,v):
            assert k=="id" and v==[client_yes]
            return self
        def execute(self):return SimpleNamespace(data=data[self.t])
    class SB:
        def table(self,t):return Query(t)
    monkeypatch.setattr(route.svc,"_get_supabase",lambda:SB())
    async def run(fn):return fn()
    monkeypatch.setattr(route.svc,"_run",run)
    response=await send()
    assert response.status_code==200,response.text
    payload=response.json()
    assert payload["current"]==3
    assert payload["max"]==10
    assert payload["clients"]==[{"id":client_yes,"name":"Allowed","email":"yes@example.org"}]
    assert payload["items"]==[{
        "client_user_id":client_yes,
        "organization_id":org,
        "updated_at":None,
        "client":{"id":client_yes,"full_name":"Allowed","email":"yes@example.org"}
    }]
    assert "no_consent" not in response.text


@pytest.mark.asyncio
async def test_database_failure_returns_non_success_without_client_disclosure(monkeypatch):
    owner=uuid4()
    async def as_practitioner():
        return UserContext(owner,"practitioner",{"sub":str(owner)},plan_type="nutritionist",clients_enabled=True)
    app.dependency_overrides[require_practitioner]=as_practitioner
    async def profile(self,user_id):return {"id":str(uuid4()),"max_clients":10}
    monkeypatch.setattr(PractitionerService,"get_practitioner_for_user",profile)
    class Bad:
        def table(self,name):raise RuntimeError("db unavailable")
    monkeypatch.setattr(route.svc,"_get_supabase",lambda:Bad())
    async with AsyncClient(transport=ASGITransport(app=app,raise_app_exceptions=False),base_url="http://test") as http:
        response=await http.get("/api/practitioner/clients")
    assert response.status_code==500
