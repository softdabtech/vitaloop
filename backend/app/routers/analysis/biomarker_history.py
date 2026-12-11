"""Self-only, read-only canonical biomarker history projection."""

from typing import Literal

from fastapi import APIRouter, Depends
from pydantic import BaseModel

from app.dependencies import get_current_user
from app.services import supabase_service as svc


router = APIRouter()


class CanonicalBiomarkerHistoryPoint(BaseModel):
    observed_at: str | None = None
    date_source: str | None = None
    date_confidence: str | None = None
    value: float | None = None
    unit: str | None = None
    status: str | None = None
    ref_low: float | None = None
    ref_high: float | None = None
    reference_source: str | None = None
    upload_id: str
    report_version_id: str | None = None
    source_kind: Literal["frozen_report_snapshot", "live_biomarker"]


class CanonicalBiomarkerHistoryMarker(BaseModel):
    canonical_name: str | None = None
    name: str
    points: list[CanonicalBiomarkerHistoryPoint]


class CanonicalBiomarkerHistoryResponse(BaseModel):
    markers: list[CanonicalBiomarkerHistoryMarker]


@router.get("/history", response_model=CanonicalBiomarkerHistoryResponse)
async def get_biomarker_history(
    current_user: dict = Depends(get_current_user),
) -> CanonicalBiomarkerHistoryResponse:
    """Read only the authenticated subject's stored clinical biomarker history.

    There is deliberately no user/client/upload/report selector in this route.
    A future delegated practitioner contract is out of scope for C.10.1.
    """
    return CanonicalBiomarkerHistoryResponse(
        **await svc.get_canonical_biomarker_history(str(current_user["sub"]))
    )
