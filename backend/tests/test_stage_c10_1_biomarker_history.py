"""Stage C.10.1 — self-only canonical biomarker history read contract.

The fake Supabase query builder accepts filters but deliberately does not apply
them.  Tests therefore prove the service's user-owned/terminal selection and
projection logic rather than relying on a database adapter to hide a leak.
"""

from __future__ import annotations

from copy import deepcopy

import pytest
from httpx import ASGITransport, AsyncClient

from app.dependencies import get_current_user
from app.main import app
from app.routers.analysis import biomarker_history
from app.services import supabase_service as svc


class _Response:
    def __init__(self, data):
        self.data = data


class _ReadQuery:
    def __init__(self, rows, calls):
        self._rows = rows
        self._calls = calls

    def select(self, *_args, **_kwargs):
        self._calls.append("select")
        return self

    def eq(self, *_args, **_kwargs):
        self._calls.append("eq")
        return self

    def in_(self, *_args, **_kwargs):
        self._calls.append("in")
        return self

    def order(self, *_args, **_kwargs):
        self._calls.append("order")
        return self

    def execute(self):
        self._calls.append("execute")
        return _Response(deepcopy(self._rows))

    def insert(self, *_args, **_kwargs):  # pragma: no cover - safety tripwire
        raise AssertionError("canonical biomarker history must not insert")

    def update(self, *_args, **_kwargs):  # pragma: no cover - safety tripwire
        raise AssertionError("canonical biomarker history must not update")

    def delete(self, *_args, **_kwargs):  # pragma: no cover - safety tripwire
        raise AssertionError("canonical biomarker history must not delete")


class _FakeSupabase:
    def __init__(self, *, uploads, biomarkers, report_versions):
        self.calls: list[str] = []
        self._rows = {
            "lab_uploads": uploads,
            "biomarkers": biomarkers,
            "report_versions": report_versions,
        }

    def table(self, name):
        self.calls.append(f"table:{name}")
        if name not in self._rows:
            raise AssertionError(f"unexpected table {name!r}")
        return _ReadQuery(self._rows[name], self.calls)


@pytest.fixture
def history_harness(monkeypatch):
    async def no_audit(**_kwargs):
        return None

    monkeypatch.setattr(svc, "_audit_medical_read", no_audit)

    def apply(*, uploads, biomarkers=(), report_versions=()):
        database = _FakeSupabase(
            uploads=list(uploads),
            biomarkers=list(biomarkers),
            report_versions=list(report_versions),
        )
        monkeypatch.setattr(svc, "_get_supabase", lambda: database)
        return database

    return apply


def upload(upload_id, *, test_date=None, collected_at=None, reported_at=None, created_at="2026-01-01T00:00:00Z", user_id="user-a"):
    return {
        "id": upload_id,
        "user_id": user_id,
        "created_at": created_at,
        "test_date": test_date,
        "collected_at": collected_at,
        "reported_at": reported_at,
        "date_source": "lab_report",
        "date_confidence": "high",
        "data_origin": "clinical",
    }


def live(upload_id, *, name="Ferritin", canonical_name="canonical_ferritin", value=20, unit="ng/mL", status="OPTIMAL", ref_low=15, ref_high=150, reference_source="lab_report", user_id="user-a"):
    return {
        "upload_id": upload_id,
        "user_id": user_id,
        "name": name,
        "canonical_name": canonical_name,
        "value": value,
        "unit": unit,
        "status": status,
        "ref_low": ref_low,
        "ref_high": ref_high,
        "reference_source": reference_source,
    }


def report(report_id, upload_id, biomarkers, *, created_at="2026-01-02T00:00:00Z", status="completed", user_id="user-a"):
    return {
        "id": report_id,
        "upload_id": upload_id,
        "user_id": user_id,
        "created_at": created_at,
        "status": status,
        "input_snapshot": {"biomarkers": biomarkers},
    }


@pytest.mark.asyncio
async def test_groups_one_marker_and_orders_dated_points_clinically(history_harness):
    history_harness(
        uploads=[
            upload("aug", test_date="2026-08-22"),
            upload("jan", test_date="2026-01-10"),
            upload("mar", test_date="2026-03-15"),
        ],
        biomarkers=[live("aug", value=30), live("jan", value=10), live("mar", value=20)],
    )

    result = await svc.get_canonical_biomarker_history("user-a")

    assert len(result["markers"]) == 1
    marker = result["markers"][0]
    assert marker["canonical_name"] == "canonical_ferritin"
    assert [point["observed_at"] for point in marker["points"]] == [
        "2026-01-10", "2026-03-15", "2026-08-22",
    ]
    assert [point["value"] for point in marker["points"]] == [10, 20, 30]
    assert {point["source_kind"] for point in marker["points"]} == {"live_biomarker"}


