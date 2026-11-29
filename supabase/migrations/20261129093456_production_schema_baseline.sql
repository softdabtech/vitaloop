


SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


CREATE SCHEMA IF NOT EXISTS "public";


ALTER SCHEMA "public" OWNER TO "pg_database_owner";


COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE OR REPLACE FUNCTION "public"."atomic_finalization_schema_preflight"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare
  finalizer_oid oid;
  required_functions text[] := array[
    'lab_analysis_enc', 'lab_analysis_canon_numeric', 'lab_analysis_num_eq',
    'lab_analysis_validate_projection', 'lab_analysis_input_digest',
    'lab_analysis_validate_report', 'lab_analysis_recovery_payload_hash',
    'finalize_lab_analysis', 'claim_analysis_followup_work',
    'complete_analysis_followup_work', 'load_analysis_followup_work_payload',
    'project_report_protocol', 'atomic_finalization_schema_preflight'
  ];
  exposed_rpcs text[] := array[
    'finalize_lab_analysis', 'claim_analysis_followup_work',
    'complete_analysis_followup_work', 'load_analysis_followup_work_payload',
    'project_report_protocol', 'atomic_finalization_schema_preflight'
  ];
begin
  select oid into finalizer_oid
  from pg_catalog.pg_roles
  where rolname = 'vitaloop_finalizer'
    and not rolcanlogin and not rolsuper and not rolbypassrls and not rolinherit
    and not rolcreatedb and not rolcreaterole and not rolreplication;
  if finalizer_oid is null then
    raise exception 'atomic_finalization_schema_not_ready';
  end if;

  if exists (
    with recursive memberships(oid) as (
      select membership.roleid
      from pg_catalog.pg_auth_members membership
      join pg_catalog.pg_roles member on member.oid = membership.member
      where member.rolname = 'vitaloop_finalizer'
      union
      select membership.roleid
      from memberships inherited
      join pg_catalog.pg_auth_members membership on membership.member = inherited.oid
    )
    select 1 from memberships
  ) then
    raise exception 'atomic_finalization_schema_not_ready';
  end if;

  if (select count(*) from pg_catalog.pg_class
      where oid in ('public.analysis_operations'::regclass, 'public.analysis_followup_work'::regclass)
        and relrowsecurity) <> 2 then
    raise exception 'atomic_finalization_schema_not_ready';
  end if;

  if exists (
    select 1
    from pg_catalog.pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.proname = any(required_functions)
      and (
        p.proowner <> finalizer_oid
        or p.proconfig is null
        or (p.proname = any(exposed_rpcs) and not p.prosecdef)
        or (p.proname <> all(exposed_rpcs) and p.prosecdef)
      )
  ) or (select count(*) from pg_catalog.pg_proc
         where pronamespace = 'public'::regnamespace and proname = any(required_functions))
       <> array_length(required_functions, 1) then
    raise exception 'atomic_finalization_schema_not_ready';
  end if;

  if exists (
    select 1
    from pg_catalog.pg_proc p
    cross join lateral pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) acl
    where p.pronamespace = 'public'::regnamespace
      and p.proname = any(required_functions)
      and acl.privilege_type = 'EXECUTE'
      and (
        acl.grantee = 0
        or acl.grantee in (select oid from pg_catalog.pg_roles where rolname in ('anon', 'authenticated'))
        or (p.proname = any(exposed_rpcs)
            and acl.grantee <> p.proowner
            and acl.grantee not in (select oid from pg_catalog.pg_roles where rolname = 'service_role'))
        or (p.proname <> all(exposed_rpcs) and acl.grantee <> p.proowner)
      )
  ) then
    raise exception 'atomic_finalization_schema_not_ready';
  end if;

  return pg_catalog.jsonb_build_object(
    'schema_ready', true,
    'migration_contract', '20261016120000_atomic_lab_analysis_finalization'
  );
exception when others then
  raise exception 'atomic_finalization_schema_not_ready' using errcode = 'VL503';
end;
$$;


ALTER FUNCTION "public"."atomic_finalization_schema_preflight"() OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."autonomous_recovery_schema_preflight"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare
  finalizer_oid oid;
  service_role_oid oid;
  function_owner oid;
  function_definer boolean;
  function_config text[];
  function_oid oid := 'public.autonomous_recovery_schema_preflight()'::regprocedure;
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
$$;


ALTER FUNCTION "public"."autonomous_recovery_schema_preflight"() OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."bind_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") RETURNS boolean
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  update public.analysis_upload_idempotency
  set upload_id = p_upload_id,
      updated_at = now()
  where user_id = p_user_id
    and idempotency_key_hash = p_idempotency_key_hash
    and request_hash = p_request_hash
    and state = 'processing'
    and (upload_id is null or upload_id = p_upload_id);
  return found;
end;
$$;


ALTER FUNCTION "public"."bind_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."claim_analysis_followup_work"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text", "p_lease_token" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare work public.analysis_followup_work%rowtype;
begin
  if p_user_id is null or p_report_version_id is null or p_lease_token is null
     or p_effect_type is null or p_effect_type not in (
       'retest_obligations', 'retest_fulfillment', 'lab_plan_fulfillment',
       'safety_events', 'intelligence_artifacts', 'protocol', 'timeline', 'audit'
     ) then
    raise exception 'invalid_followup_claim' using errcode = 'VL422';
  end if;
  select * into work from public.analysis_followup_work
  where user_id = p_user_id and report_version_id = p_report_version_id and effect_type = p_effect_type
  for update;
  if not found then
    raise exception 'followup_work_not_found' using errcode = 'VL404';
  end if;
  if work.status = 'completed' then
    return pg_catalog.jsonb_build_object('claimed', false, 'status', 'completed', 'attempt_count', work.attempt_count);
  end if;
  if work.status = 'failed' then
    return pg_catalog.jsonb_build_object('claimed', false, 'status', 'failed', 'attempt_count', work.attempt_count);
  end if;
  if work.attempt_count >= 5 then
    update public.analysis_followup_work
    set status = 'failed', lease_token = null, lease_expires_at = null,
        last_error_code = 'retry_limit_reached', updated_at = pg_catalog.clock_timestamp()
    where report_version_id = p_report_version_id and effect_type = p_effect_type;
    return pg_catalog.jsonb_build_object('claimed', false, 'status', 'failed', 'attempt_count', work.attempt_count);
  end if;
  if work.status = 'processing' and work.lease_expires_at is not null
     and work.lease_expires_at > pg_catalog.clock_timestamp() then
    return pg_catalog.jsonb_build_object('claimed', false, 'status', 'processing', 'attempt_count', work.attempt_count);
  end if;
  update public.analysis_followup_work
  set status = 'processing', attempt_count = attempt_count + 1, lease_token = p_lease_token,
      lease_expires_at = pg_catalog.clock_timestamp() + interval '5 minutes',
      updated_at = pg_catalog.clock_timestamp(), last_error_code = null
  where report_version_id = p_report_version_id and effect_type = p_effect_type;
  return pg_catalog.jsonb_build_object('claimed', true, 'status', 'processing', 'attempt_count', work.attempt_count + 1);
end;
$$;


ALTER FUNCTION "public"."claim_analysis_followup_work"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text", "p_lease_token" "uuid") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."complete_analysis_followup_work"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text", "p_lease_token" "uuid", "p_status" "text", "p_error_code" "text" DEFAULT NULL::"text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare work public.analysis_followup_work%rowtype;
begin
  if p_user_id is null or p_report_version_id is null or p_lease_token is null
     or p_effect_type is null or p_status not in ('completed', 'failed', 'retryable') then
    raise exception 'invalid_followup_completion' using errcode = 'VL422';
  end if;
  select * into work from public.analysis_followup_work
  where user_id = p_user_id and report_version_id = p_report_version_id and effect_type = p_effect_type
  for update;
  if not found then
    raise exception 'followup_work_not_found' using errcode = 'VL404';
  end if;
  if work.status <> 'processing' or work.lease_token is distinct from p_lease_token
     or work.lease_expires_at is null or work.lease_expires_at <= pg_catalog.clock_timestamp() then
    raise exception 'followup_work_lease_conflict' using errcode = 'VL409';
  end if;
  update public.analysis_followup_work
  set status = p_status, lease_token = null, lease_expires_at = null,
      last_error_code = case when p_status = 'completed' then null else left(coalesce(p_error_code, 'followup_failed'), 120) end,
      completed_at = case when p_status = 'completed' then pg_catalog.clock_timestamp() else null end,
      updated_at = pg_catalog.clock_timestamp()
  where report_version_id = p_report_version_id and effect_type = p_effect_type;
  return pg_catalog.jsonb_build_object('completed', p_status = 'completed', 'status', p_status);
end;
$$;


ALTER FUNCTION "public"."complete_analysis_followup_work"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text", "p_lease_token" "uuid", "p_status" "text", "p_error_code" "text") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."complete_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") RETURNS boolean
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  update public.analysis_upload_idempotency
  set state = 'completed',
      updated_at = now()
  where user_id = p_user_id
    and idempotency_key_hash = p_idempotency_key_hash
    and request_hash = p_request_hash
    and upload_id = p_upload_id
    and state = 'processing';
  return found;
end;
$$;


ALTER FUNCTION "public"."complete_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."enforce_knowledge_rule_governance"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  if tg_op = 'UPDATE' then
    if coalesce(new.change_note, '') = '' then
      raise exception 'knowledge_rules update requires change_note to prevent silent auto-update';
    end if;

    if new.last_modified_by is null and coalesce(new.change_note, '') <> 'stage_18_seed' then
      raise exception 'knowledge_rules update requires last_modified_by';
    end if;

    if new.governance_status in ('reviewed', 'active') and new.medical_reviewed_at is null then
      raise exception 'knowledge_rules reviewed/active status requires medical_reviewed_at';
    end if;

    if position('confirmed diagnosis' in lower(coalesce(new.explanation_template, ''))) > 0 then
      raise exception 'knowledge_rules explanation_template must not contain confirmed diagnosis wording';
    end if;

    if position('confirmed diagnosis' in lower(coalesce((new.outputs->>'summary')::text, ''))) > 0 then
      raise exception 'knowledge_rules outputs.summary must not contain confirmed diagnosis wording';
    end if;
  end if;

  return new;
end;
$$;


ALTER FUNCTION "public"."enforce_knowledge_rule_governance"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."finalize_lab_analysis"("p_user_id" "uuid", "p_upload_id" "uuid", "p_operation_key" "uuid", "p_input_hash" "text", "p_base_generation" bigint, "p_report_version_id" "uuid", "p_locale" "text", "p_pipeline_version" "text", "p_biomarkers" "jsonb", "p_report" "jsonb") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare
  cur_gen bigint;
  op public.analysis_operations%rowtype;
  new_gen bigint;
begin
  if p_user_id is null or p_upload_id is null or p_operation_key is null
     or p_report_version_id is null or p_base_generation is null or p_input_hash is null
     or p_locale is null or p_pipeline_version is null then
    raise exception 'invalid_arguments' using errcode = 'VL422';
  end if;

  -- 0. Serialize on the operation identity first (covers the same key used on different uploads).
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('vl:op:' || p_user_id::text || ':' || p_operation_key::text, 0));

  -- 1. Lock the owner-scoped upload row (serializes every operation on this upload).
  select u.analysis_generation into cur_gen
  from public.lab_uploads u
  where u.id = p_upload_id and u.user_id = p_user_id
  for update;
  if not found then
    raise exception 'upload_not_found' using errcode = 'VL404';
  end if;

  -- 2. Replay lookup FIRST, before any generation check or validation.
  select * into op from public.analysis_operations o
  where o.user_id = p_user_id and o.operation_key = p_operation_key;
  if found then
    if op.upload_id = p_upload_id and op.input_hash = p_input_hash then
      return pg_catalog.jsonb_build_object('status', 'committed', 'replay', true,
        'report_version_id', op.report_version_id, 'generation', op.generation_after);
    end if;
    raise exception 'idempotency_conflict' using errcode = 'VL409';
  end if;

  -- 3. New operation only: stale writers are rejected without writes.
  if cur_gen <> p_base_generation then
    raise exception 'stale_operation' using errcode = 'VL409';
  end if;

  -- 4. Strict input validation (hash recomputed here; never trusted as supplied).
  perform public.lab_analysis_validate_projection(p_biomarkers);
  if pg_catalog.jsonb_array_length(p_biomarkers) = 0 then
    raise exception 'empty_biomarkers' using errcode = 'VL422';
  end if;
  if public.lab_analysis_input_digest(p_upload_id, p_locale, p_pipeline_version, p_biomarkers)
     is distinct from p_input_hash then
    raise exception 'input_hash_mismatch' using errcode = 'VL422';
  end if;
  perform public.lab_analysis_validate_report(p_report, p_report_version_id, p_locale, p_biomarkers);

  -- 5. Atomic replacement.
  delete from public.biomarkers b where b.upload_id = p_upload_id and b.user_id = p_user_id;
  insert into public.biomarkers
    (upload_id, user_id, name, value, unit, ref_low, ref_high, status, category,
     canonical_name, reference_source, unevaluated_reason)
  select p_upload_id, p_user_id, r.name, r.value, r.unit, r.ref_low, r.ref_high, r.status, r.category,
         r.canonical_name, r.reference_source, r.unevaluated_reason
  from pg_catalog.jsonb_to_recordset(p_biomarkers) as r(
    name text, value numeric(18,6), unit text, ref_low numeric(18,6), ref_high numeric(18,6),
    status text, category text, canonical_name text, reference_source text, unevaluated_reason text);

  -- 6. Frozen report: plain insert (duplicate id fails and rolls back; never overwrites).
  insert into public.report_versions
    (id, user_id, upload_id, version, locale, input_snapshot, knowledge_report, protocol,
     safety_result, explainability, status)
  values (p_report_version_id, p_user_id, p_upload_id, p_report ->> 'version', p_locale,
          p_report -> 'input_snapshot', p_report -> 'knowledge_report', p_report -> 'protocol',
          p_report -> 'safety_result', p_report -> 'explainability', p_report ->> 'status');

  -- 7. Advance generation, mark done, record the operation.
  new_gen := cur_gen + 1;
  update public.lab_uploads set analysis_generation = new_gen, status = 'done'
  where id = p_upload_id and user_id = p_user_id;
  insert into public.analysis_operations
    (user_id, operation_key, upload_id, input_hash, report_version_id, generation_before, generation_after)
  values (p_user_id, p_operation_key, p_upload_id, p_input_hash, p_report_version_id, cur_gen, new_gen);

  -- 8. Durable recovery foundation. Each payload is frozen in this same
  -- transaction; recovery never observes this request's regenerated output.
  insert into public.analysis_followup_work
    (user_id, upload_id, report_version_id, effect_type, status, work_payload, work_payload_hash)
  select p_user_id, p_upload_id, p_report_version_id, effect_type, 'pending', payload,
         public.lab_analysis_recovery_payload_hash(payload)
  from (
    select effect_type,
      pg_catalog.jsonb_build_object(
        'schema', 'analysis_recovery_work_payload_v1',
        'report_version_id', p_report_version_id::text,
        'user_id', p_user_id::text,
        'upload_id', p_upload_id::text,
        'effect_type', effect_type,
        'input_hash', p_input_hash,
        'data', case effect_type
          when 'retest_obligations' then pg_catalog.jsonb_build_object(
            'retest_plan', coalesce(p_report -> 'knowledge_report' -> 'retest_plan', '[]'::jsonb))
          when 'retest_fulfillment' then pg_catalog.jsonb_build_object(
            'biomarkers', p_biomarkers,
            'source_metadata', coalesce(p_report -> 'input_snapshot' -> 'source', '{}'::jsonb))
          when 'lab_plan_fulfillment' then pg_catalog.jsonb_build_object('biomarkers', p_biomarkers)
          when 'safety_events' then pg_catalog.jsonb_build_object(
            'safety_events', coalesce(p_report -> 'safety_result' -> 'safety_events', '[]'::jsonb))
          when 'intelligence_artifacts' then pg_catalog.jsonb_build_object(
            'analysis_input_quality_gate', p_report -> 'input_snapshot' -> 'analysis_input_quality_gate',
            'clinical_data_integrity', p_report -> 'input_snapshot' -> 'clinical_data_integrity',
            'evidence_gaps', p_report -> 'input_snapshot' -> 'evidence_gaps',
            'health_states', p_report -> 'input_snapshot' -> 'health_states')
          when 'protocol' then pg_catalog.jsonb_build_object(
            'historical_protocol', p_report -> 'protocol',
            'projection', p_report -> 'input_snapshot' -> 'protocol_projection')
          when 'timeline' then pg_catalog.jsonb_build_object(
            'event_type', 'lab_analyzed',
            'summary', 'Lab report analyzed',
            'metadata', pg_catalog.jsonb_build_object(
              'upload_id', p_upload_id::text,
              'report_version_id', p_report_version_id::text,
              'biomarker_count', pg_catalog.jsonb_array_length(p_biomarkers)))
          when 'audit' then pg_catalog.jsonb_build_object(
            'action', 'create', 'entity_type', 'report_version',
            'entity_id', p_report_version_id::text,
            'new_value', pg_catalog.jsonb_build_object('upload_id', p_upload_id::text,
                                                        'biomarker_count', pg_catalog.jsonb_array_length(p_biomarkers)))
        end
      ) as payload
    from pg_catalog.unnest(array[
      'retest_obligations', 'retest_fulfillment', 'lab_plan_fulfillment',
      'safety_events', 'intelligence_artifacts', 'protocol', 'timeline', 'audit'
    ]::text[]) as effect_type
  ) frozen_work;

  return pg_catalog.jsonb_build_object('status', 'committed', 'replay', false,
    'report_version_id', p_report_version_id, 'generation', new_gen);
end;
$$;


ALTER FUNCTION "public"."finalize_lab_analysis"("p_user_id" "uuid", "p_upload_id" "uuid", "p_operation_key" "uuid", "p_input_hash" "text", "p_base_generation" bigint, "p_report_version_id" "uuid", "p_locale" "text", "p_pipeline_version" "text", "p_biomarkers" "jsonb", "p_report" "jsonb") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."handle_new_client"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
IF NOT EXISTS (SELECT 1 FROM public.clients WHERE user_id = NEW.id) THEN
INSERT INTO public.clients (user_id, onboarding_status)
VALUES (NEW.id, 'started');
END IF;
RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."handle_new_client"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."handle_new_subscription"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
IF NOT EXISTS (SELECT 1 FROM public.subscriptions WHERE user_id = NEW.id AND status = 'active') THEN
INSERT INTO public.subscriptions (user_id, plan_name, status)
VALUES (NEW.id, 'free', 'active');
END IF;
RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."handle_new_subscription"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."handle_new_user"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  INSERT INTO public.users (id, email, sub_status, subscription_status)
  VALUES (NEW.id, NEW.email, 'free', 'free')
  ON CONFLICT (id) DO UPDATE
  SET email = EXCLUDED.email;

  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."handle_new_user"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."handle_new_user_profile"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
BEGIN
  INSERT INTO public.user_profile (id) VALUES (NEW.id) ON CONFLICT DO NOTHING;
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."handle_new_user_profile"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."is_org_membership_admin"("target_org_id" "uuid", "actor_user_id" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO 'public'
    AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.organization_memberships om
    WHERE om.organization_id = target_org_id
      AND om.user_id = actor_user_id
      AND COALESCE(om.status::text, 'active') = 'active'
      AND om.role IN ('org_owner', 'client_admin', 'manager')
  );
$$;


ALTER FUNCTION "public"."is_org_membership_admin"("target_org_id" "uuid", "actor_user_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."lab_analysis_canon_numeric"("p_value" "jsonb") RETURNS "text"
    LANGUAGE "plpgsql" IMMUTABLE
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare v numeric;
begin
  if p_value is null or pg_catalog.jsonb_typeof(p_value) = 'null' then
    return null;
  end if;
  if pg_catalog.jsonb_typeof(p_value) <> 'number' then
    raise exception 'numeric_type' using errcode = 'VL422';
  end if;
  v := (p_value #>> '{}')::numeric;
  if pg_catalog.abs(v) >= 1000000000 then
    raise exception 'numeric_out_of_range' using errcode = 'VL422';
  end if;
  if v <> pg_catalog.round(v, 6) then
    raise exception 'numeric_precision_loss' using errcode = 'VL422';
  end if;
  if v = 0 then v := 0; end if;
  -- `0` is required before the decimal point: `FM...9.000000` formats zero as `.000000`.
  return to_char(pg_catalog.round(v, 6), 'FM9999999990.000000');
end;
$$;


ALTER FUNCTION "public"."lab_analysis_canon_numeric"("p_value" "jsonb") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."lab_analysis_enc"("p" "text") RETURNS "text"
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$ select case when p is null then 'N;' else 'S' || pg_catalog.char_length(p)::text || ':' || p || ';' end $$;


ALTER FUNCTION "public"."lab_analysis_enc"("p" "text") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."lab_analysis_input_digest"("p_upload_id" "uuid", "p_locale" "text", "p_pipeline_version" "text", "p_rows" "jsonb") RETURNS "text"
    LANGUAGE "plpgsql" IMMUTABLE
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare body text;
begin
  perform public.lab_analysis_validate_projection(p_rows);
  select coalesce(pg_catalog.string_agg(row_text, '' order by name_key collate "C"), '')
  into body
  from (
    select e ->> 'name' as name_key,
      public.lab_analysis_enc(e ->> 'name')
      || public.lab_analysis_enc(public.lab_analysis_canon_numeric(e -> 'value'))
      || public.lab_analysis_enc(e ->> 'unit')
      || public.lab_analysis_enc(public.lab_analysis_canon_numeric(e -> 'ref_low'))
      || public.lab_analysis_enc(public.lab_analysis_canon_numeric(e -> 'ref_high'))
      || public.lab_analysis_enc(e ->> 'status')
      || public.lab_analysis_enc(e ->> 'category')
      || public.lab_analysis_enc(e ->> 'canonical_name')
      || public.lab_analysis_enc(e ->> 'reference_source')
      || public.lab_analysis_enc(e ->> 'unevaluated_reason') as row_text
    from pg_catalog.jsonb_array_elements(p_rows) e
  ) q;
  body := 'VLH1;' || public.lab_analysis_enc(p_upload_id::text)
    || public.lab_analysis_enc(coalesce(p_locale, ''))
    || public.lab_analysis_enc(coalesce(p_pipeline_version, ''))
    || 'R' || pg_catalog.jsonb_array_length(p_rows)::text || ';' || body;
  return pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(body, 'UTF8')), 'hex');
