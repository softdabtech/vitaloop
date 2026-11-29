begin;

-- Trigger functions execute through their triggers and must not be public RPCs.
alter function public.handle_new_client()
  set search_path = pg_catalog, public;
revoke execute on function public.handle_new_client()
  from public, anon, authenticated;
grant execute on function public.handle_new_client()
  to service_role;

alter function public.handle_new_subscription()
  set search_path = pg_catalog, public;
revoke execute on function public.handle_new_subscription()
  from public, anon, authenticated;
grant execute on function public.handle_new_subscription()
  to service_role;

alter function public.handle_new_user_profile()
  set search_path = pg_catalog, public;
revoke execute on function public.handle_new_user_profile()
  from public, anon, authenticated;
grant execute on function public.handle_new_user_profile()
  to service_role;

alter function public.provision_public_user_from_auth()
  set search_path = pg_catalog, public;
revoke execute on function public.provision_public_user_from_auth()
  from public, anon, authenticated;
grant execute on function public.provision_public_user_from_auth()
  to service_role;

-- Legacy helper is not referenced by a trigger or RLS policy.
alter function public.handle_new_user()
  set search_path = pg_catalog, public;
revoke execute on function public.handle_new_user()
  from public, anon, authenticated;
grant execute on function public.handle_new_user()
  to service_role;

-- This helper is required by authenticated-user RLS, but not by anon.
alter function public.is_org_membership_admin(uuid, uuid)
  set search_path = pg_catalog, public;
revoke execute on function public.is_org_membership_admin(uuid, uuid)
  from public, anon, authenticated;
grant execute on function public.is_org_membership_admin(uuid, uuid)
  to authenticated, service_role;

alter policy "OrgMemberships: admins see org members"
  on public.organization_memberships
  to authenticated
  using (
    public.is_org_membership_admin(
      organization_id,
      (select auth.uid())
    )
  );

commit;

REVOKE CREATE ON SCHEMA public FROM vitaloop_finalizer;
