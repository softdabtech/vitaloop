-- Repair the preflight OID conversion without changing its contract.
GRANT USAGE, CREATE
ON SCHEMA public
TO vitaloop_finalizer;

SET ROLE vitaloop_finalizer;

CREATE OR REPLACE FUNCTION public.autonomous_recovery_schema_preflight()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public'
AS $function$
declare
  finalizer_oid oid;
  service_role_oid oid;
  function_owner oid;
  function_definer boolean;
  function_config text[];
  function_oid oid := 'public.autonomous_recovery_schema_preflight()'::regprocedure::oid;
begin
  -- The preflight is itself a SECURITY DEFINER boundary.  Check its complete
  -- catalog contract on every invocation so later ACL/owner/config drift fails
  -- closed before the worker is considered safe to run.
  select oid into finalizer_oid
  from pg_catalog.pg_roles
  where rolname = 'vitaloop_finalizer'
    and not rolcanlogin and not rolsuper and not rolbypassrls and not rolinherit
    and not rolcreatedb and not rolcreaterole and not rolreplication;
  if finalizer_oid is null then
    raise exception 'autonomous_recovery_schema_not_ready';
  end if;

  select oid into service_role_oid
  from pg_catalog.pg_roles
  where rolname = 'service_role';
  if service_role_oid is null then
    raise exception 'autonomous_recovery_schema_not_ready';
  end if;

  if exists (
    with recursive memberships(oid) as (
      select membership.roleid
      from pg_catalog.pg_auth_members membership
      where membership.member = finalizer_oid
      union
      select membership.roleid
      from memberships inherited
      join pg_catalog.pg_auth_members membership on membership.member = inherited.oid
    )
    select 1 from memberships
  ) then
    raise exception 'autonomous_recovery_schema_not_ready';
  end if;

  select p.proowner, p.prosecdef, p.proconfig
    into function_owner, function_definer, function_config
  from pg_catalog.pg_proc p
  where p.oid = function_oid;
  if function_owner is distinct from finalizer_oid
     or function_definer is not true
     or function_config is distinct from array['search_path=pg_catalog, public']::text[] then
    raise exception 'autonomous_recovery_schema_not_ready';
  end if;

  if exists (
    select 1
    from pg_catalog.pg_proc p
    cross join lateral pg_catalog.aclexplode(
      coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))
    ) acl
    where p.oid = function_oid
      and acl.privilege_type = 'EXECUTE'
      and (
        acl.grantee = 0
        or acl.grantee in (
          select oid from pg_catalog.pg_roles where rolname in ('anon', 'authenticated')
        )
        or acl.grantee not in (p.proowner, service_role_oid)
      )
  ) or not pg_catalog.has_function_privilege(service_role_oid, function_oid, 'EXECUTE')
       or not pg_catalog.has_function_privilege(finalizer_oid, function_oid, 'EXECUTE') then
    raise exception 'autonomous_recovery_schema_not_ready';
  end if;

  if not exists (
    select 1 from pg_catalog.pg_class c
    join pg_catalog.pg_index i on i.indexrelid = c.oid
    where c.relname = 'idx_analysis_followup_work_global_retryable'
      and i.indisvalid and i.indisready
  ) or not exists (
    select 1 from pg_catalog.pg_class c
    join pg_catalog.pg_index i on i.indexrelid = c.oid
    where c.relname = 'idx_analysis_followup_work_global_expired_lease'
      and i.indisvalid and i.indisready
  ) then
    raise exception 'autonomous_recovery_schema_not_ready' using errcode = 'VL503';
  end if;

  return pg_catalog.jsonb_build_object(
    'schema_ready', true,
    'migration_contract', '20261019090000_autonomous_recovery_worker'
  );
exception when others then
  raise exception 'autonomous_recovery_schema_not_ready' using errcode = 'VL503';
end;
$function$

RESET ROLE;

REVOKE CREATE
ON SCHEMA public
FROM vitaloop_finalizer;

-- Pin trigger-function name resolution.
SET ROLE postgres;

ALTER FUNCTION public.enforce_knowledge_rule_governance()
  SET search_path = pg_catalog, public;

ALTER FUNCTION public.prevent_fulfilled_retest_reassignment()
  SET search_path = pg_catalog, public;

ALTER FUNCTION public.set_knowledge_domain_registry_updated_at()
  SET search_path = pg_catalog, public;

ALTER FUNCTION public.sync_knowledge_rule_active_flag()
  SET search_path = pg_catalog, public;

ALTER FUNCTION public.touch_intervention_events_updated_at()
  SET search_path = pg_catalog, public;

ALTER FUNCTION public.touch_organization_rule_packs_updated_at()
  SET search_path = pg_catalog, public;

RESET ROLE;

-- These functions use STABLE formatting/conversion routines.
-- Reclassification changes planner guarantees, not their output.
SET ROLE vitaloop_finalizer;

-- The recovery preflight is an internal service boundary.
REVOKE ALL PRIVILEGES
ON FUNCTION public.autonomous_recovery_schema_preflight()
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.autonomous_recovery_schema_preflight()
TO service_role;


-- Internal finalization and recovery APIs are service-only.
REVOKE ALL PRIVILEGES
ON FUNCTION public.atomic_finalization_schema_preflight()
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.atomic_finalization_schema_preflight()
TO service_role;

REVOKE ALL PRIVILEGES
ON FUNCTION public.claim_analysis_followup_work(uuid,uuid,text,uuid)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.claim_analysis_followup_work(uuid,uuid,text,uuid)
TO service_role;

REVOKE ALL PRIVILEGES
ON FUNCTION public.complete_analysis_followup_work(uuid,uuid,text,uuid,text,text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.complete_analysis_followup_work(uuid,uuid,text,uuid,text,text)
TO service_role;

REVOKE ALL PRIVILEGES
ON FUNCTION public.finalize_lab_analysis(uuid,uuid,uuid,text,bigint,uuid,text,text,jsonb,jsonb)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.finalize_lab_analysis(uuid,uuid,uuid,text,bigint,uuid,text,text,jsonb,jsonb)
TO service_role;

REVOKE ALL PRIVILEGES
ON FUNCTION public.load_analysis_followup_work_payload(uuid,uuid,text)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.load_analysis_followup_work_payload(uuid,uuid,text)
TO service_role;

REVOKE ALL PRIVILEGES
ON FUNCTION public.project_report_protocol(uuid,uuid,uuid)
FROM PUBLIC, anon, authenticated;

GRANT EXECUTE
ON FUNCTION public.project_report_protocol(uuid,uuid,uuid)
TO service_role;

ALTER FUNCTION public.lab_analysis_canon_numeric(jsonb)
  STABLE;

ALTER FUNCTION public.lab_analysis_input_digest(
  uuid,
  text,
  text,
  jsonb
)
  STABLE;

RESET ROLE;