end;
$$;


ALTER FUNCTION "public"."lab_analysis_input_digest"("p_upload_id" "uuid", "p_locale" "text", "p_pipeline_version" "text", "p_rows" "jsonb") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."lab_analysis_num_eq"("a" "jsonb", "b" "jsonb") RETURNS boolean
    LANGUAGE "plpgsql" IMMUTABLE
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
begin
  if (a is null or pg_catalog.jsonb_typeof(a) = 'null') and (b is null or pg_catalog.jsonb_typeof(b) = 'null') then
    return true;
  end if;
  if a is null or b is null or pg_catalog.jsonb_typeof(a) <> 'number' or pg_catalog.jsonb_typeof(b) <> 'number' then
    return false;
  end if;
  return (a #>> '{}')::numeric = (b #>> '{}')::numeric;
end;
$$;


ALTER FUNCTION "public"."lab_analysis_num_eq"("a" "jsonb", "b" "jsonb") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."lab_analysis_recovery_payload_hash"("p_payload" "jsonb") RETURNS "text"
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$ select pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(p_payload::text, 'UTF8')), 'hex') $$;


ALTER FUNCTION "public"."lab_analysis_recovery_payload_hash"("p_payload" "jsonb") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."lab_analysis_validate_projection"("p_rows" "jsonb") RETURNS "void"
    LANGUAGE "plpgsql" IMMUTABLE
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare
  el jsonb;
  f text;
begin
  if p_rows is null or pg_catalog.jsonb_typeof(p_rows) <> 'array' then
    raise exception 'projection_not_array' using errcode = 'VL422';
  end if;
  for el in select e from pg_catalog.jsonb_array_elements(p_rows) e loop
    if pg_catalog.jsonb_typeof(el) <> 'object'
       or (select pg_catalog.count(*) from pg_catalog.jsonb_object_keys(el)) <> 10
       or not (el ?& array['name','value','unit','ref_low','ref_high','status','category',
                           'canonical_name','reference_source','unevaluated_reason']) then
      raise exception 'projection_fields' using errcode = 'VL422';
    end if;
    foreach f in array array['name','unit','status'] loop
      if pg_catalog.jsonb_typeof(el -> f) <> 'string' or pg_catalog.char_length(el ->> f) = 0 then
        raise exception 'projection_field_type' using errcode = 'VL422';
      end if;
    end loop;
    foreach f in array array['category','canonical_name','reference_source','unevaluated_reason'] loop
      if pg_catalog.jsonb_typeof(el -> f) not in ('string', 'null') then
        raise exception 'projection_field_type' using errcode = 'VL422';
      end if;
    end loop;
    if pg_catalog.jsonb_typeof(el -> 'value') <> 'number'
       or pg_catalog.jsonb_typeof(el -> 'ref_low') not in ('number', 'null')
       or pg_catalog.jsonb_typeof(el -> 'ref_high') not in ('number', 'null') then
      raise exception 'projection_field_type' using errcode = 'VL422';
    end if;
  end loop;

  if (select pg_catalog.count(distinct pg_catalog.lower(e ->> 'name')) from pg_catalog.jsonb_array_elements(p_rows) e)
     <> pg_catalog.jsonb_array_length(p_rows) then
    raise exception 'projection_duplicate_name' using errcode = 'VL422';
  end if;
end;
$$;


ALTER FUNCTION "public"."lab_analysis_validate_projection"("p_rows" "jsonb") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."lab_analysis_validate_report"("p_report" "jsonb", "p_report_version_id" "uuid", "p_locale" "text", "p_rows" "jsonb") RETURNS "void"
    LANGUAGE "plpgsql" IMMUTABLE
    SET "search_path" TO 'pg_catalog', 'public'
    AS $_$
declare
  fe jsonb;
  snap jsonb;
  el jsonb;
  matches int;
begin
  if p_report is null or pg_catalog.jsonb_typeof(p_report) <> 'object'
     or (select pg_catalog.count(*) from pg_catalog.jsonb_object_keys(p_report)) <> 8
     or not (p_report ?& array['version','locale','status','input_snapshot','knowledge_report',
                               'protocol','safety_result','explainability']) then
    raise exception 'report_fields' using errcode = 'VL422';
  end if;
  if pg_catalog.jsonb_typeof(p_report -> 'version') <> 'string' or p_report ->> 'version' = ''
     or p_report ->> 'locale' is distinct from p_locale
     or p_report ->> 'status' not in ('completed', 'blocked')
     or pg_catalog.jsonb_typeof(p_report -> 'input_snapshot') <> 'object'
     or pg_catalog.jsonb_typeof(p_report -> 'knowledge_report') <> 'object'
     or pg_catalog.jsonb_typeof(p_report -> 'protocol') not in ('object', 'array')
     or pg_catalog.jsonb_typeof(p_report -> 'safety_result') <> 'object'
     or pg_catalog.jsonb_typeof(p_report -> 'explainability') <> 'object' then
    raise exception 'report_field_type' using errcode = 'VL422';
  end if;

  -- Projection <-> full snapshot: every projected row matches exactly one snapshot row.
  if pg_catalog.jsonb_typeof(p_report -> 'input_snapshot' -> 'biomarkers') <> 'array' then
    raise exception 'report_snapshot_biomarkers' using errcode = 'VL422';
  end if;
  for el in select e from pg_catalog.jsonb_array_elements(p_rows) e loop
    select pg_catalog.count(*) into matches
    from pg_catalog.jsonb_array_elements(p_report -> 'input_snapshot' -> 'biomarkers') s
    where pg_catalog.jsonb_typeof(s) = 'object'
      and s ->> 'name' = el ->> 'name'
      and public.lab_analysis_num_eq(s -> 'value', el -> 'value')
      and s ->> 'unit' = el ->> 'unit'
      and public.lab_analysis_num_eq(s -> 'ref_low', el -> 'ref_low')
      and public.lab_analysis_num_eq(s -> 'ref_high', el -> 'ref_high')
      and s ->> 'status' = el ->> 'status'
      and (s ->> 'category') is not distinct from (el ->> 'category')
      and (s ->> 'canonical_name') is not distinct from (el ->> 'canonical_name')
      and (s ->> 'reference_source') is not distinct from (el ->> 'reference_source')
      and (s ->> 'unevaluated_reason') is not distinct from (el ->> 'unevaluated_reason');
    if matches <> 1 then
      raise exception 'report_snapshot_mismatch' using errcode = 'VL422';
    end if;
  end loop;

  -- The upload-scoped protocols projection is frozen beside the historical
  -- sectioned protocol. It is never rebuilt from a later KB/AI run.
  if pg_catalog.jsonb_typeof(p_report -> 'input_snapshot' -> 'protocol_projection') <> 'array' then
    raise exception 'report_protocol_projection_missing' using errcode = 'VL422';
  end if;

  fe := p_report -> 'explainability' -> 'frozen_protocol_evidence';
  if fe is null or pg_catalog.jsonb_typeof(fe) <> 'object' then
    raise exception 'frozen_evidence_missing' using errcode = 'VL422';
  end if;
  -- Explicit non-authorizing state (valid report, no recommendation-bearing rules):
  -- input binding only, no entries/evidence; it can never ground an action.
  if fe ->> 'schema' = 'protocol_frozen_evidence_nonauthorizing_v1' then
    if (select pg_catalog.count(*) from pg_catalog.jsonb_object_keys(fe)) <> 4
       or not (fe ?& array['schema','report_version_id','reason','input_context_hash'])
       or fe ->> 'report_version_id' is distinct from p_report_version_id::text
       or fe ->> 'reason' is distinct from 'no_action_authorizing_rules'
       or pg_catalog.jsonb_typeof(fe -> 'input_context_hash') <> 'string'
       or fe ->> 'input_context_hash' !~ '^[0-9a-f]{64}$' then
      raise exception 'frozen_evidence_malformed' using errcode = 'VL422';
    end if;
    return;
  end if;
  if (select pg_catalog.count(*) from pg_catalog.jsonb_object_keys(fe)) <> 3
     or not (fe ?& array['schema','report_version_id','snapshot'])
     or fe ->> 'schema' is distinct from 'protocol_frozen_evidence_v1'
     or fe ->> 'report_version_id' is distinct from p_report_version_id::text then
    raise exception 'frozen_evidence_malformed' using errcode = 'VL422';
  end if;
  snap := fe -> 'snapshot';
  if pg_catalog.jsonb_typeof(snap) <> 'object'
     or (select pg_catalog.count(*) from pg_catalog.jsonb_object_keys(snap)) <> 5
     or not (snap ?& array['schema','report_version_id','input_context_hash','entries','integrity_hash'])
     or snap ->> 'schema' is distinct from 'protocol_action_evidence_snapshot_v1'
     or snap ->> 'report_version_id' is distinct from p_report_version_id::text
     or pg_catalog.jsonb_typeof(snap -> 'input_context_hash') <> 'string'
     or snap ->> 'input_context_hash' !~ '^[0-9a-f]{64}$'
     or pg_catalog.jsonb_typeof(snap -> 'integrity_hash') <> 'string'
     or snap ->> 'integrity_hash' !~ '^[0-9a-f]{64}$'
     or pg_catalog.jsonb_typeof(snap -> 'entries') <> 'array'
     or pg_catalog.jsonb_array_length(snap -> 'entries') = 0 then
    raise exception 'frozen_evidence_malformed' using errcode = 'VL422';
  end if;
end;
$_$;


ALTER FUNCTION "public"."lab_analysis_validate_report"("p_report" "jsonb", "p_report_version_id" "uuid", "p_locale" "text", "p_rows" "jsonb") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."load_analysis_followup_work_payload"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare work public.analysis_followup_work%rowtype;
declare operation_input_hash text;
begin
  if p_user_id is null or p_report_version_id is null
     or p_effect_type not in ('retest_obligations', 'retest_fulfillment', 'lab_plan_fulfillment',
                              'safety_events', 'intelligence_artifacts', 'protocol', 'timeline', 'audit') then
    raise exception 'invalid_followup_payload_request' using errcode = 'VL422';
  end if;
  select * into work from public.analysis_followup_work
  where user_id = p_user_id and report_version_id = p_report_version_id and effect_type = p_effect_type;
  if not found then
    raise exception 'followup_work_not_found' using errcode = 'VL404';
  end if;
  select o.input_hash into operation_input_hash
  from public.analysis_operations o
  where o.user_id = work.user_id
    and o.upload_id = work.upload_id
    and o.report_version_id = work.report_version_id;
  if not found then
    raise exception 'followup_payload_operation_missing' using errcode = 'VL422';
  end if;
  if pg_catalog.jsonb_typeof(work.work_payload) <> 'object'
     or (select pg_catalog.count(*) from pg_catalog.jsonb_object_keys(work.work_payload)) <> 7
     or not (work.work_payload ?& array['schema','report_version_id','user_id','upload_id','effect_type','input_hash','data'])
     or work.work_payload ->> 'schema' is distinct from 'analysis_recovery_work_payload_v1'
     or work.work_payload ->> 'report_version_id' is distinct from work.report_version_id::text
     or work.work_payload ->> 'user_id' is distinct from work.user_id::text
     or work.work_payload ->> 'upload_id' is distinct from work.upload_id::text
     or work.work_payload ->> 'effect_type' is distinct from work.effect_type
     or work.work_payload ->> 'input_hash' is distinct from operation_input_hash
     or pg_catalog.jsonb_typeof(work.work_payload -> 'data') <> 'object'
     or work.work_payload_hash is distinct from public.lab_analysis_recovery_payload_hash(work.work_payload) then
    raise exception 'followup_payload_inconsistent' using errcode = 'VL422';
  end if;
  return work.work_payload;
end;
$$;


ALTER FUNCTION "public"."load_analysis_followup_work_payload"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."prevent_fulfilled_retest_reassignment"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
                        BEGIN
                          IF OLD.fulfillment_status = 'fulfilled'
                              AND (
                                    NEW.fulfillment_status IS DISTINCT FROM OLD.fulfillment_status
                                          OR NEW.fulfilled_by_upload_id IS DISTINCT FROM OLD.fulfilled_by_upload_id
                                                OR NEW.fulfilled_by_report_version_id IS DISTINCT FROM OLD.fulfilled_by_report_version_id
                                                      OR NEW.fulfilled_at IS DISTINCT FROM OLD.fulfilled_at
                                                          ) THEN
                                                              RAISE EXCEPTION 'Fulfilled retest obligations are immutable';
                                                                END IF;
                                                                  RETURN NEW;
                                                                  END;
                                                                  $$;


ALTER FUNCTION "public"."prevent_fulfilled_retest_reassignment"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."project_report_protocol"("p_user_id" "uuid", "p_upload_id" "uuid", "p_report_version_id" "uuid") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO 'pg_catalog', 'public'
    AS $$
declare
  work_payload jsonb;
  source_generation bigint;
  historical_protocol jsonb;
  projection jsonb;
  current public.protocols%rowtype;
  effect_key text;
begin
  if p_user_id is null or p_upload_id is null or p_report_version_id is null then
    raise exception 'invalid_protocol_projection_request' using errcode = 'VL422';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('vl:protocol:' || p_user_id::text || ':' || p_upload_id::text, 0));

  work_payload := public.load_analysis_followup_work_payload(
    p_user_id, p_report_version_id, 'protocol');
  select o.generation_after, r.protocol into source_generation, historical_protocol
  from public.analysis_operations o
  join public.report_versions r
    on r.id = o.report_version_id and r.user_id = o.user_id and r.upload_id = o.upload_id
  where o.user_id = p_user_id and o.upload_id = p_upload_id and o.report_version_id = p_report_version_id;
  if not found or source_generation is null
     or work_payload -> 'data' -> 'historical_protocol' is distinct from historical_protocol
     or pg_catalog.jsonb_typeof(work_payload -> 'data' -> 'projection') <> 'array' then
    raise exception 'protocol_projection_inconsistent' using errcode = 'VL422';
  end if;
  projection := work_payload -> 'data' -> 'projection';
  effect_key := pg_catalog.encode(pg_catalog.sha256(pg_catalog.convert_to(
    'vitaloop-downstream-effect-v1:' || p_report_version_id::text || ':protocol:', 'UTF8')), 'hex');

  select * into current from public.protocols
  where user_id = p_user_id and upload_id = p_upload_id for update;
  if found then
    if current.source_report_version_id is null or current.source_analysis_generation is null then
      raise exception 'protocol_projection_legacy_unknown' using errcode = 'VL409';
    end if;
    if current.source_analysis_generation > source_generation then
      return pg_catalog.jsonb_build_object('status', 'newer_projection', 'applied', false,
        'id', current.id, 'source_report_version_id', current.source_report_version_id,
        'recommendations', current.recommendations);
    end if;
    if current.source_analysis_generation = source_generation then
      if current.source_report_version_id is distinct from p_report_version_id then
        raise exception 'protocol_projection_generation_conflict' using errcode = 'VL409';
      end if;
      return pg_catalog.jsonb_build_object('status', 'already_projected', 'applied', false,
        'id', current.id, 'source_report_version_id', current.source_report_version_id,
        'recommendations', current.recommendations);
    end if;
    update public.protocols set recommendations = projection,
      prompt_version = 'frozen_report_v1', source_report_version_id = p_report_version_id,
      source_analysis_generation = source_generation, analysis_effect_key = effect_key
    where id = current.id;
  else
    insert into public.protocols
      (user_id, upload_id, recommendations, prompt_version, source_report_version_id,
       source_analysis_generation, analysis_effect_key)
    values (p_user_id, p_upload_id, projection, 'frozen_report_v1', p_report_version_id,
            source_generation, effect_key);
  end if;
  select * into current from public.protocols where user_id = p_user_id and upload_id = p_upload_id;
  return pg_catalog.jsonb_build_object('status', 'applied', 'applied', true,
    'id', current.id, 'source_report_version_id', current.source_report_version_id,
    'recommendations', current.recommendations);
end;
$$;


ALTER FUNCTION "public"."project_report_protocol"("p_user_id" "uuid", "p_upload_id" "uuid", "p_report_version_id" "uuid") OWNER TO "vitaloop_finalizer";


CREATE OR REPLACE FUNCTION "public"."provision_public_user_from_auth"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
BEGIN
  INSERT INTO public.users (id, email, full_name, global_role)
  VALUES (
    NEW.id,
    NEW.email,
    NULLIF(
      btrim(COALESCE(NEW.raw_user_meta_data ->> 'full_name', NEW.raw_user_meta_data ->> 'name', '')),
      ''
    ),
    'end_user'
  )
  ON CONFLICT (id) DO UPDATE
  SET
    email = EXCLUDED.email,
    full_name = COALESCE(public.users.full_name, EXCLUDED.full_name),
    updated_at = now();

  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."provision_public_user_from_auth"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."release_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid" DEFAULT NULL::"uuid") RETURNS boolean
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  delete from public.analysis_upload_idempotency
  where user_id = p_user_id
    and idempotency_key_hash = p_idempotency_key_hash
    and request_hash = p_request_hash
    and state = 'processing'
    and (p_upload_id is null or upload_id = p_upload_id);
  return found;
end;
$$;


ALTER FUNCTION "public"."release_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."reserve_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text") RETURNS TABLE("reservation_state" "text", "stored_request_hash" "text", "stored_upload_id" "uuid")
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_inserted_id uuid;
  v_existing public.analysis_upload_idempotency%rowtype;
begin
  delete from public.analysis_upload_idempotency
  where user_id = p_user_id
    and idempotency_key_hash = p_idempotency_key_hash
    and expires_at <= now();

  insert into public.analysis_upload_idempotency (
    user_id,
    idempotency_key_hash,
    request_hash,
    state
  ) values (
    p_user_id,
    p_idempotency_key_hash,
    p_request_hash,
    'processing'
  )
  on conflict (user_id, idempotency_key_hash) do nothing
  returning id into v_inserted_id;

  if v_inserted_id is not null then
    return query select 'reserved'::text, p_request_hash, null::uuid;
    return;
  end if;

  select * into v_existing
  from public.analysis_upload_idempotency
  where user_id = p_user_id
    and idempotency_key_hash = p_idempotency_key_hash;

  if v_existing.request_hash <> p_request_hash then
    return query select 'conflict'::text, v_existing.request_hash, v_existing.upload_id;
    return;
  end if;

  if v_existing.state = 'completed' and v_existing.upload_id is not null then
    return query select 'completed'::text, v_existing.request_hash, v_existing.upload_id;
    return;
  end if;

  -- A crash before a canonical upload is bound is safe to retry. Once an
  -- upload ID exists, do not rerun a stale request and risk a second report.
  if v_existing.updated_at < now() - interval '5 minutes' and v_existing.upload_id is null then
    update public.analysis_upload_idempotency
    set updated_at = now()
    where id = v_existing.id
      and state = 'processing'
      and upload_id is null
      and updated_at = v_existing.updated_at;
    if found then
      return query select 'reserved'::text, p_request_hash, null::uuid;
      return;
    end if;
  end if;

  return query select
    case when v_existing.updated_at < now() - interval '5 minutes'
      then 'recovery_required' else 'in_progress' end,
    v_existing.request_hash,
    v_existing.upload_id;
end;
$$;


ALTER FUNCTION "public"."reserve_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."set_knowledge_domain_registry_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
    new.updated_at = now();
    return new;
end;
$$;


ALTER FUNCTION "public"."set_knowledge_domain_registry_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."sync_knowledge_rule_active_flag"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
begin
  if new.governance_status = 'active' then
    new.active := true;
  else
    new.active := false;
  end if;
  return new;
end;
$$;


