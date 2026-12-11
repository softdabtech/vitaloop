from uuid import UUID, uuid4
import pytest
from httpx import AsyncClient, ASGITransport
from app.main import app
from app.dependencies_practitioner import PractitionerContext,get_practitioner_context
from app.dependencies import get_current_user
from app.routers.practitioner import report_history as routes

CLIENT=uuid4()
OTHER=uuid4()
REPORT=uuid4()

def ctx():
    return PractitionerContext(
        practitioner_id=str(uuid4()), client_id=str(CLIENT), org_id=str(uuid4()),
        plan_type="nutritionist", client_limit=10,current_clients=1,jwt_payload={"sub":str(uuid4())}
    )


@pytest.fixture(autouse=True)
def reset_overrides():
    app.dependency_overrides.clear()
    yield
    app.dependency_overrides.clear()


async def request(path):
    async with AsyncClient(transport=ASGITransport(app=app,raise_app_exceptions=False),base_url="http://test") as client:
        return await client.get(path)


@pytest.mark.asyncio
async def test_anonymous_self_history_401():
    assert (await request("/insights/report-history")).status_code==401


@pytest.mark.asyncio
async def test_anonymous_client_history_401():
    assert (await request(f"/practitioner/clients/{CLIENT}/report-history")).status_code==401


@pytest.mark.asyncio
async def test_wrong_client_cannot_read(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:ctx()
    async def impossible(*args,**kwargs):raise AssertionError("Wrong client reached database")
    monkeypatch.setattr(routes.svc,"list_report_versions_for_user",impossible)
    assert (await request(f"/practitioner/clients/{OTHER}/report-history")).status_code==403


@pytest.mark.asyncio
async def test_consent_granted_list_client_subject_only(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:ctx()
    seen=[]
    async def fake(user_id,**kw):
        seen.append(user_id)
        return [{"report_version_id":str(REPORT),"upload_id":str(uuid4()),"status":"completed"}]
    monkeypatch.setattr(routes.svc,"list_report_versions_for_user",fake)
    res=await request(f"/practitioner/clients/{CLIENT}/report-history")
    assert res.status_code==200,res.text
    assert res.json()["client_id"]==str(CLIENT)
    assert seen==[str(CLIENT)]


@pytest.mark.asyncio
async def test_self_history_uses_token_subject(monkeypatch):
    app.dependency_overrides[get_current_user]=lambda:{"sub":str(CLIENT)}
    seen=[]
    async def fake(user_id,**kw):
        seen.append(user_id)
        return []
    monkeypatch.setattr(routes.svc,"list_report_versions_for_user",fake)
    res=await request("/insights/report-history")
    assert res.status_code==200
    assert res.json()=={"items":[]}
    assert seen==[str(CLIENT)]


@pytest.mark.asyncio
async def test_other_user_report_version_not_found(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:ctx()
    seen=[]
    async def fake(user_id,report_id):
        seen.append((user_id,report_id))
        return None
    monkeypatch.setattr(routes.svc,"get_frozen_report_version_for_user",fake)
    res=await request(f"/practitioner/clients/{CLIENT}/report-history/{REPORT}")
    assert res.status_code==404,res.text
    assert seen==[(str(CLIENT),str(REPORT))]


@pytest.mark.asyncio
async def test_frozen_artifact_sanitization(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:ctx()
    async def fake(user_id,report_id):
        assert user_id==str(CLIENT)
        return {
            "id":str(REPORT),"upload_id":str(uuid4()),"created_at":"2026-12-10T00:00:00Z",
            "locale":"en","status":"completed","version":"report_v1",
            "knowledge_report":{"summary":"Existing immutable report"},
            "protocol":[],"safety_result":{},
            "explainability":{"frozen_protocol_evidence":{"internal":"secret"},"other":"ok"},
        }
    monkeypatch.setattr(routes.svc,"get_frozen_report_version_for_user",fake)
    res=await request(f"/practitioner/clients/{CLIENT}/report-history/{REPORT}")
    assert res.status_code==200,res.text
    assert res.json()["report"]["report_version_id"]==str(REPORT)
    assert "frozen_protocol_evidence" not in res.text
