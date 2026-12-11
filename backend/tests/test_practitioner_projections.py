from uuid import uuid4
import pytest
from httpx import ASGITransport,AsyncClient
from app.main import app
from app.dependencies_practitioner import PractitionerContext,get_practitioner_context
from app.routers.practitioner import projections as route
USER=uuid4()
OTHER=uuid4()
def ctx():
    return PractitionerContext(practitioner_id=str(uuid4()),client_id=str(USER),org_id=str(uuid4()),plan_type="nutritionist",client_limit=10,current_clients=1,jwt_payload={})

@pytest.fixture(autouse=True)
def clean():
    app.dependency_overrides.clear()
    yield
    app.dependency_overrides.clear()

async def get(path):
    async with AsyncClient(transport=ASGITransport(app=app,raise_app_exceptions=False),base_url="http://test") as a:
        return await a.get(path)

@pytest.mark.asyncio
async def test_anonymous_401():
    assert (await get(f"/practitioner/clients/{USER}/projections")).status_code==401

@pytest.mark.asyncio
async def test_wrong_client_403_without_any_read(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:ctx()
    async def no(*args,**kwargs):raise AssertionError("cross-tenant read")
    monkeypatch.setattr(route.svc,"get_latest_ready_report",no)
    assert (await get(f"/practitioner/clients/{OTHER}/projections")).status_code==403
    assert (await get(f"/practitioner/clients/{OTHER}/summary")).status_code==403

@pytest.mark.asyncio
async def test_no_report_does_not_invent_health_score(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:ctx()
    seen=[]
    def fn(name,result):
        async def f(u,*args,**kw):
            seen.append((name,u))
            return result
        return f
    for name,result in {
        "get_latest_ready_report":None,"get_user_progress":[],
        "get_user_red_flags":[],"get_user_timeline":[],
        "get_latest_health_score":None
    }.items():monkeypatch.setattr(route.svc,name,fn(name,result))
    resp=await get(f"/practitioner/clients/{USER}/projections")
    assert resp.status_code==200,resp.text
    d=resp.json()
    assert d["client_id"]==str(USER)
    assert d["summary"]=={"client_id":str(USER),"available":False}
    assert d["health_score"]=={"available":False}
    assert d["lab_results"]==[]
    assert all(u==str(USER) for n,u in seen)
    assert len(seen)==5

@pytest.mark.asyncio
async def test_existing_persisted_projections_are_passed_through(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:ctx()
    fake={
        "get_latest_ready_report":{"report_version_id":"report-1","report_status":"completed","upload_id":"upload-1","report_generated_at":"2026-12-10"},
        "get_user_progress":[{"id":"upload-1","biomarkers":[{"name":"Ferritin","value":25,"unit":"ng/mL"}]}],
        "get_user_red_flags":[{"id":"f1","trigger_type":"lab","summary":"Original saved flag"}],
        "get_user_timeline":[{"id":"ev1","summary":"Saved historical event"}],
        "get_latest_health_score":{"score":74,"calculated_at":"2026-12-10"}
    }
    for name,result in fake.items():
        async def f(u,data=result):return data
        monkeypatch.setattr(route.svc,name,f)
    resp=await get(f"/practitioner/clients/{USER}/projections")
    assert resp.status_code==200,resp.text
    d=resp.json()
    assert d["health_score"]["score"]==74
    assert d["lab_results"][0]["biomarkers"][0]["value"]==25
    assert d["summary"]["report_version_id"]=="report-1"