ALTER FUNCTION "public"."sync_knowledge_rule_active_flag"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."sync_practitioner_capacity_from_assignments"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
DECLARE
  updated_count INT;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.status = 'active' THEN
      UPDATE public.practitioners
      SET current_clients = current_clients + 1,
          updated_at = NOW()
      WHERE id = NEW.practitioner_id
        AND current_clients < max_clients;

      GET DIAGNOSTICS updated_count = ROW_COUNT;
      IF updated_count = 0 THEN
        RAISE EXCEPTION 'Practitioner % is at capacity', NEW.practitioner_id;
      END IF;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    IF OLD.status <> 'active' AND NEW.status = 'active' THEN
      UPDATE public.practitioners
      SET current_clients = current_clients + 1,
          updated_at = NOW()
      WHERE id = NEW.practitioner_id
        AND current_clients < max_clients;

      GET DIAGNOSTICS updated_count = ROW_COUNT;
      IF updated_count = 0 THEN
        RAISE EXCEPTION 'Practitioner % is at capacity', NEW.practitioner_id;
      END IF;
    END IF;

    IF OLD.status = 'active' AND NEW.status IN ('completed', 'cancelled') THEN
      UPDATE public.practitioners
      SET current_clients = current_clients - 1,
          updated_at = NOW()
      WHERE id = NEW.practitioner_id
        AND current_clients > 0;
    END IF;

    RETURN NEW;
  END IF;

  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."sync_practitioner_capacity_from_assignments"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."touch_intervention_events_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
                                                    BEGIN
                                                      NEW.updated_at = NOW();
                                                        RETURN NEW;
                                                        END;
                                                        $$;


ALTER FUNCTION "public"."touch_intervention_events_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."touch_organization_memberships_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."touch_organization_memberships_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."touch_organization_rule_packs_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."touch_organization_rule_packs_updated_at"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."touch_practitioner_assignments_updated_at"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$;


ALTER FUNCTION "public"."touch_practitioner_assignments_updated_at"() OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."analysis_followup_work" (
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "report_version_id" "uuid" NOT NULL,
    "effect_type" "text" NOT NULL,
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "attempt_count" integer DEFAULT 0 NOT NULL,
    "lease_token" "uuid",
    "lease_expires_at" timestamp with time zone,
    "last_error_code" "text",
    "work_payload" "jsonb" NOT NULL,
    "work_payload_hash" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "completed_at" timestamp with time zone,
    CONSTRAINT "analysis_followup_work_attempt_count_check" CHECK (("attempt_count" >= 0)),
    CONSTRAINT "analysis_followup_work_effect_type_check" CHECK (("effect_type" = ANY (ARRAY['retest_obligations'::"text", 'retest_fulfillment'::"text", 'lab_plan_fulfillment'::"text", 'safety_events'::"text", 'intelligence_artifacts'::"text", 'protocol'::"text", 'timeline'::"text", 'audit'::"text"]))),
    CONSTRAINT "analysis_followup_work_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'processing'::"text", 'completed'::"text", 'failed'::"text", 'retryable'::"text"]))),
    CONSTRAINT "analysis_followup_work_work_payload_hash_check" CHECK (("work_payload_hash" ~ '^[0-9a-f]{64}$'::"text"))
);


ALTER TABLE "public"."analysis_followup_work" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."analysis_operations" (
    "user_id" "uuid" NOT NULL,
    "operation_key" "uuid" NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "input_hash" "text" NOT NULL,
    "report_version_id" "uuid" NOT NULL,
    "generation_before" bigint NOT NULL,
    "generation_after" bigint NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "analysis_operations_check" CHECK (("generation_after" = ("generation_before" + 1))),
    CONSTRAINT "analysis_operations_input_hash_check" CHECK (("input_hash" ~ '^[0-9a-f]{64}$'::"text"))
);


ALTER TABLE "public"."analysis_operations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."analysis_quality_gates" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "decision" "text" NOT NULL,
    "label" "text",
    "score" double precision,
    "requires_confirmation" boolean DEFAULT false NOT NULL,
    "components" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "candidate_summary" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "warnings" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "blockers" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "reasons" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "source" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "gate_version" "text",
    "status" "text" DEFAULT 'recorded'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "analysis_effect_key" "text"
);


ALTER TABLE "public"."analysis_quality_gates" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."analysis_upload_idempotency" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "idempotency_key_hash" "text" NOT NULL,
    "request_hash" "text" NOT NULL,
    "upload_id" "uuid",
    "state" "text" DEFAULT 'processing'::"text" NOT NULL,
    "expires_at" timestamp with time zone DEFAULT ("now"() + '24:00:00'::interval) NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "analysis_upload_idempotency_state_check" CHECK (("state" = ANY (ARRAY['processing'::"text", 'completed'::"text"])))
);


ALTER TABLE "public"."analysis_upload_idempotency" OWNER TO "postgres";


COMMENT ON TABLE "public"."analysis_upload_idempotency" IS 'Backend-only idempotency ledger for file uploads. Stores only request/key hashes, state and canonical upload ID.';



CREATE TABLE IF NOT EXISTS "public"."audit_logs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "action" "text" DEFAULT 'create'::"text" NOT NULL,
    "entity_type" "text" NOT NULL,
    "entity_id" "text" NOT NULL,
    "changes" "jsonb",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "new_value" "jsonb",
    "old_value" "jsonb",
    "organization_id" "uuid",
    "timestamp" timestamp with time zone DEFAULT "now"(),
    "analysis_effect_key" "text",
    CONSTRAINT "audit_logs_action_check" CHECK (("action" = ANY (ARRAY['create'::"text", 'read'::"text", 'update'::"text", 'delete'::"text", 'assign'::"text", 'reassign'::"text"])))
);


ALTER TABLE "public"."audit_logs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."biomarker_extraction_candidates" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "source" "text" DEFAULT 'ai'::"text" NOT NULL,
    "raw_name" "text",
    "raw_value" "text",
    "raw_unit" "text",
    "raw_reference_range" "text",
    "parsed_value" double precision,
    "confidence_score" double precision DEFAULT 0,
    "confidence_reasons" "jsonb" DEFAULT '[]'::"jsonb",
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "source_page" integer,
    "source_row" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "confidence_label" "text",
    "corrections" "jsonb" DEFAULT '{}'::"jsonb",
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "biomarker_extraction_candidates_confidence_score_check" CHECK ((("confidence_score" >= (0)::double precision) AND ("confidence_score" <= (1)::double precision))),
    CONSTRAINT "biomarker_extraction_candidates_source_check" CHECK (("source" = ANY (ARRAY['regex'::"text", 'table'::"text", 'ai'::"text", 'manual'::"text"]))),
    CONSTRAINT "biomarker_extraction_candidates_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'confirmed'::"text", 'rejected'::"text", 'corrected'::"text"])))
);


ALTER TABLE "public"."biomarker_extraction_candidates" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."biomarkers" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "name" "text" NOT NULL,
    "value" numeric(18,6) NOT NULL,
    "unit" "text" NOT NULL,
    "ref_low" numeric(18,6),
    "ref_high" numeric(18,6),
    "status" "text" NOT NULL,
    "category" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "canonical_name" "text",
    "reference_source" "text",
    "unevaluated_reason" "text",
    CONSTRAINT "biomarkers_status_check" CHECK (("status" = ANY (ARRAY['OPTIMAL'::"text", 'BORDERLINE'::"text", 'DEFICIENT'::"text", 'ELEVATED'::"text", 'UNKNOWN'::"text", 'UNEVALUATED'::"text"])))
);


ALTER TABLE "public"."biomarkers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."checkins_weekly" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "week_start" "date" NOT NULL,
    "energy_score" smallint,
    "sleep_quality" smallint,
    "mood_score" smallint,
    "symptom_changes" "text",
    "protocol_adherence" smallint,
    "new_complaints" "text",
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "checkins_weekly_energy_score_check" CHECK ((("energy_score" >= 1) AND ("energy_score" <= 10))),
    CONSTRAINT "checkins_weekly_mood_score_check" CHECK ((("mood_score" >= 1) AND ("mood_score" <= 10))),
    CONSTRAINT "checkins_weekly_protocol_adherence_check" CHECK ((("protocol_adherence" >= 1) AND ("protocol_adherence" <= 10))),
    CONSTRAINT "checkins_weekly_sleep_quality_check" CHECK ((("sleep_quality" >= 1) AND ("sleep_quality" <= 10)))
);


ALTER TABLE "public"."checkins_weekly" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."client_programs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "client_id" "uuid" NOT NULL,
    "program_id" "uuid" NOT NULL,
    "status" "text" DEFAULT 'active'::"text",
    "assigned_date" timestamp with time zone DEFAULT "now"(),
    "started_date" timestamp with time zone,
    "projected_end_date" timestamp with time zone,
    "completed_date" timestamp with time zone,
    "checkpoint_progress" "jsonb",
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "client_programs_status_check" CHECK (("status" = ANY (ARRAY['onboarding'::"text", 'active'::"text", 'paused'::"text", 'completed'::"text", 'dropped'::"text"])))
);


ALTER TABLE "public"."client_programs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."client_questionnaires" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "client_id" "uuid" NOT NULL,
    "questionnaire_id" "uuid" NOT NULL,
    "responses" "jsonb" NOT NULL,
    "score" numeric(5,2),
    "result_notes" "text",
    "completed_at" timestamp with time zone DEFAULT "now"(),
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."client_questionnaires" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."clients" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "assigned_practitioner_id" "uuid",
    "onboarding_status" "text" DEFAULT 'started'::"text",
    "active_program_id" "uuid",
    "subscription_id" "uuid",
    "last_upload_at" timestamp with time zone,
    "last_check_in_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "clients_onboarding_status_check" CHECK (("onboarding_status" = ANY (ARRAY['started'::"text", 'questionnaire_pending'::"text", 'program_assigned'::"text", 'active'::"text", 'paused'::"text", 'completed'::"text"])))
);


ALTER TABLE "public"."clients" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."clinical_data_integrity_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "status" "text" NOT NULL,
    "integrity_version" "text",
    "summary" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "issues" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "profile" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "markers" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "analysis_effect_key" "text"
);


ALTER TABLE "public"."clinical_data_integrity_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."conditions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "key" "text" NOT NULL,
    "name" "text" NOT NULL,
    "description" "text",
    "category" "text",
    "medical_disclaimer" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL
);


ALTER TABLE "public"."conditions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."creem_webhook_events" (
    "event_id" "text" NOT NULL,
    "event_type" "text" NOT NULL,
    "processed_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."creem_webhook_events" OWNER TO "postgres";


COMMENT ON TABLE "public"."creem_webhook_events" IS 'Processed Creem webhook IDs used for audit and idempotent delivery handling.';



CREATE TABLE IF NOT EXISTS "public"."evidence_gaps" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "evidence_gaps_version" "text",
    "gaps" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "summary" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "status" "text" DEFAULT 'recorded'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "analysis_effect_key" "text"
);


ALTER TABLE "public"."evidence_gaps" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."health_failures" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "service_name" "text" NOT NULL,
    "error_type" "text" NOT NULL,
    "error_message" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."health_failures" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."health_scores" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "score" numeric(5,2) NOT NULL,
    "symptom_component" numeric(5,2),
    "biomarker_component" numeric(5,2),
    "adherence_component" numeric(5,2),
    "calculated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "health_scores_score_check" CHECK ((("score" >= (0)::numeric) AND ("score" <= (100)::numeric)))
);


ALTER TABLE "public"."health_scores" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."health_state_versions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "health_state_version" "text",
    "domain_registry_version" "text",
    "states" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "top_priorities" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "summary" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "status" "text" DEFAULT 'recorded'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "analysis_effect_key" "text"
);


ALTER TABLE "public"."health_state_versions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."insights" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "insight_type" "text" NOT NULL,
    "title" "text" NOT NULL,
    "body" "text" NOT NULL,
    "priority" smallint DEFAULT 2,
    "dismissed" boolean DEFAULT false,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "provenance" "jsonb",
    "next_action" "jsonb",
    CONSTRAINT "insights_insight_type_check" CHECK (("insight_type" = ANY (ARRAY['symptom_trend'::"text", 'biomarker_trend'::"text", 'adherence'::"text", 'retest_suggestion'::"text", 'general'::"text"]))),
    CONSTRAINT "insights_priority_check" CHECK ((("priority" >= 1) AND ("priority" <= 5)))
);


ALTER TABLE "public"."insights" OWNER TO "postgres";


COMMENT ON COLUMN "public"."insights"."provenance" IS 'Structured source context for why the insight exists; unknown is allowed when no source row is identifiable.';



COMMENT ON COLUMN "public"."insights"."next_action" IS 'One safe, concrete in-product action with a route and safety level.';



CREATE TABLE IF NOT EXISTS "public"."intervention_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "source" "text" DEFAULT 'user'::"text" NOT NULL,
    "event_type" "text" NOT NULL,
    "label" "text" NOT NULL,
    "description" "text",
    "started_at" timestamp with time zone,
    "ended_at" timestamp with time zone,
    "ongoing" boolean DEFAULT false NOT NULL,
    "adherence" "text",
    "intensity" "text",
    "dose" "text",
    "frequency" "text",
    "related_protocol_id" "uuid",
    "related_recommendation_id" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "action_type" "text",
    "source_report_version_id" "uuid",
    "retest_window_start" "date",
    "retest_window_end" "date",
    "fulfillment_status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "fulfilled_by_upload_id" "uuid",
    "fulfilled_by_report_version_id" "uuid",
    "fulfilled_at" timestamp with time zone,
    "analysis_effect_key" "text",
    CONSTRAINT "intervention_events_action_type_check" CHECK ((("action_type" IS NULL) OR ("action_type" = ANY (ARRAY['retest'::"text", 'protocol_action'::"text"])))),
    CONSTRAINT "intervention_events_adherence_check" CHECK ((("adherence" IS NULL) OR ("adherence" = ANY (ARRAY['unknown'::"text", 'low'::"text", 'partial'::"text", 'high'::"text"])))),
    CONSTRAINT "intervention_events_event_type_check" CHECK (("event_type" = ANY (ARRAY['supplement'::"text", 'nutrition'::"text", 'training'::"text", 'sleep'::"text", 'stress'::"text", 'illness'::"text", 'medication'::"text", 'alcohol'::"text", 'weight_change'::"text", 'protocol_action'::"text", 'other'::"text"]))),
    CONSTRAINT "intervention_events_fulfillment_status_check" CHECK (("fulfillment_status" = ANY (ARRAY['pending'::"text", 'fulfilled'::"text"]))),
    CONSTRAINT "intervention_events_intensity_check" CHECK ((("intensity" IS NULL) OR ("intensity" = ANY (ARRAY['low'::"text", 'moderate'::"text", 'high'::"text"])))),
    CONSTRAINT "intervention_events_source_check" CHECK (("source" = ANY (ARRAY['user'::"text", 'practitioner'::"text", 'protocol'::"text", 'import'::"text", 'system'::"text"])))
);


ALTER TABLE "public"."intervention_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."interventions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "client_program_id" "uuid" NOT NULL,
    "practitioner_id" "uuid",
    "change_type" "text" NOT NULL,
    "description" "text",
    "changes" "jsonb",
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."interventions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."invitations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "organization_id" "uuid" NOT NULL,
    "email" "text" NOT NULL,
    "role" "text" DEFAULT 'member'::"text" NOT NULL,
    "status" "text" DEFAULT 'sent'::"text",
    "invited_by" "uuid",
    "invited_at" timestamp with time zone DEFAULT "now"(),
    "accepted_by_user_id" "uuid",
    "accepted_at" timestamp with time zone,
    "expires_at" timestamp with time zone DEFAULT ("now"() + '7 days'::interval),
    "token" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb",
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "invitations_role_check" CHECK (("role" = ANY (ARRAY['org_owner'::"text", 'client_admin'::"text", 'manager'::"text", 'practitioner'::"text", 'support'::"text", 'member'::"text"]))),
    CONSTRAINT "invitations_status_check" CHECK (("status" = ANY (ARRAY['sent'::"text", 'accepted'::"text", 'expired'::"text", 'revoked'::"text"])))
);


ALTER TABLE "public"."invitations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."knowledge_chunks" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "document_id" "uuid" NOT NULL,
    "chunk_index" integer NOT NULL,
    "content" "text" NOT NULL,
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "embedding" "jsonb",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."knowledge_chunks" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."rule_evaluations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "rule_id" "uuid" NOT NULL,
    "input_snapshot" "jsonb" NOT NULL,
    "result" "jsonb" NOT NULL,
    "explanation" "text",
    "confidence" numeric,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."rule_evaluations" OWNER TO "postgres";


CREATE OR REPLACE VIEW "public"."knowledge_cohort_observations" WITH ("security_invoker"='true') AS
 SELECT "created_at",
    ("input_snapshot" #>> '{context,person_avatar,age_band}'::"text"[]) AS "age_band",
    ("input_snapshot" #>> '{context,person_avatar,sex}'::"text"[]) AS "sex",
    ("input_snapshot" #>> '{context,person_avatar,bmi_band}'::"text"[]) AS "bmi_band",
    COALESCE(("input_snapshot" #> '{context,person_avatar,goals}'::"text"[]), '[]'::"jsonb") AS "goals",
    COALESCE(("input_snapshot" -> 'symptoms'::"text"), '[]'::"jsonb") AS "symptoms",
    COALESCE(("input_snapshot" -> 'lab_results'::"text"), '{}'::"jsonb") AS "lab_results",
    "result"
   FROM "public"."rule_evaluations" "re"
  WHERE COALESCE((("input_snapshot" #>> '{context,cohort_learning_allowed}'::"text"[]))::boolean, false);


ALTER VIEW "public"."knowledge_cohort_observations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."knowledge_documents" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "title" "text" NOT NULL,
    "source" "text",
    "source_url" "text",
    "document_type" "text",
    "medical_review_status" "text" DEFAULT 'draft'::"text" NOT NULL,
    "version" "text" DEFAULT 'v1'::"text" NOT NULL,
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "knowledge_documents_medical_review_status_check" CHECK (("medical_review_status" = ANY (ARRAY['draft'::"text", 'reviewed'::"text", 'rejected'::"text"])))
);


ALTER TABLE "public"."knowledge_documents" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."knowledge_domain_registry" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "key" "text" NOT NULL,
    "label" "text" NOT NULL,
    "marker_aliases" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "symptom_aliases" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "required_markers" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "retest_markers" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "protocol_sections" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "expected_timeline" "text" DEFAULT ''::"text" NOT NULL,
    "evidence_level" "text" DEFAULT 'clinical_context'::"text" NOT NULL,
    "requires_doctor_if_flagged" boolean DEFAULT false NOT NULL,
    "sort_order" integer DEFAULT 100 NOT NULL,
    "active" boolean DEFAULT true NOT NULL,
    "governance_status" "text" DEFAULT 'draft'::"text" NOT NULL,
    "version" "text" DEFAULT 'managed_v1'::"text" NOT NULL,
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "knowledge_domain_registry_governance_status_check" CHECK (("governance_status" = ANY (ARRAY['draft'::"text", 'reviewed'::"text", 'active'::"text", 'deprecated'::"text"])))
);


ALTER TABLE "public"."knowledge_domain_registry" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."knowledge_entities" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "type" "text" NOT NULL,
    "key" "text" NOT NULL,
    "name" "text" NOT NULL,
    "description" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "knowledge_entities_type_check" CHECK (("type" = ANY (ARRAY['lab_marker'::"text", 'symptom'::"text", 'condition'::"text", 'recommendation'::"text", 'risk_factor'::"text", 'lifestyle_factor'::"text", 'medication'::"text", 'document_topic'::"text"])))
);


ALTER TABLE "public"."knowledge_entities" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."knowledge_rules" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "key" "text" NOT NULL,
    "name" "text" NOT NULL,
    "description" "text",
    "input_entities" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "conditions" "jsonb" NOT NULL,
    "outputs" "jsonb" NOT NULL,
    "confidence" numeric DEFAULT 0.5 NOT NULL,
    "severity" "text",
    "requires_doctor" boolean DEFAULT false NOT NULL,
    "explanation_template" "text" NOT NULL,
    "source" "text",
    "source_url" "text",
    "governance_status" "text" DEFAULT 'draft'::"text" NOT NULL,
    "last_modified_by" "uuid",
    "medical_reviewed_by" "uuid",
    "medical_reviewed_at" timestamp with time zone,
    "change_note" "text",
    "auto_update_allowed" boolean DEFAULT false NOT NULL,
    "version" "text" DEFAULT 'v1'::"text" NOT NULL,
    "active" boolean DEFAULT true NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "copied_from_rule_id" "uuid",
    "copied_from_version" "text",
    CONSTRAINT "knowledge_rules_governance_status_check" CHECK (("governance_status" = ANY (ARRAY['draft'::"text", 'reviewed'::"text", 'active'::"text", 'deprecated'::"text"])))
);


ALTER TABLE "public"."knowledge_rules" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."lab_markers" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "key" "text" NOT NULL,
    "display_name" "text" NOT NULL,
    "common_units" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "description" "text",
    "category" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL
);


ALTER TABLE "public"."lab_markers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."lab_plan_items" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "source_report_version_id" "uuid" NOT NULL,
    "test_name" "text" NOT NULL,
    "normalized_test_name" "text" NOT NULL,
    "test_type" "text" NOT NULL,
    "reason" "text" NOT NULL,
    "priority" "text" NOT NULL,
    "timing_text" "text",
    "status" "text" DEFAULT 'planned'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "fulfilled_by_upload_id" "uuid",
    "fulfilled_by_report_version_id" "uuid",
    "fulfilled_at" timestamp with time zone,
    "source_recommendation_id" "text",
    CONSTRAINT "lab_plan_items_status_check" CHECK (("status" = ANY (ARRAY['planned'::"text", 'fulfilled'::"text"]))),
    CONSTRAINT "lab_plan_items_test_type_check" CHECK (("test_type" = ANY (ARRAY['retest'::"text", 'new_test'::"text"])))
);


ALTER TABLE "public"."lab_plan_items" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."lab_uploads" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "extracted_text" "text" NOT NULL,
    "lab_name" "text",
    "test_date" "date",
    "ocr_confidence" numeric(5,2),
    "analyze_prompt_version" "text" DEFAULT 'extract_v1'::"text" NOT NULL,
    "status" "text" DEFAULT 'pending'::"text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "collected_at" "date",
    "reported_at" "date",
    "date_source" "text",
    "date_confidence" "text",
    "date_raw_text" "text",
    "data_origin" "text" DEFAULT 'legacy_unclassified'::"text" NOT NULL,
    "analysis_generation" bigint DEFAULT 0 NOT NULL,
    CONSTRAINT "lab_uploads_data_origin_check" CHECK (("data_origin" = ANY (ARRAY['clinical'::"text", 'synthetic'::"text", 'qa'::"text", 'smoke'::"text", 'validation'::"text", 'legacy_unclassified'::"text"]))),
    CONSTRAINT "lab_uploads_date_confidence_check" CHECK ((("date_confidence" IS NULL) OR ("date_confidence" = ANY (ARRAY['high'::"text", 'medium'::"text", 'low'::"text"])))),
    CONSTRAINT "lab_uploads_date_source_check" CHECK ((("date_source" IS NULL) OR ("date_source" = ANY (ARRAY['extracted_test_date'::"text", 'extracted_collected_at'::"text", 'extracted_order_date'::"text", 'extracted_done_date'::"text", 'extracted_reported_at'::"text", 'user_provided'::"text", 'missing'::"text"])))),
    CONSTRAINT "lab_uploads_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'processing'::"text", 'done'::"text", 'failed'::"text"])))
);


ALTER TABLE "public"."lab_uploads" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."llm_usage_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "user_id" "uuid",
    "upload_id" "uuid",
    "provider" "text" DEFAULT 'anthropic'::"text" NOT NULL,
    "model" "text" NOT NULL,
    "task_name" "text" NOT NULL,
    "prompt_tokens" integer DEFAULT 0 NOT NULL,
    "completion_tokens" integer DEFAULT 0 NOT NULL,
    "total_tokens" integer DEFAULT 0 NOT NULL,
    "meta" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    CONSTRAINT "llm_usage_events_completion_tokens_check" CHECK (("completion_tokens" >= 0)),
    CONSTRAINT "llm_usage_events_prompt_tokens_check" CHECK (("prompt_tokens" >= 0)),
    CONSTRAINT "llm_usage_events_total_tokens_check" CHECK (("total_tokens" >= 0))
);


