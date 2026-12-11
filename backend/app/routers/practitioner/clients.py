"""Practitioner-scoped client list.

Security: user identity and active Nutritionist entitlement are resolved
server-side; no client selector or organization selector from the browser
is trusted. Only active assignments with granted clinical_summary consent
are disclosed; everyone else is excluded. No writes in this route.
"""
from uuid import UUID

from fastapi import APIRouter, Depends, HTTPException
from app.dependencies_crm import UserContext, require_practitioner
from app.services import supabase_service as svc
from app.services.crm_service import PractitionerService

router = APIRouter(prefix="/practitioner", tags=["practitioner"])


async def _select(sb, table: str, cols: str, column: str, value: str) -> list[dict]:
    response = await svc._run(
        lambda: sb.table(table).select(cols).eq(column, value).execute()
    )
    return response.data or []


@router.get("/clients")
async def list_practitioner_clients(
    ctx: UserContext = Depends(require_practitioner),
):
    practitioner_id = str(ctx.user_id)
    practitioner = await PractitionerService().get_practitioner_for_user(ctx.user_id)
    if not practitioner:
        # Do not expose any cross-tenant/client data on unresolved identity.
        raise HTTPException(status_code=403, detail="Practitioner profile not found")

    practitioner_record_id = str(practitioner.get("id") or "")
    if not practitioner_record_id:
        raise HTTPException(status_code=403, detail="Practitioner profile not found")
    sb = svc._get_supabase()
    assignments = await _select(
        sb, "practitioner_assignments",
        "client_user_id,organization_id,status,updated_at",
        "practitioner_id", practitioner_record_id,
    )
    active = [
        a for a in assignments if a.get("status") == "active"
        and a.get("organization_id") and a.get("client_user_id")
    ]
    consent_rows = await _select(
        sb, "practitioner_client_consents",
        "client_user_id,organization_id,scope,status",
        "practitioner_id", practitioner_id,
    )
    approved = {
        (c.get("client_user_id"), c.get("organization_id"))
        for c in consent_rows
        if c.get("scope") == "clinical_summary" and c.get("status") == "granted"
    }
    client_ids = sorted({
        str(a["client_user_id"]) for a in active
        if (a["client_user_id"], a["organization_id"]) in approved
    })
    clients = []
    if client_ids:
        response = await svc._run(
            lambda: sb.table("users")
            .select("id,full_name,email")
            .in_("id", client_ids)
            .execute()
        )
        clients = [
            {"id": str(u["id"]), "name": u.get("full_name"), "email": u.get("email")}
            for u in (response.data or []) if str(u.get("id")) in client_ids
        ]
    client_by_id = {str(u.get("id")): u for u in (response.data or [])} if client_ids else {}
    items = []
    for assignment in active:
        client_id = str(assignment["client_user_id"])
        if (assignment["client_user_id"], assignment["organization_id"]) not in approved:
            continue
        user = client_by_id.get(client_id)
        if not user:
            continue
        items.append({
            "client_user_id": client_id,
            "organization_id": assignment["organization_id"],
            "updated_at": assignment.get("updated_at"),
            "client": {
                "id": client_id,
                "full_name": user.get("full_name"),
                "email": user.get("email"),
            },
        })
    # 'current' is the server-scoped number of active assignments, not
    # the number of consented clients visible in this limited view.
    current = len({str(a["client_user_id"]) for a in active})
    max_count = max(0, int(practitioner.get("max_clients") or 0))
    return {
        "items": items,
        "clients": clients,
        "current": current,
        "max": max_count,
        "current_clients": current,
        "max_clients": max_count,
    }
