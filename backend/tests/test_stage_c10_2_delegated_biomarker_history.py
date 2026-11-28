"""Stage C.10.2 — delegated canonical biomarker-history contract.

The practitioner dependency is the authorization authority.  These focused
tests prove this route uses its resolved client subject and reuses the exact
C.10.1 model/service; C.10.1's service suite continues to prove frozen/live
source selection, chronological ordering, and the absence of clinical writes.
"""

from __future__ import annotations

import builtins
import importlib
import sys
from uuid import UUID, uuid4

import pytest
from fastapi import HTTPException
from httpx import ASGITransport, AsyncClient

from app.dependencies_practitioner import PractitionerContext, get_practitioner_context
from app.main import app
from app.routers.analysis.biomarker_history import CanonicalBiomarkerHistoryResponse
from app.routers.practitioner import biomarker_history as practitioner_history


PRACTITIONER_ID = uuid4()
CLIENT_A_ID = uuid4()
CLIENT_B_ID = uuid4()


def _context(client_id: UUID = CLIENT_A_ID) -> PractitionerContext:
    return PractitionerContext(
        practitioner_id=str(PRACTITIONER_ID),
        client_id=str(client_id),
        org_id=str(uuid4()),
        plan_type="nutritionist",
        client_limit=10,
        current_clients=1,
        jwt_payload={"sub": str(PRACTITIONER_ID)},
    )


def _stored_history() -> dict:
    return {
        "markers": [
            {
                "canonical_name": "canonical_ferritin",
                "name": "Ferritin",
                "points": [
                    {
                        "observed_at": "2026-02-10",
                        "date_source": "lab_report",
                        "date_confidence": "high",
                        "value": 22.0,
                        "unit": "ng/mL",
                        "status": "BORDERLINE",
                        "ref_low": 15.0,
                        "ref_high": 150.0,
                        "reference_source": "lab_report",
                        "upload_id": "client-a-upload",
                        "report_version_id": "client-a-frozen-v1",
                        "source_kind": "frozen_report_snapshot",
                    }
                ],
            }
        ]
    }


@pytest.mark.asyncio
async def test_authorized_delegated_history_uses_selected_client_and_self_schema(monkeypatch):
    seen_subjects: list[str] = []

    async def history_for_subject(subject_user_id: str) -> dict:
        seen_subjects.append(subject_user_id)
        return _stored_history()

    monkeypatch.setattr(practitioner_history.svc, "get_canonical_biomarker_history", history_for_subject)
    result = await practitioner_history.get_client_canonical_biomarker_history(CLIENT_A_ID, ctx=_context())

    assert isinstance(result, CanonicalBiomarkerHistoryResponse)
    assert result.model_dump() == _stored_history()
    assert seen_subjects == [str(CLIENT_A_ID)]
    assert str(PRACTITIONER_ID) not in seen_subjects


@pytest.mark.asyncio
async def test_path_client_mismatch_fails_closed_before_history_read(monkeypatch):
    async def history_must_not_run(_subject_user_id: str) -> dict:
        raise AssertionError("unauthorized path reached canonical history")

    monkeypatch.setattr(practitioner_history.svc, "get_canonical_biomarker_history", history_must_not_run)

    with pytest.raises(HTTPException) as raised:
        await practitioner_history.get_client_canonical_biomarker_history(CLIENT_B_ID, ctx=_context(CLIENT_A_ID))

    assert raised.value.status_code == 403


@pytest.mark.asyncio
@pytest.mark.parametrize(
    "failure_detail",
    [
        "No active practitioner assignment for this client",
        "Client consent is required for practitioner clinical access",
        "Practitioner access required",
    ],
)
async def test_practitioner_boundary_failure_returns_no_history(monkeypatch, failure_detail):
    async def rejected_context():
        raise HTTPException(status_code=403, detail=failure_detail)

    async def history_must_not_run(_subject_user_id: str) -> dict:
        raise AssertionError("practitioner authorization failure reached history")

    monkeypatch.setattr(practitioner_history.svc, "get_canonical_biomarker_history", history_must_not_run)
    app.dependency_overrides[get_practitioner_context] = rejected_context
    try:
        async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http_client:
            response = await http_client.get(
                f"/api/practitioner/clients/{CLIENT_A_ID}/biomarkers/history"
            )
    finally:
        app.dependency_overrides.pop(get_practitioner_context, None)

    assert response.status_code == 403
    assert response.json()["detail"] == failure_detail


@pytest.mark.asyncio
async def test_missing_session_cannot_read_delegated_history(monkeypatch):
    async def history_must_not_run(_subject_user_id: str) -> dict:
        raise AssertionError("missing session reached canonical history")

    monkeypatch.setattr(practitioner_history.svc, "get_canonical_biomarker_history", history_must_not_run)
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http_client:
        response = await http_client.get(
            f"/api/practitioner/clients/{CLIENT_A_ID}/biomarkers/history"
        )

    assert response.status_code == 401


@pytest.mark.asyncio
async def test_malformed_client_identifier_is_rejected_before_history_read(monkeypatch):
    async def history_must_not_run(_subject_user_id: str) -> dict:
        raise AssertionError("malformed client identifier reached canonical history")

    monkeypatch.setattr(practitioner_history.svc, "get_canonical_biomarker_history", history_must_not_run)
    app.dependency_overrides[get_practitioner_context] = lambda: _context()
    try:
        async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http_client:
            response = await http_client.get(
                "/api/practitioner/clients/not-a-uuid/biomarkers/history"
            )
    finally:
        app.dependency_overrides.pop(get_practitioner_context, None)

    assert response.status_code == 422


@pytest.mark.asyncio
async def test_endpoint_never_accepts_an_alternate_subject_selector(monkeypatch):
    seen_subjects: list[str] = []

    async def history_for_subject(subject_user_id: str) -> dict:
        seen_subjects.append(subject_user_id)
        return {"markers": []}

    monkeypatch.setattr(practitioner_history.svc, "get_canonical_biomarker_history", history_for_subject)
    app.dependency_overrides[get_practitioner_context] = lambda: _context(CLIENT_A_ID)
    try:
        async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as http_client:
            response = await http_client.get(
                f"/api/practitioner/clients/{CLIENT_A_ID}/biomarkers/history"
                f"?user_id={CLIENT_B_ID}&upload_id=client-b-upload&report_version_id=client-b-report"
            )
    finally:
        app.dependency_overrides.pop(get_practitioner_context, None)

    assert response.status_code == 200
    assert response.json() == {"markers": []}
    assert seen_subjects == [str(CLIENT_A_ID)]


def test_delegated_history_router_import_has_no_c5_manual_entry_dependency(monkeypatch):
    """The C.10 router must stay importable without C.5's analysis module."""
    module_name = "app.routers.practitioner.biomarker_history"
    original_import = builtins.__import__

    def reject_c5_analysis(name, globals=None, locals=None, fromlist=(), level=0):
        if name == "app.routers.analysis.analyze":
            raise AssertionError("C.10 delegated history router imported C.5 manual-entry analysis")
        return original_import(name, globals, locals, fromlist, level)

    monkeypatch.setattr(builtins, "__import__", reject_c5_analysis)
    sys.modules.pop(module_name, None)

    reimported = importlib.import_module(module_name)

    assert reimported.router.prefix == "/practitioner"