ALTER TABLE "public"."llm_usage_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."notifications" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "trigger_type" "text" NOT NULL,
    "channel" "text" DEFAULT 'email'::"text",
    "subject" "text",
    "body" "text",
    "delivery_status" "text" DEFAULT 'pending'::"text",
    "delivered_at" timestamp with time zone,
    "clicked_at" timestamp with time zone,
    "followup_required" boolean DEFAULT false,
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "notifications_channel_check" CHECK (("channel" = ANY (ARRAY['email'::"text", 'in_app'::"text"]))),
    CONSTRAINT "notifications_delivery_status_check" CHECK (("delivery_status" = ANY (ARRAY['pending'::"text", 'sent'::"text", 'failed'::"text", 'opened'::"text", 'clicked'::"text"]))),
    CONSTRAINT "notifications_trigger_type_check" CHECK (("trigger_type" = ANY (ARRAY['weekly_checkin'::"text", 'retest_reminder'::"text", 'red_flag'::"text", 'insight'::"text", 'general'::"text"])))
);


ALTER TABLE "public"."notifications" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."organization_memberships" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "organization_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "role" "text" DEFAULT 'member'::"text" NOT NULL,
    "status" "text" DEFAULT 'active'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "organization_memberships_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'invited'::"text", 'suspended'::"text", 'removed'::"text"])))
);


ALTER TABLE "public"."organization_memberships" OWNER TO "postgres";


CREATE OR REPLACE VIEW "public"."organization_members" WITH ("security_invoker"='true') AS
 SELECT "id",
    "organization_id",
    "user_id",
    "role" AS "org_role",
    "role",
    "status",
    "created_at",
    "updated_at"
   FROM "public"."organization_memberships";


ALTER VIEW "public"."organization_members" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."organization_rule_packs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "organization_id" "uuid" NOT NULL,
    "pack_id" "text" NOT NULL,
    "enabled" boolean DEFAULT true NOT NULL,
    "enabled_by" "uuid",
    "enabled_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."organization_rule_packs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."organizations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "slug" "text",
    "status" "text" DEFAULT 'active'::"text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "owner_id" "uuid",
    "owner_name" "text"
);


ALTER TABLE "public"."organizations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."partner_api_keys" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "partner_id" "uuid" NOT NULL,
    "key_hash" "text" NOT NULL,
    "key_label" "text",
    "status" "text" DEFAULT 'active'::"text" NOT NULL,
    "scopes" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "expires_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "partner_api_keys_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'revoked'::"text"])))
);


ALTER TABLE "public"."partner_api_keys" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."partner_biomarkers" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "partner_lab_result_id" "uuid" NOT NULL,
    "canonical_name" "text" NOT NULL,
    "display_name" "text" NOT NULL,
    "value" numeric NOT NULL,
    "unit" "text" NOT NULL,
    "ref_low" numeric,
    "ref_high" numeric,
    "status" "text",
    "category" "text",
    "confidence" numeric,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."partner_biomarkers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."partner_embedded_sessions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "partner_id" "uuid" NOT NULL,
    "partner_patient_id" "uuid" NOT NULL,
    "partner_lab_result_id" "uuid" NOT NULL,
    "token_hash" "text" NOT NULL,
    "expires_at" timestamp with time zone NOT NULL,
    "consumed_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."partner_embedded_sessions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."partner_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "partner_id" "uuid" NOT NULL,
    "partner_patient_id" "uuid",
    "partner_lab_result_id" "uuid",
    "event_type" "text" NOT NULL,
    "event_payload" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."partner_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."partner_insights" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "partner_lab_result_id" "uuid" NOT NULL,
    "insight_payload" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."partner_insights" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."partner_lab_results" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "partner_id" "uuid" NOT NULL,
    "partner_patient_id" "uuid" NOT NULL,
    "external_order_id" "text" NOT NULL,
    "external_result_id" "text" NOT NULL,
    "source_lab" "text",
    "result_date" "date",
    "status" "text" DEFAULT 'received'::"text" NOT NULL,
    "raw_payload" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "canonical_payload" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "partner_lab_results_status_check" CHECK (("status" = ANY (ARRAY['received'::"text", 'normalized'::"text", 'processed'::"text", 'failed'::"text", 'duplicate'::"text"])))
);


ALTER TABLE "public"."partner_lab_results" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."partner_patients" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "partner_id" "uuid" NOT NULL,
    "external_patient_id" "text" NOT NULL,
    "local_user_id" "uuid",
    "profile" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."partner_patients" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."partners" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "slug" "text" NOT NULL,
    "display_name" "text" NOT NULL,
    "status" "text" DEFAULT 'active'::"text" NOT NULL,
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "partners_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'disabled'::"text"])))
);


ALTER TABLE "public"."partners" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."practitioner_assignments" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "practitioner_id" "uuid" NOT NULL,
    "client_user_id" "uuid" NOT NULL,
    "organization_id" "uuid" NOT NULL,
    "assigned_by" "uuid" NOT NULL,
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "notes" "text",
    "assigned_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "activated_at" timestamp with time zone,
    "completed_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "practitioner_assignments_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'active'::"text", 'completed'::"text", 'cancelled'::"text"])))
);


ALTER TABLE "public"."practitioner_assignments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."practitioner_audit_log" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "practitioner_id" "uuid" NOT NULL,
    "client_id" "uuid" NOT NULL,
    "action" "text" NOT NULL,
    "upload_id" "uuid",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."practitioner_audit_log" OWNER TO "postgres";


COMMENT ON TABLE "public"."practitioner_audit_log" IS 'Private audit trail for practitioner actions on client clinical data.';



CREATE TABLE IF NOT EXISTS "public"."practitioner_client_consents" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "client_user_id" "uuid" NOT NULL,
    "practitioner_id" "uuid" NOT NULL,
    "organization_id" "uuid" NOT NULL,
    "status" "text" DEFAULT 'pending'::"text" NOT NULL,
    "scope" "text" DEFAULT 'clinical_summary'::"text" NOT NULL,
    "granted_at" timestamp with time zone,
    "revoked_at" timestamp with time zone,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "practitioner_client_consents_granted_timestamp" CHECK ((("status" <> 'granted'::"text") OR ("granted_at" IS NOT NULL))),
    CONSTRAINT "practitioner_client_consents_revoked_timestamp" CHECK ((("status" <> 'revoked'::"text") OR ("revoked_at" IS NOT NULL))),
    CONSTRAINT "practitioner_client_consents_scope_check" CHECK (("scope" = 'clinical_summary'::"text")),
    CONSTRAINT "practitioner_client_consents_status_check" CHECK (("status" = ANY (ARRAY['pending'::"text", 'granted'::"text", 'revoked'::"text"])))
);


ALTER TABLE "public"."practitioner_client_consents" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."practitioners" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "specialization" "text" DEFAULT 'general'::"text" NOT NULL,
    "bio" "text",
    "status" "text" DEFAULT 'active'::"text",
    "availability" "text" DEFAULT 'available'::"text",
    "max_clients" smallint DEFAULT 20,
    "current_clients" smallint DEFAULT 0,
    "hourly_rate_cents" integer,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "practitioners_availability_check" CHECK (("availability" = ANY (ARRAY['available'::"text", 'booked'::"text", 'unavailable'::"text"]))),
    CONSTRAINT "practitioners_specialization_check" CHECK (("specialization" = ANY (ARRAY['nutrition'::"text", 'biohacking'::"text", 'performance'::"text", 'general'::"text"]))),
    CONSTRAINT "practitioners_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'inactive'::"text", 'onboarding'::"text"])))
);


ALTER TABLE "public"."practitioners" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."programs" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "description" "text",
    "category" "text" DEFAULT 'wellness'::"text",
    "duration_days" integer,
    "template_protocol" "jsonb",
    "biomarker_targets" "jsonb",
    "checkpoint_intervals" integer[] DEFAULT '{7,14,30,60,90}'::integer[],
    "status" "text" DEFAULT 'active'::"text",
    "created_by_user_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "programs_category_check" CHECK (("category" = ANY (ARRAY['metabolic-optimization'::"text", 'longevity'::"text", 'athletic-performance'::"text", 'wellness'::"text", 'custom'::"text"]))),
    CONSTRAINT "programs_duration_days_check" CHECK (("duration_days" > 0)),
    CONSTRAINT "programs_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'deprecated'::"text", 'archived'::"text"])))
);


ALTER TABLE "public"."programs" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."protocols" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "recommendations" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "prompt_version" "text" DEFAULT 'protocol_v1'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "analysis_effect_key" "text",
    "source_report_version_id" "uuid",
    "source_analysis_generation" bigint
);


ALTER TABLE "public"."protocols" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."public_funnel_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "session_id" "text" NOT NULL,
    "event_name" "text" NOT NULL,
    "properties" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL
);


ALTER TABLE "public"."public_funnel_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."questionnaire_answers" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "session_id" "uuid" NOT NULL,
    "user_id" "uuid" NOT NULL,
    "question_id" "text" NOT NULL,
    "question_order" integer NOT NULL,
    "answer_value" integer NOT NULL,
    "answer_text" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "answered_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "questionnaire_answers_answer_value_check" CHECK ((("answer_value" >= 1) AND ("answer_value" <= 10)))
);


ALTER TABLE "public"."questionnaire_answers" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."questionnaire_sessions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "status" "text" DEFAULT 'active'::"text" NOT NULL,
    "model_version" "text" DEFAULT 'v1'::"text" NOT NULL,
    "started_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "completed_at" timestamp with time zone,
    "last_question_order" integer DEFAULT 0 NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "pending_followups" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "completion_score" numeric,
    "dimension_scores" "jsonb",
    "llm_summary" "text",
    "session_metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    CONSTRAINT "questionnaire_sessions_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'completed'::"text", 'abandoned'::"text"])))
);


ALTER TABLE "public"."questionnaire_sessions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."questionnaires" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "name" "text" NOT NULL,
    "template_type" "text" DEFAULT 'onboarding'::"text",
    "questions" "jsonb" NOT NULL,
    "scoring_logic" "jsonb",
    "program_id" "uuid",
    "status" "text" DEFAULT 'active'::"text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "questionnaires_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'draft'::"text", 'archived'::"text"]))),
    CONSTRAINT "questionnaires_template_type_check" CHECK (("template_type" = ANY (ARRAY['onboarding'::"text", 'progress-check'::"text", 'program-specific'::"text", 'symptom-tracker'::"text"])))
);


ALTER TABLE "public"."questionnaires" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."recommendation_feedback" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid",
    "recommendation_id" "uuid" NOT NULL,
    "rule_evaluation_id" "uuid",
    "feedback_type" "text" NOT NULL,
    "notes" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "recommendation_feedback_feedback_type_check" CHECK (("feedback_type" = ANY (ARRAY['accepted'::"text", 'rejected'::"text", 'ignored'::"text", 'helpful'::"text", 'not_helpful'::"text"])))
);


ALTER TABLE "public"."recommendation_feedback" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."recommendations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "key" "text" NOT NULL,
    "title" "text" NOT NULL,
    "body" "text" NOT NULL,
    "category" "text",
    "priority" "text",
    "requires_doctor" boolean DEFAULT false NOT NULL,
    "evidence_level" "text",
    "source" "text",
    "source_url" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL
);


ALTER TABLE "public"."recommendations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."recurring_complaints" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "complaint" "text" NOT NULL,
    "duration_description" "text",
    "tried_interventions" "text",
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."recurring_complaints" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."red_flag_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "trigger_type" "text" NOT NULL,
    "severity" "text" DEFAULT 'high'::"text",
    "summary" "text" NOT NULL,
    "metadata" "jsonb" DEFAULT '{}'::"jsonb",
    "acknowledged" boolean DEFAULT false,
    "acknowledged_at" timestamp with time zone,
    "acknowledged_by" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "red_flag_events_severity_check" CHECK (("severity" = ANY (ARRAY['medium'::"text", 'high'::"text", 'critical'::"text"]))),
    CONSTRAINT "red_flag_events_trigger_type_check" CHECK (("trigger_type" = ANY (ARRAY['biomarker'::"text", 'symptom_severity'::"text", 'checkin_response'::"text", 'complaint_escalation'::"text", 'manual'::"text"])))
);


ALTER TABLE "public"."red_flag_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."reference_ranges" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "lab_marker_id" "uuid" NOT NULL,
    "sex" "text",
    "min_age" integer,
    "max_age" integer,
    "unit" "text" NOT NULL,
    "low_value" numeric,
    "high_value" numeric,
    "optimal_low_value" numeric,
    "optimal_high_value" numeric,
    "source" "text",
    "source_url" "text",
    "notes" "text",
    "version" "text" DEFAULT 'v1'::"text" NOT NULL,
    "active" boolean DEFAULT true NOT NULL,
    CONSTRAINT "reference_ranges_sex_check" CHECK (("sex" = ANY (ARRAY['male'::"text", 'female'::"text", 'any'::"text"])))
);


ALTER TABLE "public"."reference_ranges" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."report_versions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid" NOT NULL,
    "version" "text" NOT NULL,
    "locale" "text" DEFAULT 'en'::"text" NOT NULL,
    "input_snapshot" "jsonb" DEFAULT '{}'::"jsonb",
    "knowledge_report" "jsonb" DEFAULT '{}'::"jsonb",
    "protocol" "jsonb" DEFAULT '{}'::"jsonb",
    "safety_result" "jsonb" DEFAULT '{}'::"jsonb",
    "explainability" "jsonb" DEFAULT '{}'::"jsonb",
    "status" "text" DEFAULT 'completed'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "report_versions_status_check" CHECK (("status" = ANY (ARRAY['processing'::"text", 'completed'::"text", 'approved'::"text", 'approved_with_warnings'::"text", 'blocked'::"text", 'failed'::"text"])))
);


ALTER TABLE "public"."report_versions" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."safety_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid",
    "report_version_id" "uuid",
    "rule_key" "text",
    "severity" "text" DEFAULT 'medium'::"text" NOT NULL,
    "action" "text" DEFAULT 'warn'::"text" NOT NULL,
    "input_snapshot" "jsonb" DEFAULT '{}'::"jsonb",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "analysis_effect_key" "text"
);


ALTER TABLE "public"."safety_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."safety_rules" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "key" "text" NOT NULL,
    "type" "text" NOT NULL,
    "conditions" "jsonb" DEFAULT '{}'::"jsonb",
    "action" "text" DEFAULT 'warn'::"text" NOT NULL,
    "severity" "text" DEFAULT 'medium'::"text" NOT NULL,
    "message_en" "text",
    "message_uk" "text",
    "evidence_source_id" "uuid",
    "active" boolean DEFAULT true,
    "version" "text" DEFAULT 'safety_v1'::"text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "safety_rules_action_check" CHECK (("action" = ANY (ARRAY['allow'::"text", 'warn'::"text", 'doctor_first'::"text", 'block'::"text", 'human_review'::"text"]))),
    CONSTRAINT "safety_rules_severity_check" CHECK (("severity" = ANY (ARRAY['low'::"text", 'medium'::"text", 'high'::"text", 'critical'::"text"])))
);


ALTER TABLE "public"."safety_rules" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."stripe_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "event_id" "text" NOT NULL,
    "event_type" "text" NOT NULL,
    "payload" "jsonb",
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."stripe_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."subscriptions" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "plan_name" "text" DEFAULT 'free'::"text" NOT NULL,
    "status" "text" DEFAULT 'active'::"text",
    "stripe_subscription_id" "text",
    "stripe_customer_id" "text",
    "stripe_status" "text",
    "current_period_start" timestamp with time zone,
    "current_period_end" timestamp with time zone,
    "cancel_at_period_end" boolean DEFAULT false,
    "started_at" timestamp with time zone DEFAULT "now"(),
    "cancelled_at" timestamp with time zone,
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "billing_provider" "text" DEFAULT 'manual'::"text",
    "wayforpay_order_reference" "text",
    "wayforpay_rec_token" "text",
    "wayforpay_regular_mode" "text",
    "creem_customer_id" "text",
    "creem_subscription_id" "text",
    "creem_product_id" "text",
    CONSTRAINT "subscriptions_billing_provider_check" CHECK (("billing_provider" = ANY (ARRAY['manual'::"text", 'stripe'::"text", 'wayforpay'::"text", 'creem'::"text"]))),
    CONSTRAINT "subscriptions_plan_name_check" CHECK (("plan_name" = ANY (ARRAY['free'::"text", 'core'::"text", 'personal'::"text", 'essential'::"text", 'biohacker'::"text", 'nutritionist'::"text"]))),
    CONSTRAINT "subscriptions_status_check" CHECK (("status" = ANY (ARRAY['active'::"text", 'trialing'::"text", 'paused'::"text", 'cancelled'::"text", 'past_due'::"text"])))
);


ALTER TABLE "public"."subscriptions" OWNER TO "postgres";


COMMENT ON COLUMN "public"."subscriptions"."billing_provider" IS 'Which payment provider owns this subscription row: manual (email-activated, the only path before this stage), stripe (dead code path, never live), or wayforpay (UA cabinet checkout, stage 31).';



COMMENT ON COLUMN "public"."subscriptions"."wayforpay_order_reference" IS 'orderReference from the WayForPay Purchase request that created/renewed this subscription -- encodes the user_id, see wayforpay_service.build_order_reference().';



COMMENT ON COLUMN "public"."subscriptions"."wayforpay_rec_token" IS 'recToken WayForPay returns on approved payments -- the card token needed to manage (suspend/resume/cancel) the recurring charge later.';



COMMENT ON COLUMN "public"."subscriptions"."wayforpay_regular_mode" IS 'regularMode sent on the originating Purchase request (monthly/yearly) -- which WayForPay recurring schedule this subscription is on.';



CREATE TABLE IF NOT EXISTS "public"."symptom_assessments" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "session_id" "text" NOT NULL,
    "symptoms" "text"[] NOT NULL,
    "duration" "text" NOT NULL,
    "age_range" "text",
    "sex" "text",
    "email" "text",
    "recommended_labs" "jsonb" DEFAULT '[]'::"jsonb" NOT NULL,
    "source" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "updated_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "claimed_by_user_id" "uuid",
    "claimed_at" timestamp with time zone
);


