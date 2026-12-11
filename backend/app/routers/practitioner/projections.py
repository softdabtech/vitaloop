"""Owner-scoped Clinical Engine projections for an authorized practitioner.

This is a read adapter over existing persisted server projections, not a
new Clinical Engine or interpretation layer.
"""
from uuid import UUID
from fastapi import APIRouter, Depends
from app.dependencies_practitioner import PractitionerContext,get_practitioner_context
from app.routers.practitioner.biomarker_history import _assert_route_bound_subject
from app.services import supabase_service as svc

router=APIRouter(prefix="/practitioner",tags=["practitioner"])


def _summary(client_id:str,latest:dict|None)->dict:
    if not latest:
        return {"client_id":client_id,"available":False}
    return {
        "client_id":client_id,
        "available":True,
        "generated_at":latest.get("report_generated_at"),
        "report_version_id":latest.get("report_version_id"),
        "upload_id":latest.get("upload_id"),
        "latest_report_status":latest.get("report_status"),
        "measurement_date":latest.get("measurement_date"),
    }


@router.get("/clients/{client_id}/summary")
async def practitioner_client_summary(
    client_id:UUID,
    ctx:PractitionerContext=Depends(get_practitioner_context)
):
    _assert_route_bound_subject(client_id,ctx)
    latest=await svc.get_latest_ready_report(ctx.client_id)
    return _summary(ctx.client_id,latest)


@router.get("/clients/{client_id}/projections")
async def practitioner_client_projections(
    client_id:UUID,
    ctx:PractitionerContext=Depends(get_practitioner_context),
):
    _assert_route_bound_subject(client_id,ctx)
    subject=ctx.client_id
    latest=await svc.get_latest_ready_report(subject)
    # These service functions are already owner-scoped at the Supabase query
    # boundary and reuse persisted clinical artifacts, not browser state.
    labs=await svc.get_user_progress(subject)
    red_flags=await svc.get_user_red_flags(subject)
    timeline=await svc.get_user_timeline(subject)
    score=await svc.get_latest_health_score(subject)
    health_score={"available":score is not None}
    if score:
        for key in ("score","symptom_component","biomarker_component","adherence_component","calculated_at"):
            health_score[key]=score.get(key)
    return {
        "client_id":subject,
        "summary":_summary(subject,latest),
        "lab_results":labs,
        "red_flags":red_flags,
        "timeline":timeline,
        "health_score":health_score,
    }