@pytest.mark.asyncio
async def test_date_precedence_and_undated_points(history_harness):
    history_harness(
        uploads=[
            upload("all-dates", test_date="2026-03-10", collected_at="2026-03-09", reported_at="2026-03-11"),
            upload("collected", collected_at="2026-04-10"),
            upload("reported", reported_at="2026-05-10"),
            upload("undated", created_at="2026-12-01T00:00:00Z"),
        ],
        biomarkers=[live("all-dates", value=1), live("collected", value=2), live("reported", value=3), live("undated", value=4)],
    )

    points = (await svc.get_canonical_biomarker_history("user-a"))["markers"][0]["points"]

    assert [point["observed_at"] for point in points] == [
        "2026-03-10", "2026-04-10", "2026-05-10", None,
    ]
    assert points[-1]["value"] == 4


@pytest.mark.asyncio
async def test_terminal_frozen_report_wins_without_hybrid_live_fields(history_harness):
    history_harness(
        uploads=[upload("frozen", test_date="2026-04-01")],
        biomarkers=[live("frozen", value=999, unit="mg/dL", status="ELEVATED", reference_source="live_only")],
        report_versions=[report("report-new", "frozen", [{
            "name": "Ferritin", "canonical_name": "canonical_ferritin", "value": 19,
            "unit": "ng/mL", "status": "BORDERLINE", "ref_low": 15, "ref_high": 150,
            # reference_source is intentionally absent in the frozen state.
        }])],
    )

    point = (await svc.get_canonical_biomarker_history("user-a"))["markers"][0]["points"][0]

    assert point["source_kind"] == "frozen_report_snapshot"
    assert point["report_version_id"] == "report-new"
    assert point["value"] == 19
    assert point["unit"] == "ng/mL"
    assert point["status"] == "BORDERLINE"
    assert point["reference_source"] is None


@pytest.mark.asyncio
async def test_newest_terminal_report_is_selected_and_non_terminal_is_ignored(history_harness):
    history_harness(
        uploads=[upload("versioned", test_date="2026-04-01")],
        biomarkers=[live("versioned", value=99)],
        report_versions=[
            report("pending-newest", "versioned", [{"name": "Ferritin", "value": 80}], created_at="2026-04-04T00:00:00Z", status="pending"),
            report("terminal-old", "versioned", [{"name": "Ferritin", "value": 20}], created_at="2026-04-02T00:00:00Z"),
            report("terminal-new", "versioned", [{"name": "Ferritin", "value": 30}], created_at="2026-04-03T00:00:00Z", status="blocked"),
        ],
    )

    point = (await svc.get_canonical_biomarker_history("user-a"))["markers"][0]["points"][0]
    assert point["value"] == 30
    assert point["report_version_id"] == "terminal-new"


@pytest.mark.asyncio
async def test_reanalysis_does_not_change_selected_frozen_point(history_harness):
    database = history_harness(
        uploads=[upload("reanalysed", test_date="2026-06-01")],
        biomarkers=[live("reanalysed", value=10)],
        report_versions=[report("frozen-v1", "reanalysed", [{"name": "Ferritin", "value": 5}])],
    )

    first = await svc.get_canonical_biomarker_history("user-a")
    database._rows["biomarkers"] = [live("reanalysed", value=500, status="ELEVATED")]
    second = await svc.get_canonical_biomarker_history("user-a")

    assert first["markers"][0]["points"][0]["value"] == 5
    assert second["markers"][0]["points"][0]["value"] == 5


@pytest.mark.asyncio
async def test_name_fallback_groups_missing_canonical_name_and_excludes_non_clinical_rows(history_harness):
    history_harness(
        uploads=[
            upload("legacy-a", test_date="2026-01-01"),
            upload("legacy-b", test_date="2026-02-01"),
            {**upload("synthetic", test_date="2026-03-01"), "data_origin": "synthetic"},
        ],
        biomarkers=[
            live("legacy-a", canonical_name=None, name="  Ferritin  ", value=10),
            live("legacy-b", canonical_name=None, name="ferritin", value=20),
            live("synthetic", value=999),
        ],
    )

    result = await svc.get_canonical_biomarker_history("user-a")
    assert len(result["markers"]) == 1
    assert result["markers"][0]["canonical_name"] is None
    assert [point["value"] for point in result["markers"][0]["points"]] == [10, 20]


@pytest.mark.asyncio
async def test_empty_history_and_read_service_issue_no_clinical_writes(history_harness):
    database = history_harness(uploads=[])

    assert await svc.get_canonical_biomarker_history("user-a") == {"markers": []}
    assert all(call in {"table:lab_uploads", "select", "eq", "execute"} for call in database.calls)


@pytest.mark.asyncio
async def test_route_uses_only_jwt_subject_and_never_accepts_subject_selector(monkeypatch):
    seen = []

    async def fake_history(user_id):
        seen.append(user_id)
        return {"markers": []}

    monkeypatch.setattr(biomarker_history.svc, "get_canonical_biomarker_history", fake_history)
    app.dependency_overrides[get_current_user] = lambda: {"sub": "user-a"}
    try:
        async with AsyncClient(transport=ASGITransport(app=app), base_url="http://test") as client:
            response = await client.get("/biomarkers/history?user_id=user-b&client_id=user-b&upload_id=foreign")
        assert response.status_code == 200
        assert response.json() == {"markers": []}
        assert seen == ["user-a"]
    finally:
        app.dependency_overrides.clear()