ALTER TABLE "public"."symptom_assessments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."symptoms" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "upload_id" "uuid",
    "tags" "text"[] DEFAULT '{}'::"text"[] NOT NULL,
    "severity" smallint DEFAULT 5,
    "created_at" timestamp with time zone DEFAULT "now"(),
    CONSTRAINT "symptoms_severity_check" CHECK ((("severity" >= 1) AND ("severity" <= 10)))
);


ALTER TABLE "public"."symptoms" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."timeline_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "event_type" "text" NOT NULL,
    "summary" "text" NOT NULL,
    "source" "text",
    "metadata" "jsonb" DEFAULT '{}'::"jsonb",
    "occurred_at" timestamp with time zone DEFAULT "now"(),
    "analysis_effect_key" "text",
    CONSTRAINT "timeline_events_event_type_check" CHECK (("event_type" = ANY (ARRAY['onboarding_completed'::"text", 'profile_updated'::"text", 'symptoms_logged'::"text", 'complaint_added'::"text", 'lab_uploaded'::"text", 'biomarkers_extracted'::"text", 'protocol_generated'::"text", 'weekly_checkin_submitted'::"text", 'adherence_updated'::"text", 'insight_created'::"text", 'red_flag_triggered'::"text", 'notification_sent'::"text", 'integration_synced'::"text"])))
);


ALTER TABLE "public"."timeline_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_locations" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "user_id" "uuid" NOT NULL,
    "district" "text",
    "city" "text",
    "state" "text",
    "country" "text",
    "is_primary" boolean DEFAULT true,
    "created_at" timestamp with time zone DEFAULT "now"()
);


ALTER TABLE "public"."user_locations" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."user_profile" (
    "id" "uuid" NOT NULL,
    "height_cm" numeric(5,1),
    "weight_kg" numeric(5,1),
    "goals" "text"[] DEFAULT '{}'::"text"[],
    "current_supplements" "text"[] DEFAULT '{}'::"text"[],
    "current_medications" "text"[] DEFAULT '{}'::"text"[],
    "prior_diagnoses" "text",
    "onboarding_complete" boolean DEFAULT false,
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "age" smallint,
    "sex" "text",
    "timezone" "text" DEFAULT 'America/New_York'::"text",
    "medications" "text",
    "allergies" "text",
    "pregnancy_status" "text",
    "knowledge_learning_consent" boolean DEFAULT false NOT NULL,
    CONSTRAINT "user_profile_age_check" CHECK ((("age" > 0) AND ("age" < 130))),
    CONSTRAINT "user_profile_sex_check" CHECK (("sex" = ANY (ARRAY['male'::"text", 'female'::"text", 'other'::"text"])))
);


ALTER TABLE "public"."user_profile" OWNER TO "postgres";


COMMENT ON COLUMN "public"."user_profile"."knowledge_learning_consent" IS 'Explicit opt-in for de-identified cohort learning. Does not affect personalized analysis.';



CREATE TABLE IF NOT EXISTS "public"."users" (
    "id" "uuid" NOT NULL,
    "email" "text" NOT NULL,
    "full_name" "text",
    "age" smallint,
    "sex" "text",
    "timezone" "text" DEFAULT 'America/New_York'::"text",
    "sub_status" "text" DEFAULT 'free'::"text",
    "sub_id" "text",
    "created_at" timestamp with time zone DEFAULT "now"(),
    "updated_at" timestamp with time zone DEFAULT "now"(),
    "stripe_customer_id" "text",
    "stripe_subscription_id" "text",
    "subscription_status" "text" DEFAULT 'free'::"text",
    "current_period_end" timestamp with time zone,
    "onboarding_completed" boolean DEFAULT false,
    "global_role" "text" DEFAULT 'end_user'::"text",
    "plan_type" "text" DEFAULT 'free'::"text" NOT NULL,
    "cab_version" "text" DEFAULT 'cab1'::"text" NOT NULL,
    "clients_enabled" boolean DEFAULT false NOT NULL,
    "trial_ends_at" timestamp with time zone,
    "trial_plan" "text",
    CONSTRAINT "users_age_check" CHECK ((("age" > 0) AND ("age" < 130))),
    CONSTRAINT "users_cab_version_check" CHECK (("cab_version" = ANY (ARRAY['cab1'::"text", 'cab2'::"text"]))),
    CONSTRAINT "users_plan_type_check" CHECK (("plan_type" = ANY (ARRAY['free'::"text", 'essential'::"text", 'biohacker'::"text", 'nutritionist'::"text"]))),
    CONSTRAINT "users_sex_check" CHECK (("sex" = ANY (ARRAY['male'::"text", 'female'::"text", 'other'::"text"]))),
    CONSTRAINT "users_sub_status_check" CHECK (("sub_status" = ANY (ARRAY['free'::"text", 'active'::"text", 'cancelled'::"text"]))),
    CONSTRAINT "users_trial_plan_check" CHECK ((("trial_plan" IS NULL) OR ("trial_plan" = ANY (ARRAY['biohacker'::"text", 'nutritionist'::"text"]))))
);


ALTER TABLE "public"."users" OWNER TO "postgres";


COMMENT ON COLUMN "public"."users"."plan_type" IS 'Server-authoritative product plan; never read from user-editable JWT metadata.';



ALTER TABLE ONLY "public"."analysis_followup_work"
    ADD CONSTRAINT "analysis_followup_work_pkey" PRIMARY KEY ("report_version_id", "effect_type");



ALTER TABLE ONLY "public"."analysis_operations"
    ADD CONSTRAINT "analysis_operations_pkey" PRIMARY KEY ("user_id", "operation_key");



ALTER TABLE ONLY "public"."analysis_operations"
    ADD CONSTRAINT "analysis_operations_report_version_id_key" UNIQUE ("report_version_id");



ALTER TABLE ONLY "public"."analysis_quality_gates"
    ADD CONSTRAINT "analysis_quality_gates_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."analysis_upload_idempotency"
    ADD CONSTRAINT "analysis_upload_idempotency_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."analysis_upload_idempotency"
    ADD CONSTRAINT "analysis_upload_idempotency_user_key_unique" UNIQUE ("user_id", "idempotency_key_hash");



ALTER TABLE ONLY "public"."audit_logs"
    ADD CONSTRAINT "audit_logs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."biomarker_extraction_candidates"
    ADD CONSTRAINT "biomarker_extraction_candidates_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."biomarkers"
    ADD CONSTRAINT "biomarkers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."checkins_weekly"
    ADD CONSTRAINT "checkins_weekly_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."client_programs"
    ADD CONSTRAINT "client_programs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."client_questionnaires"
    ADD CONSTRAINT "client_questionnaires_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."clients"
    ADD CONSTRAINT "clients_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."clients"
    ADD CONSTRAINT "clients_user_id_key" UNIQUE ("user_id");



ALTER TABLE ONLY "public"."clinical_data_integrity_events"
    ADD CONSTRAINT "clinical_data_integrity_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."conditions"
    ADD CONSTRAINT "conditions_key_key" UNIQUE ("key");



ALTER TABLE ONLY "public"."conditions"
    ADD CONSTRAINT "conditions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."creem_webhook_events"
    ADD CONSTRAINT "creem_webhook_events_pkey" PRIMARY KEY ("event_id");



ALTER TABLE ONLY "public"."evidence_gaps"
    ADD CONSTRAINT "evidence_gaps_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."health_failures"
    ADD CONSTRAINT "health_failures_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."health_scores"
    ADD CONSTRAINT "health_scores_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."health_state_versions"
    ADD CONSTRAINT "health_state_versions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."insights"
    ADD CONSTRAINT "insights_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."intervention_events"
    ADD CONSTRAINT "intervention_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."interventions"
    ADD CONSTRAINT "interventions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_token_key" UNIQUE ("token");



ALTER TABLE ONLY "public"."knowledge_chunks"
    ADD CONSTRAINT "knowledge_chunks_document_id_chunk_index_key" UNIQUE ("document_id", "chunk_index");



ALTER TABLE ONLY "public"."knowledge_chunks"
    ADD CONSTRAINT "knowledge_chunks_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."knowledge_documents"
    ADD CONSTRAINT "knowledge_documents_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."knowledge_domain_registry"
    ADD CONSTRAINT "knowledge_domain_registry_key_key" UNIQUE ("key");



ALTER TABLE ONLY "public"."knowledge_domain_registry"
    ADD CONSTRAINT "knowledge_domain_registry_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."knowledge_entities"
    ADD CONSTRAINT "knowledge_entities_key_key" UNIQUE ("key");



ALTER TABLE ONLY "public"."knowledge_entities"
    ADD CONSTRAINT "knowledge_entities_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."knowledge_rules"
    ADD CONSTRAINT "knowledge_rules_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."lab_markers"
    ADD CONSTRAINT "lab_markers_key_key" UNIQUE ("key");



ALTER TABLE ONLY "public"."lab_markers"
    ADD CONSTRAINT "lab_markers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."lab_plan_items"
    ADD CONSTRAINT "lab_plan_items_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."lab_uploads"
    ADD CONSTRAINT "lab_uploads_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."llm_usage_events"
    ADD CONSTRAINT "llm_usage_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."notifications"
    ADD CONSTRAINT "notifications_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."organization_memberships"
    ADD CONSTRAINT "organization_memberships_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."organization_rule_packs"
    ADD CONSTRAINT "organization_rule_packs_organization_id_pack_id_key" UNIQUE ("organization_id", "pack_id");



ALTER TABLE ONLY "public"."organization_rule_packs"
    ADD CONSTRAINT "organization_rule_packs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."organizations"
    ADD CONSTRAINT "organizations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."organizations"
    ADD CONSTRAINT "organizations_slug_key" UNIQUE ("slug");



ALTER TABLE ONLY "public"."partner_api_keys"
    ADD CONSTRAINT "partner_api_keys_key_hash_key" UNIQUE ("key_hash");



ALTER TABLE ONLY "public"."partner_api_keys"
    ADD CONSTRAINT "partner_api_keys_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."partner_biomarkers"
    ADD CONSTRAINT "partner_biomarkers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."partner_embedded_sessions"
    ADD CONSTRAINT "partner_embedded_sessions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."partner_embedded_sessions"
    ADD CONSTRAINT "partner_embedded_sessions_token_hash_key" UNIQUE ("token_hash");



ALTER TABLE ONLY "public"."partner_events"
    ADD CONSTRAINT "partner_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."partner_insights"
    ADD CONSTRAINT "partner_insights_partner_lab_result_id_key" UNIQUE ("partner_lab_result_id");



ALTER TABLE ONLY "public"."partner_insights"
    ADD CONSTRAINT "partner_insights_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."partner_lab_results"
    ADD CONSTRAINT "partner_lab_results_partner_id_external_order_id_external_r_key" UNIQUE ("partner_id", "external_order_id", "external_result_id");



ALTER TABLE ONLY "public"."partner_lab_results"
    ADD CONSTRAINT "partner_lab_results_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."partner_patients"
    ADD CONSTRAINT "partner_patients_partner_id_external_patient_id_key" UNIQUE ("partner_id", "external_patient_id");



ALTER TABLE ONLY "public"."partner_patients"
    ADD CONSTRAINT "partner_patients_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."partners"
    ADD CONSTRAINT "partners_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."partners"
    ADD CONSTRAINT "partners_slug_key" UNIQUE ("slug");



ALTER TABLE ONLY "public"."practitioner_assignments"
    ADD CONSTRAINT "practitioner_assignments_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."practitioner_audit_log"
    ADD CONSTRAINT "practitioner_audit_log_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."practitioner_client_consents"
    ADD CONSTRAINT "practitioner_client_consents_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."practitioner_client_consents"
    ADD CONSTRAINT "practitioner_client_consents_unique_pair" UNIQUE ("client_user_id", "practitioner_id", "organization_id", "scope");



ALTER TABLE ONLY "public"."practitioners"
    ADD CONSTRAINT "practitioners_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."practitioners"
    ADD CONSTRAINT "practitioners_user_id_key" UNIQUE ("user_id");



ALTER TABLE ONLY "public"."programs"
    ADD CONSTRAINT "programs_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."protocols"
    ADD CONSTRAINT "protocols_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."public_funnel_events"
    ADD CONSTRAINT "public_funnel_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."questionnaire_answers"
    ADD CONSTRAINT "questionnaire_answers_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."questionnaire_sessions"
    ADD CONSTRAINT "questionnaire_sessions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."questionnaires"
    ADD CONSTRAINT "questionnaires_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."recommendation_feedback"
    ADD CONSTRAINT "recommendation_feedback_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."recommendations"
    ADD CONSTRAINT "recommendations_key_key" UNIQUE ("key");



ALTER TABLE ONLY "public"."recommendations"
    ADD CONSTRAINT "recommendations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."recurring_complaints"
    ADD CONSTRAINT "recurring_complaints_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."red_flag_events"
    ADD CONSTRAINT "red_flag_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."reference_ranges"
    ADD CONSTRAINT "reference_ranges_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."report_versions"
    ADD CONSTRAINT "report_versions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."rule_evaluations"
    ADD CONSTRAINT "rule_evaluations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."safety_events"
    ADD CONSTRAINT "safety_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."safety_rules"
    ADD CONSTRAINT "safety_rules_key_key" UNIQUE ("key");



ALTER TABLE ONLY "public"."safety_rules"
    ADD CONSTRAINT "safety_rules_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."stripe_events"
    ADD CONSTRAINT "stripe_events_event_id_key" UNIQUE ("event_id");



ALTER TABLE ONLY "public"."stripe_events"
    ADD CONSTRAINT "stripe_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_stripe_subscription_id_key" UNIQUE ("stripe_subscription_id");



ALTER TABLE ONLY "public"."symptom_assessments"
    ADD CONSTRAINT "symptom_assessments_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."symptoms"
    ADD CONSTRAINT "symptoms_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."timeline_events"
    ADD CONSTRAINT "timeline_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."lab_plan_items"
    ADD CONSTRAINT "uq_lab_plan_items_user_report_test" UNIQUE ("user_id", "source_report_version_id", "normalized_test_name", "test_type");



ALTER TABLE ONLY "public"."organization_memberships"
    ADD CONSTRAINT "uq_organization_memberships_org_user" UNIQUE ("organization_id", "user_id");



ALTER TABLE ONLY "public"."user_locations"
    ADD CONSTRAINT "user_locations_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."user_profile"
    ADD CONSTRAINT "user_profile_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_email_key" UNIQUE ("email");



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_pkey" PRIMARY KEY ("id");



CREATE INDEX "analysis_upload_idempotency_expiry_idx" ON "public"."analysis_upload_idempotency" USING "btree" ("expires_at");



CREATE INDEX "idx_analysis_followup_work_global_expired_lease" ON "public"."analysis_followup_work" USING "btree" ("lease_expires_at", "created_at", "report_version_id") WHERE ("status" = 'processing'::"text");



CREATE INDEX "idx_analysis_followup_work_global_retryable" ON "public"."analysis_followup_work" USING "btree" ("status", "created_at", "report_version_id") WHERE ("status" = ANY (ARRAY['pending'::"text", 'retryable'::"text"]));



CREATE INDEX "idx_analysis_followup_work_pending" ON "public"."analysis_followup_work" USING "btree" ("user_id", "status", "created_at");



CREATE INDEX "idx_analysis_operations_upload" ON "public"."analysis_operations" USING "btree" ("upload_id");



CREATE INDEX "idx_analysis_quality_gates_decision" ON "public"."analysis_quality_gates" USING "btree" ("decision");



CREATE INDEX "idx_analysis_quality_gates_upload_user_created" ON "public"."analysis_quality_gates" USING "btree" ("upload_id", "user_id", "created_at" DESC);



CREATE INDEX "idx_analysis_quality_gates_user_created" ON "public"."analysis_quality_gates" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_audit_logs_created_at" ON "public"."audit_logs" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_audit_logs_entity" ON "public"."audit_logs" USING "btree" ("entity_type", "entity_id");



CREATE INDEX "idx_audit_logs_user_id" ON "public"."audit_logs" USING "btree" ("user_id");



CREATE INDEX "idx_biomarker_extraction_candidates_status" ON "public"."biomarker_extraction_candidates" USING "btree" ("user_id", "status", "created_at" DESC);



CREATE INDEX "idx_biomarker_extraction_candidates_upload_user" ON "public"."biomarker_extraction_candidates" USING "btree" ("upload_id", "user_id");



CREATE INDEX "idx_biomarkers_upload_id" ON "public"."biomarkers" USING "btree" ("upload_id");



CREATE INDEX "idx_biomarkers_user_name" ON "public"."biomarkers" USING "btree" ("user_id", "name");



CREATE INDEX "idx_checkins_weekly_user_id" ON "public"."checkins_weekly" USING "btree" ("user_id");



CREATE INDEX "idx_client_programs_client_id" ON "public"."client_programs" USING "btree" ("client_id");



CREATE INDEX "idx_client_programs_program_id" ON "public"."client_programs" USING "btree" ("program_id");



CREATE INDEX "idx_client_programs_status" ON "public"."client_programs" USING "btree" ("status");



CREATE INDEX "idx_client_questionnaires_client_id" ON "public"."client_questionnaires" USING "btree" ("client_id");



CREATE INDEX "idx_client_questionnaires_completed_at" ON "public"."client_questionnaires" USING "btree" ("completed_at" DESC);



CREATE INDEX "idx_client_questionnaires_questionnaire_id" ON "public"."client_questionnaires" USING "btree" ("questionnaire_id");



CREATE INDEX "idx_clients_active_program_id" ON "public"."clients" USING "btree" ("active_program_id");



CREATE INDEX "idx_clients_onboarding_status" ON "public"."clients" USING "btree" ("onboarding_status");



CREATE INDEX "idx_clients_practitioner_id" ON "public"."clients" USING "btree" ("assigned_practitioner_id");



CREATE INDEX "idx_clients_subscription_id" ON "public"."clients" USING "btree" ("subscription_id");



CREATE INDEX "idx_clients_user_id" ON "public"."clients" USING "btree" ("user_id");



CREATE INDEX "idx_clinical_data_integrity_events_status" ON "public"."clinical_data_integrity_events" USING "btree" ("status");



CREATE INDEX "idx_clinical_data_integrity_events_upload_user_created" ON "public"."clinical_data_integrity_events" USING "btree" ("upload_id", "user_id", "created_at" DESC);



CREATE INDEX "idx_clinical_data_integrity_events_user_created" ON "public"."clinical_data_integrity_events" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_conditions_key" ON "public"."conditions" USING "btree" ("key");



CREATE INDEX "idx_evidence_gaps_upload_user_created" ON "public"."evidence_gaps" USING "btree" ("upload_id", "user_id", "created_at" DESC);



CREATE INDEX "idx_evidence_gaps_user_created" ON "public"."evidence_gaps" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_health_failures_created_at" ON "public"."health_failures" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_health_failures_service" ON "public"."health_failures" USING "btree" ("service_name");



CREATE INDEX "idx_health_scores_user_id" ON "public"."health_scores" USING "btree" ("user_id");



CREATE INDEX "idx_health_state_versions_upload_user_created" ON "public"."health_state_versions" USING "btree" ("upload_id", "user_id", "created_at" DESC);



CREATE INDEX "idx_health_state_versions_user_created" ON "public"."health_state_versions" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_insights_user_id" ON "public"."insights" USING "btree" ("user_id");



CREATE INDEX "idx_intervention_events_fulfillment_status" ON "public"."intervention_events" USING "btree" ("user_id", "fulfillment_status") WHERE ("action_type" = 'retest'::"text");



CREATE INDEX "idx_intervention_events_metadata_gin" ON "public"."intervention_events" USING "gin" ("metadata");



CREATE INDEX "idx_intervention_events_related_protocol_id" ON "public"."intervention_events" USING "btree" ("related_protocol_id") WHERE ("related_protocol_id" IS NOT NULL);



CREATE INDEX "idx_intervention_events_retest_source" ON "public"."intervention_events" USING "btree" ("user_id", "source_report_version_id", "action_type") WHERE ("source_report_version_id" IS NOT NULL);



CREATE INDEX "idx_intervention_events_user_started" ON "public"."intervention_events" USING "btree" ("user_id", "started_at");



CREATE INDEX "idx_intervention_events_user_type" ON "public"."intervention_events" USING "btree" ("user_id", "event_type");



CREATE INDEX "idx_interventions_client_program_id" ON "public"."interventions" USING "btree" ("client_program_id");



CREATE INDEX "idx_interventions_practitioner_id" ON "public"."interventions" USING "btree" ("practitioner_id");



CREATE INDEX "idx_invitations_email" ON "public"."invitations" USING "btree" ("email");



CREATE INDEX "idx_invitations_organization_id" ON "public"."invitations" USING "btree" ("organization_id");



CREATE INDEX "idx_invitations_status" ON "public"."invitations" USING "btree" ("status");



CREATE INDEX "idx_invitations_token" ON "public"."invitations" USING "btree" ("token");



CREATE INDEX "idx_knowledge_chunks_document_id" ON "public"."knowledge_chunks" USING "btree" ("document_id");



CREATE INDEX "idx_knowledge_domain_registry_active" ON "public"."knowledge_domain_registry" USING "btree" ("active", "governance_status", "sort_order");



