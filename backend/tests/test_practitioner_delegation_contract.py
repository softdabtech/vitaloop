from uuid import UUID,uuid4
import pytest
from fastapi import HTTPException
from httpx import AsyncClient,ASGITransport
from app.main import app
from app.dependencies_practitioner import PractitionerContext, get_practitioner_context
from app.routers.practitioner import delegated_analysis as route

PRAC=str(uuid4())
CLIENT=str(uuid4())
OTHER=str(uuid4())


def context(client=CLIENT):
    return PractitionerContext(
        practitioner_id=PRAC, client_id=client, org_id=str(uuid4()),
        plan_type="nutritionist", client_limit=10, current_clients=1,
        jwt_payload={"sub":PRAC}
    )


@pytest.fixture(autouse=True)
def cleanup():
    app.dependency_overrides.clear()
    yield
    app.dependency_overrides.clear()


async def post_manual(client=CLIENT):
    payload={"biomarkers":[{"biomarker_id":"glucose","value":95,"unit":"mg/dL"}],"lab_name":"Cab2 Manual Entry"}
    async with AsyncClient(transport=ASGITransport(app=app,raise_app_exceptions=False),base_url="http://test") as http:
        return await http.post(f"/practitioner/clients/{client}/analyze/manual",json=payload)


async def post_pdf(client=CLIENT):
    async with AsyncClient(transport=ASGITransport(app=app,raise_app_exceptions=False),base_url="http://test") as http:
        return await http.post(f"/practitioner/clients/{client}/analyze/pdf",files={"file":("report.pdf",b"%PDF-1.4 mock","application/pdf")},data={"laboratory_name":"Test Lab"},headers={"X-Idempotency-Key":"unit-test-key"})


@pytest.mark.asyncio
async def test_manual_unauthenticated_401():
    assert (await post_manual()).status_code==401

@pytest.mark.asyncio
async def test_pdf_unauthenticated_401():
    assert (await post_pdf()).status_code==401

@pytest.mark.asyncio
async def test_manual_practitioner_consent_denied_403(monkeypatch):
    async def deny(client_id):
        raise HTTPException(status_code=403, detail="Consent missing")
    app.dependency_overrides[get_practitioner_context]=deny
    async def must_not_audit(*args,**kwargs):
        raise AssertionError("audit should not occur")
    monkeypatch.setattr(route,"_audit_delegation",must_not_audit)
    assert (await post_manual()).status_code==403

@pytest.mark.asyncio
async def test_pdf_practitioner_consent_denied_403(monkeypatch):
    async def deny(client_id):
        raise HTTPException(status_code=403, detail="Consent missing")
    app.dependency_overrides[get_practitioner_context]=deny
    async def must_not_audit(*args,**kwargs):
        raise AssertionError("audit should not occur")
    monkeypatch.setattr(route,"_audit_delegation",must_not_audit)
    assert (await post_pdf()).status_code==403

@pytest.mark.asyncio
async def test_wrong_client_denied_before_write_or_audit(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:context(CLIENT)
    async def must_not_run(*args,**kwargs):
        raise AssertionError("unauthorized write!")
    monkeypatch.setattr(route,"_audit_delegation",must_not_run)
    assert (await post_manual(OTHER)).status_code==403
    assert (await post_pdf(OTHER)).status_code==403

@pytest.mark.asyncio
async def test_audit_error_blocks_write(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:context()
    async def audit_fail(*args,**kwargs):
        raise RuntimeError("audit unavailable")
    async def write_forbidden(*args,**kwargs):
        raise AssertionError("write reached after audit failed")
    monkeypatch.setattr(route,"_audit_delegation",audit_fail)
    monkeypatch.setattr(route,"analyze_manual_biomarkers",write_forbidden)
    assert (await post_manual()).status_code==500

@pytest.mark.asyncio
async def test_authorized_manual_uses_consented_client_subject(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:context()
    call=[]
    async def audit(ctx,action):
        call.append(("audit",ctx.client_id,action))
    async def manual(request,http_request,current_user):
        call.append(("manual",current_user["sub"],request.lab_name))
        return {"upload_id":"unit-test","biomarkers":[],"analysis_status":"completed"}
    monkeypatch.setattr(route,"_audit_delegation",audit)
    monkeypatch.setattr(route,"analyze_manual_biomarkers",manual)
    r=await post_manual()
    assert r.status_code==201,r.text
    assert call==[("audit",CLIENT,"delegated_manual_started"),("manual",CLIENT,"Cab2 Manual Entry")]

@pytest.mark.asyncio
async def test_authorized_pdf_reuses_original_handler_and_idempotency(monkeypatch):
    app.dependency_overrides[get_practitioner_context]=lambda:context()
    call=[]
    async def audit(ctx,action):
        call.append(("audit",ctx.client_id,action))
    async def analyze(**kwargs):
        call.append(("pdf",kwargs["current_user"]["sub"],kwargs["idempotency_key"],kwargs["lab_name"],kwargs["file"].filename))
        return {"upload_id":"pdf-unit"}
    monkeypatch.setattr(route,"_audit_delegation",audit)
    monkeypatch.setattr(route,"analyze_lab_file",analyze)
    r=await post_pdf()
    assert r.status_code==200,r.text
    assert call==[("audit",CLIENT,"delegated_file_started"),("pdf",CLIENT,"unit-test-key","Test Lab","report.pdf")]
