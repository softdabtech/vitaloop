"""Read-only versioned report history, with owner and practitioner boundaries.

Returns stored immutable report versions. Never regenerates Clinical Engine
data, writes clinical state or exposes internal frozen_protocol_evidence.
"""
from uuid import UUID
from fastapi import APIRouter, Depends, HTTPException

from app.dependencies import get_current_user
from app.dependencies_practitioner import PractitionerContext, get_practitioner_context
from app.routers.practitioner.biomarker_history import _assert_route_bound_subject
from app.services import supabase_service as svc
from app.services.report_history import _public_explainability
from app.services.safety import (
    sanitize_knowledge_report_for_safety,
    sanitize_protocol_for_safety,
    sanitize_safety_result_for_output,
)
from app.services.safety.verification import suppress_unverified_safety_claims

router = APIRouter(tags=["report-history"])


def _public_frozen(row: dict) -> dict:
    locale = row.get("locale") or "en"
    report_id = str(row["id"])
    return {
        "report_version_id": report_id,
        "upload_id": str(row["upload_id"]) if row.get("upload_id") else None,
        "created_at": row.get("created_at"),
        "locale": locale,
        "status": row.get("status"),
        "version": row.get("version"),
        "knowledge_report": sanitize_knowledge_report_for_safety(
            row.get("knowledge_report"), locale=locale,
        ),
        "protocol": sanitize_protocol_for_safety(
            row.get("protocol"), profile=None, locale=locale,
        ),
        "safety_result": suppress_unverified_safety_claims(
            sanitize_safety_result_for_output(
                row.get("safety_result"), locale=locale,
            )
        ),
        "explainability": sanitize_safety_result_for_output(
            _public_explainability(row.get("explainability")), locale=locale,
        ),
    }


async def _detail(owner_id: str, report_id: UUID) -> dict:
    row = await svc.get_frozen_report_version_for_user(owner_id, str(report_id))
    if not row:
        raise HTTPException(status_code=404, detail="Report version not found")
    return _public_frozen(row)


@router.get("/insights/report-history")
async def list_self_report_history(user: dict = Depends(get_current_user)):
    return {"items": await svc.list_report_versions_for_user(user["sub"])}


@router.get("/insights/report-history/{report_version_id}")
async def get_self_report_history_detail(
    report_version_id: UUID, user: dict = Depends(get_current_user)
):
    return await _detail(user["sub"], report_version_id)


@router.get("/practitioner/clients/{client_id}/report-history")
async def list_practitioner_report_history(
    client_id: UUID,
    ctx: PractitionerContext = Depends(get_practitioner_context),
):
    _assert_route_bound_subject(client_id, ctx)
    return {
        "client_id": ctx.client_id,
        "items": await svc.list_report_versions_for_user(ctx.client_id),
    }


@router.get("/practitioner/clients/{client_id}/report-history/{report_version_id}")
async def get_practitioner_report_history_detail(
    client_id: UUID,
    report_version_id: UUID,
    ctx: PractitionerContext = Depends(get_practitioner_context),
):
    _assert_route_bound_subject(client_id, ctx)
    return {
        "client_id": ctx.client_id,
        "report": await _detail(ctx.client_id, report_version_id),
    }