CREATE INDEX "idx_knowledge_entities_key" ON "public"."knowledge_entities" USING "btree" ("key");



CREATE INDEX "idx_knowledge_entities_type" ON "public"."knowledge_entities" USING "btree" ("type");



CREATE INDEX "idx_knowledge_rules_active" ON "public"."knowledge_rules" USING "btree" ("active");



CREATE INDEX "idx_knowledge_rules_copied_from_rule_id" ON "public"."knowledge_rules" USING "btree" ("copied_from_rule_id");



CREATE INDEX "idx_knowledge_rules_key" ON "public"."knowledge_rules" USING "btree" ("key");



CREATE UNIQUE INDEX "idx_knowledge_rules_key_version_unique" ON "public"."knowledge_rules" USING "btree" ("key", "version");



CREATE INDEX "idx_knowledge_rules_status" ON "public"."knowledge_rules" USING "btree" ("governance_status");



CREATE INDEX "idx_lab_markers_key" ON "public"."lab_markers" USING "btree" ("key");



CREATE INDEX "idx_lab_plan_items_source_recommendation" ON "public"."lab_plan_items" USING "btree" ("source_recommendation_id") WHERE ("source_recommendation_id" IS NOT NULL);



CREATE INDEX "idx_lab_plan_items_user_status" ON "public"."lab_plan_items" USING "btree" ("user_id", "status", "created_at" DESC);



CREATE INDEX "idx_lab_uploads_created_at" ON "public"."lab_uploads" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_lab_uploads_user_collected_at" ON "public"."lab_uploads" USING "btree" ("user_id", "collected_at" DESC) WHERE ("collected_at" IS NOT NULL);



CREATE INDEX "idx_lab_uploads_user_id" ON "public"."lab_uploads" USING "btree" ("user_id");



CREATE INDEX "idx_lab_uploads_user_origin" ON "public"."lab_uploads" USING "btree" ("user_id", "data_origin");



CREATE INDEX "idx_lab_uploads_user_reported_at" ON "public"."lab_uploads" USING "btree" ("user_id", "reported_at" DESC) WHERE ("reported_at" IS NOT NULL);



CREATE INDEX "idx_lab_uploads_user_test_date" ON "public"."lab_uploads" USING "btree" ("user_id", "test_date" DESC) WHERE ("test_date" IS NOT NULL);



CREATE INDEX "idx_llm_usage_events_created_at" ON "public"."llm_usage_events" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_llm_usage_events_task_created" ON "public"."llm_usage_events" USING "btree" ("task_name", "created_at" DESC);



CREATE INDEX "idx_llm_usage_events_user_created" ON "public"."llm_usage_events" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_notifications_delivery_status" ON "public"."notifications" USING "btree" ("delivery_status");



CREATE INDEX "idx_notifications_user_id" ON "public"."notifications" USING "btree" ("user_id");



CREATE INDEX "idx_organization_memberships_org_id" ON "public"."organization_memberships" USING "btree" ("organization_id");



CREATE INDEX "idx_organization_memberships_role" ON "public"."organization_memberships" USING "btree" ("role");



CREATE INDEX "idx_organization_memberships_status" ON "public"."organization_memberships" USING "btree" ("status");



CREATE INDEX "idx_organization_memberships_user_id" ON "public"."organization_memberships" USING "btree" ("user_id");



CREATE INDEX "idx_organization_rule_packs_organization_id" ON "public"."organization_rule_packs" USING "btree" ("organization_id");



CREATE INDEX "idx_organization_rule_packs_pack_id" ON "public"."organization_rule_packs" USING "btree" ("pack_id");



CREATE INDEX "idx_organizations_owner_id" ON "public"."organizations" USING "btree" ("owner_id");



CREATE INDEX "idx_partner_api_keys_partner_id" ON "public"."partner_api_keys" USING "btree" ("partner_id");



CREATE INDEX "idx_partner_biomarkers_result_id" ON "public"."partner_biomarkers" USING "btree" ("partner_lab_result_id");



CREATE INDEX "idx_partner_embedded_sessions_partner_id" ON "public"."partner_embedded_sessions" USING "btree" ("partner_id");



CREATE INDEX "idx_partner_events_partner_id" ON "public"."partner_events" USING "btree" ("partner_id");



CREATE INDEX "idx_partner_events_result_id" ON "public"."partner_events" USING "btree" ("partner_lab_result_id");



CREATE INDEX "idx_partner_lab_results_partner_id" ON "public"."partner_lab_results" USING "btree" ("partner_id");



CREATE INDEX "idx_partner_lab_results_patient_id" ON "public"."partner_lab_results" USING "btree" ("partner_patient_id");



CREATE INDEX "idx_practitioner_assignments_client_user_id" ON "public"."practitioner_assignments" USING "btree" ("client_user_id");



CREATE INDEX "idx_practitioner_assignments_organization_id" ON "public"."practitioner_assignments" USING "btree" ("organization_id");



CREATE INDEX "idx_practitioner_assignments_practitioner_id" ON "public"."practitioner_assignments" USING "btree" ("practitioner_id");



CREATE INDEX "idx_practitioner_assignments_status" ON "public"."practitioner_assignments" USING "btree" ("status");



CREATE INDEX "idx_practitioner_audit_log_client_created" ON "public"."practitioner_audit_log" USING "btree" ("client_id", "created_at" DESC);



CREATE INDEX "idx_practitioner_audit_log_practitioner_created" ON "public"."practitioner_audit_log" USING "btree" ("practitioner_id", "created_at" DESC);



CREATE INDEX "idx_practitioners_status" ON "public"."practitioners" USING "btree" ("status");



CREATE INDEX "idx_practitioners_user_id" ON "public"."practitioners" USING "btree" ("user_id");



CREATE INDEX "idx_programs_category" ON "public"."programs" USING "btree" ("category");



CREATE INDEX "idx_programs_status" ON "public"."programs" USING "btree" ("status");



CREATE INDEX "idx_protocols_upload_id" ON "public"."protocols" USING "btree" ("upload_id");



CREATE INDEX "idx_protocols_user_id" ON "public"."protocols" USING "btree" ("user_id");



CREATE INDEX "idx_public_funnel_events_event_created" ON "public"."public_funnel_events" USING "btree" ("event_name", "created_at" DESC);



CREATE INDEX "idx_public_funnel_events_session" ON "public"."public_funnel_events" USING "btree" ("session_id");



CREATE INDEX "idx_questionnaire_answers_session_order" ON "public"."questionnaire_answers" USING "btree" ("session_id", "question_order");



CREATE INDEX "idx_questionnaire_sessions_status" ON "public"."questionnaire_sessions" USING "btree" ("status");



CREATE INDEX "idx_questionnaire_sessions_user_id" ON "public"."questionnaire_sessions" USING "btree" ("user_id");



CREATE INDEX "idx_questionnaires_program_id" ON "public"."questionnaires" USING "btree" ("program_id");



CREATE INDEX "idx_questionnaires_template_type" ON "public"."questionnaires" USING "btree" ("template_type");



CREATE INDEX "idx_recommendation_feedback_recommendation_id" ON "public"."recommendation_feedback" USING "btree" ("recommendation_id");



CREATE INDEX "idx_recommendation_feedback_user_id" ON "public"."recommendation_feedback" USING "btree" ("user_id");



CREATE INDEX "idx_recommendations_key" ON "public"."recommendations" USING "btree" ("key");



CREATE INDEX "idx_recurring_complaints_user_id" ON "public"."recurring_complaints" USING "btree" ("user_id");



CREATE INDEX "idx_red_flag_events_acknowledged" ON "public"."red_flag_events" USING "btree" ("acknowledged");



CREATE INDEX "idx_red_flag_events_user_id" ON "public"."red_flag_events" USING "btree" ("user_id");



CREATE INDEX "idx_reference_ranges_active" ON "public"."reference_ranges" USING "btree" ("active");



CREATE INDEX "idx_reference_ranges_lab_marker_id" ON "public"."reference_ranges" USING "btree" ("lab_marker_id");



CREATE INDEX "idx_report_versions_upload_user_locale" ON "public"."report_versions" USING "btree" ("upload_id", "user_id", "locale", "created_at" DESC);



CREATE INDEX "idx_report_versions_upload_user_locale_created" ON "public"."report_versions" USING "btree" ("upload_id", "user_id", "locale", "created_at" DESC);



CREATE INDEX "idx_report_versions_user_created" ON "public"."report_versions" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_rule_evaluations_rule_id" ON "public"."rule_evaluations" USING "btree" ("rule_id");



CREATE INDEX "idx_rule_evaluations_user_id" ON "public"."rule_evaluations" USING "btree" ("user_id");



CREATE INDEX "idx_safety_events_upload" ON "public"."safety_events" USING "btree" ("upload_id");



CREATE INDEX "idx_safety_events_user_created" ON "public"."safety_events" USING "btree" ("user_id", "created_at" DESC);



CREATE INDEX "idx_safety_rules_active_type" ON "public"."safety_rules" USING "btree" ("active", "type");



CREATE INDEX "idx_stripe_events_created_at" ON "public"."stripe_events" USING "btree" ("created_at" DESC);



CREATE UNIQUE INDEX "idx_stripe_events_event_id" ON "public"."stripe_events" USING "btree" ("event_id");



CREATE INDEX "idx_subscriptions_creem_customer_id" ON "public"."subscriptions" USING "btree" ("creem_customer_id") WHERE ("creem_customer_id" IS NOT NULL);



CREATE UNIQUE INDEX "idx_subscriptions_creem_subscription_id" ON "public"."subscriptions" USING "btree" ("creem_subscription_id") WHERE ("creem_subscription_id" IS NOT NULL);



CREATE INDEX "idx_subscriptions_plan_name" ON "public"."subscriptions" USING "btree" ("plan_name");



CREATE INDEX "idx_subscriptions_status" ON "public"."subscriptions" USING "btree" ("status");



CREATE INDEX "idx_subscriptions_stripe_id" ON "public"."subscriptions" USING "btree" ("stripe_subscription_id");



CREATE INDEX "idx_subscriptions_user_id" ON "public"."subscriptions" USING "btree" ("user_id");



CREATE UNIQUE INDEX "idx_subscriptions_wayforpay_order_ref" ON "public"."subscriptions" USING "btree" ("wayforpay_order_reference") WHERE ("wayforpay_order_reference" IS NOT NULL);



CREATE INDEX "idx_symptom_assessments_claimed_by_user" ON "public"."symptom_assessments" USING "btree" ("claimed_by_user_id", "created_at" DESC) WHERE ("claimed_by_user_id" IS NOT NULL);



CREATE INDEX "idx_symptom_assessments_created" ON "public"."symptom_assessments" USING "btree" ("created_at" DESC);



CREATE INDEX "idx_symptom_assessments_email" ON "public"."symptom_assessments" USING "btree" ("email") WHERE ("email" IS NOT NULL);



CREATE INDEX "idx_symptom_assessments_session" ON "public"."symptom_assessments" USING "btree" ("session_id");



CREATE INDEX "idx_timeline_occurred_at" ON "public"."timeline_events" USING "btree" ("occurred_at" DESC);



CREATE INDEX "idx_timeline_user_id" ON "public"."timeline_events" USING "btree" ("user_id");



CREATE INDEX "idx_user_locations_user_id" ON "public"."user_locations" USING "btree" ("user_id");



CREATE INDEX "idx_users_plan_type" ON "public"."users" USING "btree" ("plan_type");



CREATE INDEX "idx_users_stripe_customer_id" ON "public"."users" USING "btree" ("stripe_customer_id");



CREATE INDEX "idx_users_stripe_subscription_id" ON "public"."users" USING "btree" ("stripe_subscription_id");



CREATE INDEX "idx_users_trial_ends" ON "public"."users" USING "btree" ("trial_ends_at") WHERE ("trial_ends_at" IS NOT NULL);



CREATE INDEX "practitioner_client_consents_access_idx" ON "public"."practitioner_client_consents" USING "btree" ("practitioner_id", "client_user_id", "organization_id") WHERE ("status" = 'granted'::"text");



CREATE UNIQUE INDEX "uq_analysis_quality_gates_effect_key" ON "public"."analysis_quality_gates" USING "btree" ("analysis_effect_key");



CREATE UNIQUE INDEX "uq_audit_logs_effect_key" ON "public"."audit_logs" USING "btree" ("analysis_effect_key");



CREATE UNIQUE INDEX "uq_biomarkers_upload_name" ON "public"."biomarkers" USING "btree" ("upload_id", "lower"("name"));



CREATE UNIQUE INDEX "uq_checkins_weekly_user_week" ON "public"."checkins_weekly" USING "btree" ("user_id", "week_start");



CREATE UNIQUE INDEX "uq_client_programs_active" ON "public"."client_programs" USING "btree" ("client_id") WHERE ("status" = ANY (ARRAY['onboarding'::"text", 'active'::"text", 'paused'::"text"]));



CREATE UNIQUE INDEX "uq_clinical_data_integrity_effect_key" ON "public"."clinical_data_integrity_events" USING "btree" ("analysis_effect_key");



CREATE UNIQUE INDEX "uq_evidence_gaps_effect_key" ON "public"."evidence_gaps" USING "btree" ("analysis_effect_key");



CREATE UNIQUE INDEX "uq_health_state_versions_effect_key" ON "public"."health_state_versions" USING "btree" ("analysis_effect_key");



CREATE UNIQUE INDEX "uq_intervention_events_effect_key" ON "public"."intervention_events" USING "btree" ("analysis_effect_key");



CREATE UNIQUE INDEX "uq_intervention_events_protocol_action" ON "public"."intervention_events" USING "btree" ("user_id", "source_report_version_id", "related_recommendation_id") WHERE (("action_type" = 'protocol_action'::"text") AND ("source_report_version_id" IS NOT NULL) AND ("related_recommendation_id" IS NOT NULL));



CREATE UNIQUE INDEX "uq_intervention_events_retest_target" ON "public"."intervention_events" USING "btree" ("user_id", "source_report_version_id", "action_type", "related_recommendation_id") WHERE (("source_report_version_id" IS NOT NULL) AND ("action_type" = 'retest'::"text"));



CREATE UNIQUE INDEX "uq_lab_uploads_id_user" ON "public"."lab_uploads" USING "btree" ("id", "user_id");



CREATE UNIQUE INDEX "uq_practitioner_assignments_active_pair" ON "public"."practitioner_assignments" USING "btree" ("practitioner_id", "client_user_id") WHERE ("status" = ANY (ARRAY['pending'::"text", 'active'::"text"]));



CREATE UNIQUE INDEX "uq_protocols_effect_key" ON "public"."protocols" USING "btree" ("analysis_effect_key");



CREATE UNIQUE INDEX "uq_protocols_user_upload" ON "public"."protocols" USING "btree" ("user_id", "upload_id");



CREATE UNIQUE INDEX "uq_questionnaire_answers_session_question" ON "public"."questionnaire_answers" USING "btree" ("session_id", "question_id");



CREATE UNIQUE INDEX "uq_report_versions_id_user_upload" ON "public"."report_versions" USING "btree" ("id", "user_id", "upload_id");



CREATE UNIQUE INDEX "uq_safety_events_effect_key" ON "public"."safety_events" USING "btree" ("analysis_effect_key");



CREATE UNIQUE INDEX "uq_timeline_events_effect_key" ON "public"."timeline_events" USING "btree" ("analysis_effect_key");



CREATE OR REPLACE TRIGGER "on_user_created_profile" AFTER INSERT ON "public"."users" FOR EACH ROW EXECUTE FUNCTION "public"."handle_new_user_profile"();



CREATE OR REPLACE TRIGGER "trg_enforce_knowledge_rule_governance" BEFORE UPDATE ON "public"."knowledge_rules" FOR EACH ROW EXECUTE FUNCTION "public"."enforce_knowledge_rule_governance"();



CREATE OR REPLACE TRIGGER "trg_intervention_events_updated_at" BEFORE UPDATE ON "public"."intervention_events" FOR EACH ROW EXECUTE FUNCTION "public"."touch_intervention_events_updated_at"();



CREATE OR REPLACE TRIGGER "trg_knowledge_domain_registry_updated_at" BEFORE UPDATE ON "public"."knowledge_domain_registry" FOR EACH ROW EXECUTE FUNCTION "public"."set_knowledge_domain_registry_updated_at"();



CREATE OR REPLACE TRIGGER "trg_organization_memberships_updated_at" BEFORE UPDATE ON "public"."organization_memberships" FOR EACH ROW EXECUTE FUNCTION "public"."touch_organization_memberships_updated_at"();



CREATE OR REPLACE TRIGGER "trg_organization_rule_packs_updated_at" BEFORE UPDATE ON "public"."organization_rule_packs" FOR EACH ROW EXECUTE FUNCTION "public"."touch_organization_rule_packs_updated_at"();



CREATE OR REPLACE TRIGGER "trg_practitioner_assignments_capacity" BEFORE INSERT OR UPDATE ON "public"."practitioner_assignments" FOR EACH ROW EXECUTE FUNCTION "public"."sync_practitioner_capacity_from_assignments"();



CREATE OR REPLACE TRIGGER "trg_practitioner_assignments_updated_at" BEFORE UPDATE ON "public"."practitioner_assignments" FOR EACH ROW EXECUTE FUNCTION "public"."touch_practitioner_assignments_updated_at"();



CREATE OR REPLACE TRIGGER "trg_prevent_fulfilled_retest_reassignment" BEFORE UPDATE ON "public"."intervention_events" FOR EACH ROW WHEN ((("old"."action_type" = 'retest'::"text") OR ("new"."action_type" = 'retest'::"text"))) EXECUTE FUNCTION "public"."prevent_fulfilled_retest_reassignment"();



CREATE OR REPLACE TRIGGER "trg_sync_knowledge_rule_active_flag" BEFORE INSERT OR UPDATE ON "public"."knowledge_rules" FOR EACH ROW EXECUTE FUNCTION "public"."sync_knowledge_rule_active_flag"();



