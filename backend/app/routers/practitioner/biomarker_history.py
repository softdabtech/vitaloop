"""Delegated, read-only canonical biomarker-history route.

This module intentionally stays separate from ``practitioner.clients``.  That
router owns client-management and delegated C.5 write routes, while this route
is the narrow C.10 read boundary and must not import manual-entry machinery.
"""

from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException, status

from app.dependencies_practitioner import PractitionerContext, get_practitioner_context
from app.routers.analysis.biomarker_history import CanonicalBiomarkerHistoryResponse
from app.services import supabase_service as svc


router = APIRouter(prefix="/practitioner", tags=["practitioner"])


def _assert_route_bound_subject(client_id: UUID, ctx: PractitionerContext) -> None:
    """Fail closed unless the path subject is the authorized server subject."""
    if str(client_id) != ctx.client_id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Resolved practitioner client does not match request path",
        )
    if not ctx.org_id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Assignment has no organization",
        )


@router.get(
    "/clients/{client_id}/biomarkers/history",
    response_model=CanonicalBiomarkerHistoryResponse,
)
async def get_client_canonical_biomarker_history(
    client_id: UUID,
    ctx: PractitionerContext = Depends(get_practitioner_context),
) -> CanonicalBiomarkerHistoryResponse:
    """Read canonical history only for the dependency-authorized client."""
    _assert_route_bound_subject(client_id, ctx)
    return CanonicalBiomarkerHistoryResponse(
        **await svc.get_canonical_biomarker_history(ctx.client_id)
    )
