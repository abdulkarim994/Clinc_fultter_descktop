-- Explicit, read-only selective startup enrollment. No enrollment is
-- created by this migration. An absent flag/default account remains legacy.
-- This is a narrow owner preview contract, not proof of full financial,
-- calendar, write, or cache-eviction coverage.
begin;
set local lock_timeout = '3s';
create or replace function public.selective_sync_capability_v1()
returns jsonb
language plpgsql stable security definer set search_path=''
as $fn$
declare
  v_actor uuid := auth.uid();
  v_config jsonb;
  v_control jsonb;
  v_supported boolean := false;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if app_private.my_tenant() is distinct from v_actor or
      app_private.my_clinics() is not null or
      not app_private.member_has_permission('patients_records') then
    return jsonb_build_object('protocol',1,'actor',v_actor,'supported',false);
  end if;
  select value into v_config from app_private.config
    where key='selective_sync_rollout_v1';
  if v_config->>'protocol' is distinct from '1' or
     v_config->'owners'->v_actor::text is distinct from 'true'::jsonb then
    return jsonb_build_object('protocol',1,'actor',v_actor,'supported',false);
  end if;
  -- The preview contract is deliberately limited to one exact owner clinic.
  if jsonb_array_length(public.clinic_names(v_actor)) is distinct from 1 or exists (
    select 1 from unnest(array[
      'public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text)',
      'public.list_thin_patients_v1(text,text[],text,text,integer)',
      'public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[])',
      'public.selective_cache_revision_proof(uuid,text,jsonb)',
      'public.fetch_patient_exact_view_summary(text,text)',
      'public.fetch_patient_section_page(text,text,text,bigint,text,integer)',
      'public.fetch_patient_visit_sync_page(text,text,bigint,text,integer)',
      'public.fetch_patient_appointment_registry(text,text)',
      'public.qa_appointment_note_cas_capability_v1()',
      'public.treasury_month_summary(text)'
    ]) sig
    where to_regprocedure(sig) is null or
      not coalesce(has_function_privilege('authenticated',to_regprocedure(sig),'EXECUTE'),false)
  ) then
    return jsonb_build_object('protocol',1,'actor',v_actor,'supported',false);
  end if;
  -- Reuse the strict split-control proof (legacy-only/staff fail closed).
  -- It returns at most one bounded control row to this DB function; the
  -- response below never exposes the row or any account payload.
  v_control := public.pull_sparse_scope_v1(p_limit=>1);
  v_supported := v_control->>'control_contract'='2'
      and not (v_control ? 'error');
  return jsonb_build_object('protocol',1,'actor',v_actor,
      'supported',coalesce(v_supported,false),
      'contract',case when v_supported then 'owner_single_clinic_preview_v1' else null end);
end;
$fn$;
revoke all on function public.selective_sync_capability_v1() from public,anon;
grant execute on function public.selective_sync_capability_v1() to authenticated;
notify pgrst,'reload schema';
commit;