ALTER TABLE ONLY "public"."analysis_followup_work"
    ADD CONSTRAINT "analysis_followup_work_report_version_id_user_id_upload_id_fkey" FOREIGN KEY ("report_version_id", "user_id", "upload_id") REFERENCES "public"."report_versions"("id", "user_id", "upload_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."analysis_operations"
    ADD CONSTRAINT "analysis_operations_report_version_id_user_id_upload_id_fkey" FOREIGN KEY ("report_version_id", "user_id", "upload_id") REFERENCES "public"."report_versions"("id", "user_id", "upload_id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."analysis_operations"
    ADD CONSTRAINT "analysis_operations_upload_id_user_id_fkey" FOREIGN KEY ("upload_id", "user_id") REFERENCES "public"."lab_uploads"("id", "user_id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."analysis_quality_gates"
    ADD CONSTRAINT "analysis_quality_gates_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."analysis_upload_idempotency"
    ADD CONSTRAINT "analysis_upload_idempotency_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."audit_logs"
    ADD CONSTRAINT "audit_logs_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."biomarker_extraction_candidates"
    ADD CONSTRAINT "biomarker_extraction_candidates_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."biomarker_extraction_candidates"
    ADD CONSTRAINT "biomarker_extraction_candidates_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."biomarkers"
    ADD CONSTRAINT "biomarkers_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."biomarkers"
    ADD CONSTRAINT "biomarkers_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."checkins_weekly"
    ADD CONSTRAINT "checkins_weekly_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."client_programs"
    ADD CONSTRAINT "client_programs_client_id_fkey" FOREIGN KEY ("client_id") REFERENCES "public"."clients"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."client_programs"
    ADD CONSTRAINT "client_programs_program_id_fkey" FOREIGN KEY ("program_id") REFERENCES "public"."programs"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."client_questionnaires"
    ADD CONSTRAINT "client_questionnaires_client_id_fkey" FOREIGN KEY ("client_id") REFERENCES "public"."clients"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."client_questionnaires"
    ADD CONSTRAINT "client_questionnaires_questionnaire_id_fkey" FOREIGN KEY ("questionnaire_id") REFERENCES "public"."questionnaires"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."clients"
    ADD CONSTRAINT "clients_active_program_id_fkey" FOREIGN KEY ("active_program_id") REFERENCES "public"."programs"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."clients"
    ADD CONSTRAINT "clients_assigned_practitioner_id_fkey" FOREIGN KEY ("assigned_practitioner_id") REFERENCES "public"."practitioners"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."clients"
    ADD CONSTRAINT "clients_subscription_id_fkey" FOREIGN KEY ("subscription_id") REFERENCES "public"."subscriptions"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."clients"
    ADD CONSTRAINT "clients_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."clinical_data_integrity_events"
    ADD CONSTRAINT "clinical_data_integrity_events_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."evidence_gaps"
    ADD CONSTRAINT "evidence_gaps_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."health_scores"
    ADD CONSTRAINT "health_scores_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."health_state_versions"
    ADD CONSTRAINT "health_state_versions_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."insights"
    ADD CONSTRAINT "insights_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."intervention_events"
    ADD CONSTRAINT "intervention_events_fulfilled_by_report_version_id_fkey" FOREIGN KEY ("fulfilled_by_report_version_id") REFERENCES "public"."report_versions"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."intervention_events"
    ADD CONSTRAINT "intervention_events_fulfilled_by_upload_id_fkey" FOREIGN KEY ("fulfilled_by_upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."intervention_events"
    ADD CONSTRAINT "intervention_events_source_report_version_id_fkey" FOREIGN KEY ("source_report_version_id") REFERENCES "public"."report_versions"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."intervention_events"
    ADD CONSTRAINT "intervention_events_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."interventions"
    ADD CONSTRAINT "interventions_client_program_id_fkey" FOREIGN KEY ("client_program_id") REFERENCES "public"."client_programs"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."interventions"
    ADD CONSTRAINT "interventions_practitioner_id_fkey" FOREIGN KEY ("practitioner_id") REFERENCES "public"."practitioners"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_accepted_by_user_id_fkey" FOREIGN KEY ("accepted_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_invited_by_fkey" FOREIGN KEY ("invited_by") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."invitations"
    ADD CONSTRAINT "invitations_organization_id_fkey" FOREIGN KEY ("organization_id") REFERENCES "public"."organizations"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."knowledge_chunks"
    ADD CONSTRAINT "knowledge_chunks_document_id_fkey" FOREIGN KEY ("document_id") REFERENCES "public"."knowledge_documents"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."knowledge_rules"
    ADD CONSTRAINT "knowledge_rules_copied_from_rule_id_fkey" FOREIGN KEY ("copied_from_rule_id") REFERENCES "public"."knowledge_rules"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."knowledge_rules"
    ADD CONSTRAINT "knowledge_rules_last_modified_by_fkey" FOREIGN KEY ("last_modified_by") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."knowledge_rules"
    ADD CONSTRAINT "knowledge_rules_medical_reviewed_by_fkey" FOREIGN KEY ("medical_reviewed_by") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."lab_plan_items"
    ADD CONSTRAINT "lab_plan_items_fulfilled_by_report_version_id_fkey" FOREIGN KEY ("fulfilled_by_report_version_id") REFERENCES "public"."report_versions"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."lab_plan_items"
    ADD CONSTRAINT "lab_plan_items_fulfilled_by_upload_id_fkey" FOREIGN KEY ("fulfilled_by_upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."lab_plan_items"
    ADD CONSTRAINT "lab_plan_items_source_report_version_id_fkey" FOREIGN KEY ("source_report_version_id") REFERENCES "public"."report_versions"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."lab_uploads"
    ADD CONSTRAINT "lab_uploads_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."llm_usage_events"
    ADD CONSTRAINT "llm_usage_events_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."llm_usage_events"
    ADD CONSTRAINT "llm_usage_events_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."notifications"
    ADD CONSTRAINT "notifications_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."organization_memberships"
    ADD CONSTRAINT "organization_memberships_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."organization_rule_packs"
    ADD CONSTRAINT "organization_rule_packs_enabled_by_fkey" FOREIGN KEY ("enabled_by") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."organization_rule_packs"
    ADD CONSTRAINT "organization_rule_packs_organization_id_fkey" FOREIGN KEY ("organization_id") REFERENCES "public"."organizations"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."organizations"
    ADD CONSTRAINT "organizations_owner_id_fkey" FOREIGN KEY ("owner_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."partner_api_keys"
    ADD CONSTRAINT "partner_api_keys_partner_id_fkey" FOREIGN KEY ("partner_id") REFERENCES "public"."partners"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_biomarkers"
    ADD CONSTRAINT "partner_biomarkers_partner_lab_result_id_fkey" FOREIGN KEY ("partner_lab_result_id") REFERENCES "public"."partner_lab_results"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_embedded_sessions"
    ADD CONSTRAINT "partner_embedded_sessions_partner_id_fkey" FOREIGN KEY ("partner_id") REFERENCES "public"."partners"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_embedded_sessions"
    ADD CONSTRAINT "partner_embedded_sessions_partner_lab_result_id_fkey" FOREIGN KEY ("partner_lab_result_id") REFERENCES "public"."partner_lab_results"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_embedded_sessions"
    ADD CONSTRAINT "partner_embedded_sessions_partner_patient_id_fkey" FOREIGN KEY ("partner_patient_id") REFERENCES "public"."partner_patients"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_events"
    ADD CONSTRAINT "partner_events_partner_id_fkey" FOREIGN KEY ("partner_id") REFERENCES "public"."partners"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_insights"
    ADD CONSTRAINT "partner_insights_partner_lab_result_id_fkey" FOREIGN KEY ("partner_lab_result_id") REFERENCES "public"."partner_lab_results"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_lab_results"
    ADD CONSTRAINT "partner_lab_results_partner_id_fkey" FOREIGN KEY ("partner_id") REFERENCES "public"."partners"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_lab_results"
    ADD CONSTRAINT "partner_lab_results_partner_patient_id_fkey" FOREIGN KEY ("partner_patient_id") REFERENCES "public"."partner_patients"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."partner_patients"
    ADD CONSTRAINT "partner_patients_partner_id_fkey" FOREIGN KEY ("partner_id") REFERENCES "public"."partners"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."practitioner_assignments"
    ADD CONSTRAINT "practitioner_assignments_assigned_by_fkey" FOREIGN KEY ("assigned_by") REFERENCES "auth"."users"("id") ON DELETE RESTRICT;



ALTER TABLE ONLY "public"."practitioner_assignments"
    ADD CONSTRAINT "practitioner_assignments_client_user_id_fkey" FOREIGN KEY ("client_user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."practitioner_assignments"
    ADD CONSTRAINT "practitioner_assignments_organization_id_fkey" FOREIGN KEY ("organization_id") REFERENCES "public"."organizations"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."practitioner_assignments"
    ADD CONSTRAINT "practitioner_assignments_practitioner_id_fkey" FOREIGN KEY ("practitioner_id") REFERENCES "public"."practitioners"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."practitioner_client_consents"
    ADD CONSTRAINT "practitioner_client_consents_client_user_id_fkey" FOREIGN KEY ("client_user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."practitioner_client_consents"
    ADD CONSTRAINT "practitioner_client_consents_organization_id_fkey" FOREIGN KEY ("organization_id") REFERENCES "public"."organizations"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."practitioner_client_consents"
    ADD CONSTRAINT "practitioner_client_consents_practitioner_id_fkey" FOREIGN KEY ("practitioner_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."practitioners"
    ADD CONSTRAINT "practitioners_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."programs"
    ADD CONSTRAINT "programs_created_by_user_id_fkey" FOREIGN KEY ("created_by_user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."protocols"
    ADD CONSTRAINT "protocols_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."protocols"
    ADD CONSTRAINT "protocols_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."questionnaire_answers"
    ADD CONSTRAINT "questionnaire_answers_session_id_fkey" FOREIGN KEY ("session_id") REFERENCES "public"."questionnaire_sessions"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."questionnaire_answers"
    ADD CONSTRAINT "questionnaire_answers_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."questionnaire_sessions"
    ADD CONSTRAINT "questionnaire_sessions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."questionnaires"
    ADD CONSTRAINT "questionnaires_program_id_fkey" FOREIGN KEY ("program_id") REFERENCES "public"."programs"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."recommendation_feedback"
    ADD CONSTRAINT "recommendation_feedback_recommendation_id_fkey" FOREIGN KEY ("recommendation_id") REFERENCES "public"."recommendations"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."recommendation_feedback"
    ADD CONSTRAINT "recommendation_feedback_rule_evaluation_id_fkey" FOREIGN KEY ("rule_evaluation_id") REFERENCES "public"."rule_evaluations"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."recommendation_feedback"
    ADD CONSTRAINT "recommendation_feedback_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."recurring_complaints"
    ADD CONSTRAINT "recurring_complaints_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."red_flag_events"
    ADD CONSTRAINT "red_flag_events_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."reference_ranges"
    ADD CONSTRAINT "reference_ranges_lab_marker_id_fkey" FOREIGN KEY ("lab_marker_id") REFERENCES "public"."lab_markers"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."report_versions"
    ADD CONSTRAINT "report_versions_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."report_versions"
    ADD CONSTRAINT "report_versions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."rule_evaluations"
    ADD CONSTRAINT "rule_evaluations_rule_id_fkey" FOREIGN KEY ("rule_id") REFERENCES "public"."knowledge_rules"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."rule_evaluations"
    ADD CONSTRAINT "rule_evaluations_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."safety_events"
    ADD CONSTRAINT "safety_events_report_version_id_fkey" FOREIGN KEY ("report_version_id") REFERENCES "public"."report_versions"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."safety_events"
    ADD CONSTRAINT "safety_events_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."safety_events"
    ADD CONSTRAINT "safety_events_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."subscriptions"
    ADD CONSTRAINT "subscriptions_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."symptom_assessments"
    ADD CONSTRAINT "symptom_assessments_claimed_by_user_id_fkey" FOREIGN KEY ("claimed_by_user_id") REFERENCES "auth"."users"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."symptoms"
    ADD CONSTRAINT "symptoms_upload_id_fkey" FOREIGN KEY ("upload_id") REFERENCES "public"."lab_uploads"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."symptoms"
    ADD CONSTRAINT "symptoms_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."timeline_events"
    ADD CONSTRAINT "timeline_events_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_locations"
    ADD CONSTRAINT "user_locations_user_id_fkey" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."user_profile"
    ADD CONSTRAINT "user_profile_id_fkey" FOREIGN KEY ("id") REFERENCES "public"."users"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."users"
    ADD CONSTRAINT "users_id_fkey" FOREIGN KEY ("id") REFERENCES "auth"."users"("id") ON DELETE CASCADE;



CREATE POLICY "BiomarkerCandidates: users see own candidates" ON "public"."biomarker_extraction_candidates" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "BiomarkerCandidates: users update own candidates" ON "public"."biomarker_extraction_candidates" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Biomarkers: insert own" ON "public"."biomarkers" FOR INSERT WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Biomarkers: select own" ON "public"."biomarkers" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Biomarkers: update own" ON "public"."biomarkers" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Checkins: insert own" ON "public"."checkins_weekly" FOR INSERT WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Checkins: select own" ON "public"."checkins_weekly" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Checkins: update own" ON "public"."checkins_weekly" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Client questionnaires: users see own responses" ON "public"."client_questionnaires" FOR SELECT USING ((("client_id" = ( SELECT "clients"."id"
   FROM "public"."clients"
  WHERE ("clients"."user_id" = "auth"."uid"()))) OR (EXISTS ( SELECT 1
   FROM "public"."clients" "c"
  WHERE (("c"."id" = "client_questionnaires"."client_id") AND ("c"."assigned_practitioner_id" = ( SELECT "practitioners"."id"
           FROM "public"."practitioners"
          WHERE ("practitioners"."user_id" = "auth"."uid"()))))))));



CREATE POLICY "Clients: practitioners see assigned" ON "public"."clients" FOR SELECT USING (("assigned_practitioner_id" = ( SELECT "practitioners"."id"
   FROM "public"."practitioners"
  WHERE ("practitioners"."user_id" = "auth"."uid"()))));



CREATE POLICY "Clients: users see own" ON "public"."clients" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Complaints: delete own" ON "public"."recurring_complaints" FOR DELETE USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Complaints: insert own" ON "public"."recurring_complaints" FOR INSERT WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Complaints: select own" ON "public"."recurring_complaints" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "HealthScores: select own" ON "public"."health_scores" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Insights: select own" ON "public"."insights" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Insights: update own" ON "public"."insights" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Invitations: admins see org invitations" ON "public"."invitations" FOR SELECT USING (("organization_id" IN ( SELECT "organization_members"."organization_id"
   FROM "public"."organization_members"
  WHERE (("organization_members"."user_id" = "auth"."uid"()) AND ("organization_members"."role" = ANY (ARRAY['org_owner'::"text", 'client_admin'::"text"]))))));



CREATE POLICY "Lab uploads: insert own" ON "public"."lab_uploads" FOR INSERT WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Lab uploads: select own" ON "public"."lab_uploads" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Lab uploads: update own" ON "public"."lab_uploads" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Notifications: select own" ON "public"."notifications" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Notifications: update own" ON "public"."notifications" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "OrgMemberships: admins see org members" ON "public"."organization_memberships" FOR SELECT USING ("public"."is_org_membership_admin"("organization_id", "auth"."uid"()));



CREATE POLICY "OrgMemberships: see own membership" ON "public"."organization_memberships" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Organizations: members see their org" ON "public"."organizations" FOR SELECT USING (("id" IN ( SELECT "organization_memberships"."organization_id"
   FROM "public"."organization_memberships"
  WHERE (("organization_memberships"."user_id" = "auth"."uid"()) AND (COALESCE("organization_memberships"."status", 'active'::"text") = 'active'::"text")))));



CREATE POLICY "Organizations: owners see all" ON "public"."organizations" FOR SELECT USING (("auth"."uid"() = "owner_id"));



CREATE POLICY "Practitioners: users see own" ON "public"."practitioners" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Protocols: insert own" ON "public"."protocols" FOR INSERT WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Protocols: select own" ON "public"."protocols" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Protocols: update own" ON "public"."protocols" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Questionnaires: authenticated read" ON "public"."questionnaires" FOR SELECT USING (true);



CREATE POLICY "RedFlags: select own" ON "public"."red_flag_events" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "RedFlags: update own" ON "public"."red_flag_events" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "ReportVersions: users see own report versions" ON "public"."report_versions" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "SafetyEvents: users see own safety events" ON "public"."safety_events" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Subscriptions: users see own" ON "public"."subscriptions" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Symptoms: insert own" ON "public"."symptoms" FOR INSERT WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Symptoms: select own" ON "public"."symptoms" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Symptoms: update own" ON "public"."symptoms" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Timeline: select own" ON "public"."timeline_events" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "UserLocations: insert own" ON "public"."user_locations" FOR INSERT WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "UserLocations: select own" ON "public"."user_locations" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "UserLocations: update own" ON "public"."user_locations" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "UserProfile: insert own" ON "public"."user_profile" FOR INSERT WITH CHECK (("auth"."uid"() = "id"));



CREATE POLICY "UserProfile: select own" ON "public"."user_profile" FOR SELECT USING (("auth"."uid"() = "id"));



CREATE POLICY "UserProfile: update own" ON "public"."user_profile" FOR UPDATE USING (("auth"."uid"() = "id")) WITH CHECK (("auth"."uid"() = "id"));



CREATE POLICY "Users can read own analysis quality gates" ON "public"."analysis_quality_gates" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can read own biomarker extraction candidates" ON "public"."biomarker_extraction_candidates" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can read own clinical data integrity events" ON "public"."clinical_data_integrity_events" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can read own evidence gaps" ON "public"."evidence_gaps" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can read own health state versions" ON "public"."health_state_versions" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can read own report versions" ON "public"."report_versions" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can read own safety events" ON "public"."safety_events" FOR SELECT USING (("auth"."uid"() = "user_id"));



CREATE POLICY "Users can update own biomarker extraction candidates" ON "public"."biomarker_extraction_candidates" FOR UPDATE USING (("auth"."uid"() = "user_id")) WITH CHECK (("auth"."uid"() = "user_id"));



CREATE POLICY "Users: insert own" ON "public"."users" FOR INSERT WITH CHECK (("auth"."uid"() = "id"));



CREATE POLICY "Users: select own" ON "public"."users" FOR SELECT USING (("auth"."uid"() = "id"));



CREATE POLICY "Users: update own" ON "public"."users" FOR UPDATE USING (("auth"."uid"() = "id")) WITH CHECK (("auth"."uid"() = "id"));



ALTER TABLE "public"."analysis_followup_work" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."analysis_operations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."analysis_quality_gates" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."analysis_upload_idempotency" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."audit_logs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."biomarker_extraction_candidates" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."biomarkers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."checkins_weekly" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."client_programs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."client_questionnaires" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."clients" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."clinical_data_integrity_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."conditions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."creem_webhook_events" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "deny_all_conditions" ON "public"."conditions" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_knowledge_chunks" ON "public"."knowledge_chunks" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_knowledge_documents" ON "public"."knowledge_documents" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_knowledge_entities" ON "public"."knowledge_entities" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_knowledge_rules" ON "public"."knowledge_rules" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_lab_markers" ON "public"."lab_markers" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_partner_api_keys" ON "public"."partner_api_keys" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_partner_biomarkers" ON "public"."partner_biomarkers" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_partner_embedded_sessions" ON "public"."partner_embedded_sessions" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_partner_events" ON "public"."partner_events" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_partner_insights" ON "public"."partner_insights" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_partner_lab_results" ON "public"."partner_lab_results" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_partner_patients" ON "public"."partner_patients" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_partners" ON "public"."partners" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_recommendation_feedback" ON "public"."recommendation_feedback" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_recommendations" ON "public"."recommendations" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_reference_ranges" ON "public"."reference_ranges" TO "authenticated", "anon" USING (false) WITH CHECK (false);



CREATE POLICY "deny_all_rule_evaluations" ON "public"."rule_evaluations" TO "authenticated", "anon" USING (false) WITH CHECK (false);



ALTER TABLE "public"."evidence_gaps" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."health_failures" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."health_scores" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."health_state_versions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."insights" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."intervention_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."interventions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."invitations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."knowledge_chunks" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."knowledge_documents" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."knowledge_domain_registry" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "knowledge_domain_registry_service_role_all" ON "public"."knowledge_domain_registry" TO "service_role" USING (true) WITH CHECK (true);



ALTER TABLE "public"."knowledge_entities" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."knowledge_rules" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."lab_markers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."lab_plan_items" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."lab_uploads" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."llm_usage_events" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "llm_usage_events_select_own" ON "public"."llm_usage_events" FOR SELECT TO "authenticated" USING (("auth"."uid"() = "user_id"));



ALTER TABLE "public"."notifications" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."organization_memberships" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."organization_rule_packs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."organizations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."partner_api_keys" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."partner_biomarkers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."partner_embedded_sessions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."partner_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."partner_insights" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."partner_lab_results" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."partner_patients" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."partners" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."practitioner_assignments" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."practitioner_audit_log" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "practitioner_audit_log_service_role_all" ON "public"."practitioner_audit_log" TO "service_role" USING (true) WITH CHECK (true);



ALTER TABLE "public"."practitioner_client_consents" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."practitioners" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."programs" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."protocols" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."public_funnel_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."questionnaire_answers" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."questionnaire_sessions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."questionnaires" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."recommendation_feedback" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."recommendations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."recurring_complaints" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."red_flag_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."reference_ranges" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."report_versions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."rule_evaluations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."safety_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."safety_rules" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "service_role_analysis_followup_work" ON "public"."analysis_followup_work" TO "service_role" USING (true) WITH CHECK (true);



ALTER TABLE "public"."stripe_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."subscriptions" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."symptom_assessments" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."symptoms" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."timeline_events" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_locations" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."user_profile" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."users" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "vitaloop_finalizer_analysis_followup_work" ON "public"."analysis_followup_work" TO "vitaloop_finalizer" USING (true) WITH CHECK (true);



CREATE POLICY "vitaloop_finalizer_analysis_operations" ON "public"."analysis_operations" TO "vitaloop_finalizer" USING (true) WITH CHECK (true);



CREATE POLICY "vitaloop_finalizer_biomarkers" ON "public"."biomarkers" TO "vitaloop_finalizer" USING (true) WITH CHECK (true);



CREATE POLICY "vitaloop_finalizer_lab_uploads" ON "public"."lab_uploads" TO "vitaloop_finalizer" USING (true) WITH CHECK (true);



CREATE POLICY "vitaloop_finalizer_protocols" ON "public"."protocols" TO "vitaloop_finalizer" USING (true) WITH CHECK (true);



CREATE POLICY "vitaloop_finalizer_report_versions" ON "public"."report_versions" TO "vitaloop_finalizer" USING (true) WITH CHECK (true);



GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";
GRANT ALL ON SCHEMA "public" TO "vitaloop_finalizer";



REVOKE ALL ON FUNCTION "public"."atomic_finalization_schema_preflight"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."atomic_finalization_schema_preflight"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."autonomous_recovery_schema_preflight"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."autonomous_recovery_schema_preflight"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."bind_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."bind_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."claim_analysis_followup_work"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text", "p_lease_token" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."claim_analysis_followup_work"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text", "p_lease_token" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."complete_analysis_followup_work"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text", "p_lease_token" "uuid", "p_status" "text", "p_error_code" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."complete_analysis_followup_work"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text", "p_lease_token" "uuid", "p_status" "text", "p_error_code" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."complete_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."complete_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") TO "service_role";



GRANT ALL ON FUNCTION "public"."enforce_knowledge_rule_governance"() TO "anon";
GRANT ALL ON FUNCTION "public"."enforce_knowledge_rule_governance"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."enforce_knowledge_rule_governance"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."finalize_lab_analysis"("p_user_id" "uuid", "p_upload_id" "uuid", "p_operation_key" "uuid", "p_input_hash" "text", "p_base_generation" bigint, "p_report_version_id" "uuid", "p_locale" "text", "p_pipeline_version" "text", "p_biomarkers" "jsonb", "p_report" "jsonb") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."finalize_lab_analysis"("p_user_id" "uuid", "p_upload_id" "uuid", "p_operation_key" "uuid", "p_input_hash" "text", "p_base_generation" bigint, "p_report_version_id" "uuid", "p_locale" "text", "p_pipeline_version" "text", "p_biomarkers" "jsonb", "p_report" "jsonb") TO "service_role";



GRANT ALL ON FUNCTION "public"."handle_new_client"() TO "anon";
GRANT ALL ON FUNCTION "public"."handle_new_client"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."handle_new_client"() TO "service_role";



GRANT ALL ON FUNCTION "public"."handle_new_subscription"() TO "anon";
GRANT ALL ON FUNCTION "public"."handle_new_subscription"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."handle_new_subscription"() TO "service_role";



GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "anon";
GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."handle_new_user"() TO "service_role";



GRANT ALL ON FUNCTION "public"."handle_new_user_profile"() TO "anon";
GRANT ALL ON FUNCTION "public"."handle_new_user_profile"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."handle_new_user_profile"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."is_org_membership_admin"("target_org_id" "uuid", "actor_user_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."is_org_membership_admin"("target_org_id" "uuid", "actor_user_id" "uuid") TO "anon";
GRANT ALL ON FUNCTION "public"."is_org_membership_admin"("target_org_id" "uuid", "actor_user_id" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."is_org_membership_admin"("target_org_id" "uuid", "actor_user_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."lab_analysis_canon_numeric"("p_value" "jsonb") FROM PUBLIC;



REVOKE ALL ON FUNCTION "public"."lab_analysis_enc"("p" "text") FROM PUBLIC;



REVOKE ALL ON FUNCTION "public"."lab_analysis_input_digest"("p_upload_id" "uuid", "p_locale" "text", "p_pipeline_version" "text", "p_rows" "jsonb") FROM PUBLIC;



REVOKE ALL ON FUNCTION "public"."lab_analysis_num_eq"("a" "jsonb", "b" "jsonb") FROM PUBLIC;



REVOKE ALL ON FUNCTION "public"."lab_analysis_recovery_payload_hash"("p_payload" "jsonb") FROM PUBLIC;



REVOKE ALL ON FUNCTION "public"."lab_analysis_validate_projection"("p_rows" "jsonb") FROM PUBLIC;



REVOKE ALL ON FUNCTION "public"."lab_analysis_validate_report"("p_report" "jsonb", "p_report_version_id" "uuid", "p_locale" "text", "p_rows" "jsonb") FROM PUBLIC;



REVOKE ALL ON FUNCTION "public"."load_analysis_followup_work_payload"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."load_analysis_followup_work_payload"("p_user_id" "uuid", "p_report_version_id" "uuid", "p_effect_type" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."prevent_fulfilled_retest_reassignment"() TO "anon";
GRANT ALL ON FUNCTION "public"."prevent_fulfilled_retest_reassignment"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."prevent_fulfilled_retest_reassignment"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."project_report_protocol"("p_user_id" "uuid", "p_upload_id" "uuid", "p_report_version_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."project_report_protocol"("p_user_id" "uuid", "p_upload_id" "uuid", "p_report_version_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."provision_public_user_from_auth"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."provision_public_user_from_auth"() TO "anon";
GRANT ALL ON FUNCTION "public"."provision_public_user_from_auth"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."provision_public_user_from_auth"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."release_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."release_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text", "p_upload_id" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."reserve_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."reserve_analysis_upload_request"("p_user_id" "uuid", "p_idempotency_key_hash" "text", "p_request_hash" "text") TO "service_role";



GRANT ALL ON FUNCTION "public"."set_knowledge_domain_registry_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."set_knowledge_domain_registry_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."set_knowledge_domain_registry_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."sync_knowledge_rule_active_flag"() TO "anon";
GRANT ALL ON FUNCTION "public"."sync_knowledge_rule_active_flag"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."sync_knowledge_rule_active_flag"() TO "service_role";



GRANT ALL ON FUNCTION "public"."sync_practitioner_capacity_from_assignments"() TO "anon";
GRANT ALL ON FUNCTION "public"."sync_practitioner_capacity_from_assignments"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."sync_practitioner_capacity_from_assignments"() TO "service_role";



GRANT ALL ON FUNCTION "public"."touch_intervention_events_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."touch_intervention_events_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."touch_intervention_events_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."touch_organization_memberships_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."touch_organization_memberships_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."touch_organization_memberships_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."touch_organization_rule_packs_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."touch_organization_rule_packs_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."touch_organization_rule_packs_updated_at"() TO "service_role";



GRANT ALL ON FUNCTION "public"."touch_practitioner_assignments_updated_at"() TO "anon";
GRANT ALL ON FUNCTION "public"."touch_practitioner_assignments_updated_at"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."touch_practitioner_assignments_updated_at"() TO "service_role";



GRANT ALL ON TABLE "public"."analysis_followup_work" TO "anon";
GRANT ALL ON TABLE "public"."analysis_followup_work" TO "authenticated";
GRANT ALL ON TABLE "public"."analysis_followup_work" TO "service_role";
GRANT SELECT,INSERT,UPDATE ON TABLE "public"."analysis_followup_work" TO "vitaloop_finalizer";



GRANT ALL ON TABLE "public"."analysis_operations" TO "anon";
GRANT ALL ON TABLE "public"."analysis_operations" TO "authenticated";
GRANT ALL ON TABLE "public"."analysis_operations" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."analysis_operations" TO "vitaloop_finalizer";



GRANT ALL ON TABLE "public"."analysis_quality_gates" TO "anon";
GRANT ALL ON TABLE "public"."analysis_quality_gates" TO "authenticated";
GRANT ALL ON TABLE "public"."analysis_quality_gates" TO "service_role";



GRANT ALL ON TABLE "public"."analysis_upload_idempotency" TO "service_role";



GRANT ALL ON TABLE "public"."audit_logs" TO "anon";
GRANT ALL ON TABLE "public"."audit_logs" TO "authenticated";
GRANT ALL ON TABLE "public"."audit_logs" TO "service_role";



GRANT ALL ON TABLE "public"."biomarker_extraction_candidates" TO "anon";
GRANT ALL ON TABLE "public"."biomarker_extraction_candidates" TO "authenticated";
GRANT ALL ON TABLE "public"."biomarker_extraction_candidates" TO "service_role";



GRANT ALL ON TABLE "public"."biomarkers" TO "anon";
GRANT ALL ON TABLE "public"."biomarkers" TO "authenticated";
GRANT ALL ON TABLE "public"."biomarkers" TO "service_role";
GRANT SELECT,INSERT,DELETE ON TABLE "public"."biomarkers" TO "vitaloop_finalizer";



GRANT ALL ON TABLE "public"."checkins_weekly" TO "anon";
GRANT ALL ON TABLE "public"."checkins_weekly" TO "authenticated";
GRANT ALL ON TABLE "public"."checkins_weekly" TO "service_role";



GRANT ALL ON TABLE "public"."client_programs" TO "anon";
GRANT ALL ON TABLE "public"."client_programs" TO "authenticated";
GRANT ALL ON TABLE "public"."client_programs" TO "service_role";



GRANT ALL ON TABLE "public"."client_questionnaires" TO "anon";
GRANT ALL ON TABLE "public"."client_questionnaires" TO "authenticated";
GRANT ALL ON TABLE "public"."client_questionnaires" TO "service_role";



GRANT ALL ON TABLE "public"."clients" TO "anon";
GRANT ALL ON TABLE "public"."clients" TO "authenticated";
GRANT ALL ON TABLE "public"."clients" TO "service_role";



GRANT ALL ON TABLE "public"."clinical_data_integrity_events" TO "anon";
GRANT ALL ON TABLE "public"."clinical_data_integrity_events" TO "authenticated";
GRANT ALL ON TABLE "public"."clinical_data_integrity_events" TO "service_role";



GRANT ALL ON TABLE "public"."conditions" TO "anon";
GRANT ALL ON TABLE "public"."conditions" TO "authenticated";
GRANT ALL ON TABLE "public"."conditions" TO "service_role";



GRANT ALL ON TABLE "public"."creem_webhook_events" TO "service_role";



GRANT ALL ON TABLE "public"."evidence_gaps" TO "anon";
GRANT ALL ON TABLE "public"."evidence_gaps" TO "authenticated";
GRANT ALL ON TABLE "public"."evidence_gaps" TO "service_role";



GRANT ALL ON TABLE "public"."health_failures" TO "anon";
GRANT ALL ON TABLE "public"."health_failures" TO "authenticated";
GRANT ALL ON TABLE "public"."health_failures" TO "service_role";



GRANT ALL ON TABLE "public"."health_scores" TO "anon";
GRANT ALL ON TABLE "public"."health_scores" TO "authenticated";
GRANT ALL ON TABLE "public"."health_scores" TO "service_role";



GRANT ALL ON TABLE "public"."health_state_versions" TO "anon";
GRANT ALL ON TABLE "public"."health_state_versions" TO "authenticated";
GRANT ALL ON TABLE "public"."health_state_versions" TO "service_role";



GRANT ALL ON TABLE "public"."insights" TO "anon";
GRANT ALL ON TABLE "public"."insights" TO "authenticated";
GRANT ALL ON TABLE "public"."insights" TO "service_role";



GRANT ALL ON TABLE "public"."intervention_events" TO "anon";
GRANT ALL ON TABLE "public"."intervention_events" TO "authenticated";
GRANT ALL ON TABLE "public"."intervention_events" TO "service_role";



GRANT ALL ON TABLE "public"."interventions" TO "anon";
GRANT ALL ON TABLE "public"."interventions" TO "authenticated";
GRANT ALL ON TABLE "public"."interventions" TO "service_role";



GRANT ALL ON TABLE "public"."invitations" TO "anon";
GRANT ALL ON TABLE "public"."invitations" TO "authenticated";
GRANT ALL ON TABLE "public"."invitations" TO "service_role";



GRANT ALL ON TABLE "public"."knowledge_chunks" TO "anon";
GRANT ALL ON TABLE "public"."knowledge_chunks" TO "authenticated";
GRANT ALL ON TABLE "public"."knowledge_chunks" TO "service_role";



GRANT ALL ON TABLE "public"."rule_evaluations" TO "anon";
GRANT ALL ON TABLE "public"."rule_evaluations" TO "authenticated";
GRANT ALL ON TABLE "public"."rule_evaluations" TO "service_role";



GRANT SELECT ON TABLE "public"."knowledge_cohort_observations" TO "service_role";



GRANT ALL ON TABLE "public"."knowledge_documents" TO "anon";
GRANT ALL ON TABLE "public"."knowledge_documents" TO "authenticated";
GRANT ALL ON TABLE "public"."knowledge_documents" TO "service_role";



GRANT ALL ON TABLE "public"."knowledge_domain_registry" TO "anon";
GRANT ALL ON TABLE "public"."knowledge_domain_registry" TO "authenticated";
GRANT ALL ON TABLE "public"."knowledge_domain_registry" TO "service_role";



GRANT ALL ON TABLE "public"."knowledge_entities" TO "anon";
GRANT ALL ON TABLE "public"."knowledge_entities" TO "authenticated";
GRANT ALL ON TABLE "public"."knowledge_entities" TO "service_role";



GRANT ALL ON TABLE "public"."knowledge_rules" TO "anon";
GRANT ALL ON TABLE "public"."knowledge_rules" TO "authenticated";
GRANT ALL ON TABLE "public"."knowledge_rules" TO "service_role";



GRANT ALL ON TABLE "public"."lab_markers" TO "anon";
GRANT ALL ON TABLE "public"."lab_markers" TO "authenticated";
GRANT ALL ON TABLE "public"."lab_markers" TO "service_role";



GRANT ALL ON TABLE "public"."lab_plan_items" TO "anon";
GRANT ALL ON TABLE "public"."lab_plan_items" TO "authenticated";
GRANT ALL ON TABLE "public"."lab_plan_items" TO "service_role";



GRANT ALL ON TABLE "public"."lab_uploads" TO "anon";
GRANT ALL ON TABLE "public"."lab_uploads" TO "authenticated";
GRANT ALL ON TABLE "public"."lab_uploads" TO "service_role";
GRANT SELECT ON TABLE "public"."lab_uploads" TO "vitaloop_finalizer";



GRANT UPDATE("status") ON TABLE "public"."lab_uploads" TO "vitaloop_finalizer";



GRANT UPDATE("analysis_generation") ON TABLE "public"."lab_uploads" TO "vitaloop_finalizer";



GRANT ALL ON TABLE "public"."llm_usage_events" TO "anon";
GRANT ALL ON TABLE "public"."llm_usage_events" TO "authenticated";
GRANT ALL ON TABLE "public"."llm_usage_events" TO "service_role";



GRANT ALL ON TABLE "public"."notifications" TO "anon";
GRANT ALL ON TABLE "public"."notifications" TO "authenticated";
GRANT ALL ON TABLE "public"."notifications" TO "service_role";



GRANT ALL ON TABLE "public"."organization_memberships" TO "anon";
GRANT ALL ON TABLE "public"."organization_memberships" TO "authenticated";
GRANT ALL ON TABLE "public"."organization_memberships" TO "service_role";



GRANT ALL ON TABLE "public"."organization_members" TO "anon";
GRANT ALL ON TABLE "public"."organization_members" TO "authenticated";
GRANT ALL ON TABLE "public"."organization_members" TO "service_role";



GRANT ALL ON TABLE "public"."organization_rule_packs" TO "anon";
GRANT ALL ON TABLE "public"."organization_rule_packs" TO "authenticated";
GRANT ALL ON TABLE "public"."organization_rule_packs" TO "service_role";



GRANT ALL ON TABLE "public"."organizations" TO "anon";
GRANT ALL ON TABLE "public"."organizations" TO "authenticated";
GRANT ALL ON TABLE "public"."organizations" TO "service_role";



GRANT ALL ON TABLE "public"."partner_api_keys" TO "anon";
GRANT ALL ON TABLE "public"."partner_api_keys" TO "authenticated";
GRANT ALL ON TABLE "public"."partner_api_keys" TO "service_role";



GRANT ALL ON TABLE "public"."partner_biomarkers" TO "anon";
GRANT ALL ON TABLE "public"."partner_biomarkers" TO "authenticated";
GRANT ALL ON TABLE "public"."partner_biomarkers" TO "service_role";



GRANT ALL ON TABLE "public"."partner_embedded_sessions" TO "anon";
GRANT ALL ON TABLE "public"."partner_embedded_sessions" TO "authenticated";
GRANT ALL ON TABLE "public"."partner_embedded_sessions" TO "service_role";



GRANT ALL ON TABLE "public"."partner_events" TO "anon";
GRANT ALL ON TABLE "public"."partner_events" TO "authenticated";
GRANT ALL ON TABLE "public"."partner_events" TO "service_role";



GRANT ALL ON TABLE "public"."partner_insights" TO "anon";
GRANT ALL ON TABLE "public"."partner_insights" TO "authenticated";
GRANT ALL ON TABLE "public"."partner_insights" TO "service_role";



GRANT ALL ON TABLE "public"."partner_lab_results" TO "anon";
GRANT ALL ON TABLE "public"."partner_lab_results" TO "authenticated";
GRANT ALL ON TABLE "public"."partner_lab_results" TO "service_role";



GRANT ALL ON TABLE "public"."partner_patients" TO "anon";
GRANT ALL ON TABLE "public"."partner_patients" TO "authenticated";
GRANT ALL ON TABLE "public"."partner_patients" TO "service_role";



GRANT ALL ON TABLE "public"."partners" TO "anon";
GRANT ALL ON TABLE "public"."partners" TO "authenticated";
GRANT ALL ON TABLE "public"."partners" TO "service_role";



GRANT ALL ON TABLE "public"."practitioner_assignments" TO "anon";
GRANT ALL ON TABLE "public"."practitioner_assignments" TO "authenticated";
GRANT ALL ON TABLE "public"."practitioner_assignments" TO "service_role";



GRANT ALL ON TABLE "public"."practitioner_audit_log" TO "service_role";



GRANT ALL ON TABLE "public"."practitioner_client_consents" TO "service_role";



GRANT ALL ON TABLE "public"."practitioners" TO "anon";
GRANT ALL ON TABLE "public"."practitioners" TO "authenticated";
GRANT ALL ON TABLE "public"."practitioners" TO "service_role";



GRANT ALL ON TABLE "public"."programs" TO "anon";
GRANT ALL ON TABLE "public"."programs" TO "authenticated";
GRANT ALL ON TABLE "public"."programs" TO "service_role";



GRANT ALL ON TABLE "public"."protocols" TO "anon";
GRANT ALL ON TABLE "public"."protocols" TO "authenticated";
GRANT ALL ON TABLE "public"."protocols" TO "service_role";
GRANT SELECT,INSERT,UPDATE ON TABLE "public"."protocols" TO "vitaloop_finalizer";



GRANT ALL ON TABLE "public"."public_funnel_events" TO "anon";
GRANT ALL ON TABLE "public"."public_funnel_events" TO "authenticated";
GRANT ALL ON TABLE "public"."public_funnel_events" TO "service_role";



GRANT ALL ON TABLE "public"."questionnaire_answers" TO "anon";
GRANT ALL ON TABLE "public"."questionnaire_answers" TO "authenticated";
GRANT ALL ON TABLE "public"."questionnaire_answers" TO "service_role";



GRANT ALL ON TABLE "public"."questionnaire_sessions" TO "anon";
GRANT ALL ON TABLE "public"."questionnaire_sessions" TO "authenticated";
GRANT ALL ON TABLE "public"."questionnaire_sessions" TO "service_role";



GRANT ALL ON TABLE "public"."questionnaires" TO "anon";
GRANT ALL ON TABLE "public"."questionnaires" TO "authenticated";
GRANT ALL ON TABLE "public"."questionnaires" TO "service_role";



GRANT ALL ON TABLE "public"."recommendation_feedback" TO "anon";
GRANT ALL ON TABLE "public"."recommendation_feedback" TO "authenticated";
GRANT ALL ON TABLE "public"."recommendation_feedback" TO "service_role";



GRANT ALL ON TABLE "public"."recommendations" TO "anon";
GRANT ALL ON TABLE "public"."recommendations" TO "authenticated";
GRANT ALL ON TABLE "public"."recommendations" TO "service_role";



GRANT ALL ON TABLE "public"."recurring_complaints" TO "anon";
GRANT ALL ON TABLE "public"."recurring_complaints" TO "authenticated";
GRANT ALL ON TABLE "public"."recurring_complaints" TO "service_role";



GRANT ALL ON TABLE "public"."red_flag_events" TO "anon";
GRANT ALL ON TABLE "public"."red_flag_events" TO "authenticated";
GRANT ALL ON TABLE "public"."red_flag_events" TO "service_role";



GRANT ALL ON TABLE "public"."reference_ranges" TO "anon";
GRANT ALL ON TABLE "public"."reference_ranges" TO "authenticated";
GRANT ALL ON TABLE "public"."reference_ranges" TO "service_role";



GRANT ALL ON TABLE "public"."report_versions" TO "anon";
GRANT ALL ON TABLE "public"."report_versions" TO "authenticated";
GRANT ALL ON TABLE "public"."report_versions" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."report_versions" TO "vitaloop_finalizer";



GRANT ALL ON TABLE "public"."safety_events" TO "anon";
GRANT ALL ON TABLE "public"."safety_events" TO "authenticated";
GRANT ALL ON TABLE "public"."safety_events" TO "service_role";



GRANT ALL ON TABLE "public"."safety_rules" TO "anon";
GRANT ALL ON TABLE "public"."safety_rules" TO "authenticated";
GRANT ALL ON TABLE "public"."safety_rules" TO "service_role";



GRANT ALL ON TABLE "public"."stripe_events" TO "anon";
GRANT ALL ON TABLE "public"."stripe_events" TO "authenticated";
GRANT ALL ON TABLE "public"."stripe_events" TO "service_role";



GRANT ALL ON TABLE "public"."subscriptions" TO "anon";
GRANT ALL ON TABLE "public"."subscriptions" TO "authenticated";
GRANT ALL ON TABLE "public"."subscriptions" TO "service_role";



GRANT ALL ON TABLE "public"."symptom_assessments" TO "anon";
GRANT ALL ON TABLE "public"."symptom_assessments" TO "authenticated";
GRANT ALL ON TABLE "public"."symptom_assessments" TO "service_role";



GRANT ALL ON TABLE "public"."symptoms" TO "anon";
GRANT ALL ON TABLE "public"."symptoms" TO "authenticated";
GRANT ALL ON TABLE "public"."symptoms" TO "service_role";



GRANT ALL ON TABLE "public"."timeline_events" TO "anon";
GRANT ALL ON TABLE "public"."timeline_events" TO "authenticated";
GRANT ALL ON TABLE "public"."timeline_events" TO "service_role";



GRANT ALL ON TABLE "public"."user_locations" TO "anon";
GRANT ALL ON TABLE "public"."user_locations" TO "authenticated";
GRANT ALL ON TABLE "public"."user_locations" TO "service_role";



GRANT ALL ON TABLE "public"."user_profile" TO "anon";
GRANT ALL ON TABLE "public"."user_profile" TO "authenticated";
GRANT ALL ON TABLE "public"."user_profile" TO "service_role";



GRANT ALL ON TABLE "public"."users" TO "anon";
GRANT ALL ON TABLE "public"."users" TO "authenticated";
GRANT ALL ON TABLE "public"."users" TO "service_role";



ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "service_role";







