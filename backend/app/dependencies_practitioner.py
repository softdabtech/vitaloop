"""Dependencies for practitioner-scoped clinical routes.

The CRM assignment and explicit ``clinical_summary`` consent are the
server-side authorization boundary.  Neither is inferred from Cab2 state or
from a client identifier supplied by the browser.
"""

from dataclasses import dataclass
from types import MappingProxyType
from typing import Any, Mapping
from uuid import UUID

from fastapi import Depends, HTTPException, status

from app.dependencies_crm import UserContext, require_practitioner
from app.services import supabase_service as svc
from app.services.crm_service import PractitionerService


@dataclass(frozen=True)
class PractitionerContext:
    """Immutable authorization context for a selected, assigned client."""

    practitioner_id: str
    client_id: str
    org_id: str | None
    plan_type: str
    client_limit: int
    current_clients: int
    jwt_payload: Mapping[str, Any]


async def get_practitioner_context(
    client_id: UUID,
    practitioner: UserContext = Depends(require_practitioner),
) -> PractitionerContext:
    """Resolve one active practitioner-to-client assignment.

    This mirrors the ``practitioner_assignments`` check in the existing CRM
    clinical-summary route, preserving a second authorization check there.
    """
    # Assignment FK uses public.practitioners.id, consent FK auth.users.id.
    practitioner_record = await PractitionerService().get_practitioner_for_user(practitioner.user_id)
    if not practitioner_record or not practitioner_record.get("id"):
        raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="Practitioner profile not found")
    sb = svc._get_supabase()
    assignment_response = await svc._run(
        lambda: sb.table("practitioner_assignments")
        .select("organization_id, status")
        .eq("practitioner_id", str(practitioner_record["id"]))
        .eq("client_user_id", str(client_id))
        .eq("status", "active")
        .limit(1)
        .execute()
    )
    assignment = assignment_response.data[0] if assignment_response.data else None
    if not assignment:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="No active practitioner assignment for this client",
        )

    consent_response = await svc._run(
        lambda: sb.table("practitioner_client_consents")
        .select("id")
        .eq("practitioner_id", str(practitioner.user_id))
        .eq("client_user_id", str(client_id))
        .eq("organization_id", str(assignment["organization_id"]))
        .eq("scope", "clinical_summary")
        .eq("status", "granted")
        .limit(1)
        .execute()
    )
    if not consent_response.data:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Client consent is required for practitioner clinical access",
        )

    practitioner_record = await PractitionerService().reconcile_entitled_capacity(practitioner.user_id, practitioner_record)
    if not practitioner_record:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Practitioner profile not found",
        )

    return PractitionerContext(
        practitioner_id=str(practitioner.user_id),
        client_id=str(client_id),
        org_id=str(assignment["organization_id"]) if assignment.get("organization_id") else None,
        plan_type=practitioner.plan_type,
        client_limit=int(practitioner_record.get("max_clients") or 0),
        current_clients=int(practitioner_record.get("current_clients") or 0),
        jwt_payload=MappingProxyType(dict(practitioner.jwt_payload)),
    )
