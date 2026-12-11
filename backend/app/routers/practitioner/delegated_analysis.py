"""Server-authorized practitioner upload and manual analysis delegation.

The bearer token always identifies the practitioner. Client identity is resolved
from the path only after a server-side active assignment and explicit consent.
The existing CE handlers process under that checked client subject.
"""
from uuid import UUID

from fastapi import APIRouter, Depends, File, Form, Header, Request, UploadFile

from app.dependencies_practitioner import (
    PractitionerContext, get_practitioner_context,
)
from app.routers.practitioner.biomarker_history import _assert_route_bound_subject
from app.routers.analysis.analyze import (
    ManualAnalysisRequest, AnalyzeResponse,
    analyze_manual_biomarkers, analyze_lab_file,
)
from app.services import supabase_service as svc

router = APIRouter(prefix="/practitioner", tags=["practitioner"])


async def _audit_delegation(ctx: PractitionerContext, action: str) -> None:
    """Fail closed when the pre-write audit entry cannot be recorded."""
    sb = svc._get_supabase()
    await svc._run(
        lambda: sb.table("practitioner_audit_log")
        .insert({
            "practitioner_id": ctx.practitioner_id,
            "client_id": ctx.client_id,
            "action": action,
            "metadata": {"scope": "clinical_summary", "entry": "cab2_delegated"},
        })
        .execute()
    )


@router.post("/clients/{client_id}/analyze/manual", response_model=AnalyzeResponse, status_code=201)
async def delegated_manual_analysis(
    client_id: UUID,
    request: ManualAnalysisRequest,
    http_request: Request,
    ctx: PractitionerContext = Depends(get_practitioner_context),
):
    _assert_route_bound_subject(client_id, ctx)
    await _audit_delegation(ctx, "delegated_manual_started")
    return await analyze_manual_biomarkers(
        request=request,
        http_request=http_request,
        current_user={"sub": ctx.client_id},
    )


@router.post("/clients/{client_id}/analyze/pdf")
async def delegated_pdf_analysis(
    client_id: UUID,
    http_request: Request,
    file: UploadFile = File(...),
    laboratory_name: str | None = Form(default=None),
    symptom_context: str | None = Form(default=None),
    idempotency_key: str | None = Header(default=None, alias="X-Idempotency-Key"),
    ctx: PractitionerContext = Depends(get_practitioner_context),
):
    _assert_route_bound_subject(client_id, ctx)
    # Preserve the original analyzer's independently validated file limits,
    # idempotency handling, quality gate and storage security.
    await _audit_delegation(ctx, "delegated_file_started")
    return await analyze_lab_file(
        request=http_request,
        file=file,
        lab_name=laboratory_name,
        symptoms=[],
        current_user={"sub": ctx.client_id},
        idempotency_key=idempotency_key,
    )
