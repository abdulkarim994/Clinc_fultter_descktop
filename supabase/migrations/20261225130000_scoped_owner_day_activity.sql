-- Read-only operational counts for the explicitly supported single-clinic
-- owner dashboard. Not income, paid, debt, visit/patient or financial totals.
-- No canonical materialization, sync watermark, data rewrite or enrollment.
begin;
set local lock_timeout='3s';
create or replace function public.scoped_owner_day_activity_v1(p_clinic text,p_day date)
returns jsonb
language plpgsql stable security definer set search_path=''
set datestyle='ISO, YMD'
as $fn$
declare
  v_actor uuid:=auth.uid();
  v_clinics jsonb;
  v_appts bigint;
  v_records bigint;
  v_pros bigint;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if app_private.my_tenant() is distinct from v_actor or app_private.my_clinics() is not null then
    raise exception 'day_activity_scope_unavailable' using errcode='42501';
  end if;
  v_clinics:=public.clinic_names(v_actor);
  if p_clinic is null or btrim(p_clinic)='' or btrim(p_clinic)<>p_clinic
      or octet_length(p_clinic)>512 or jsonb_array_length(v_clinics) is distinct from 1
      or v_clinics->>0 is distinct from p_clinic then
    raise exception 'day_activity_scope_unavailable' using errcode='42501';
  end if;
  if p_day is null or not isfinite(p_day) or p_day < date '0001-01-01'
      or p_day > date '9999-12-31' then
    raise exception 'invalid_day_activity_date' using errcode='22023';
  end if;
  -- The existing tenant/entity/live/date expression index bounds source
  -- reads to the requested day; all scope checks precede aggregation. Exact
  -- canonical clinic only; no inferred/unassigned/name-based coverage.
  select count(*) filter(where s.entity='appointments'),
         count(*) filter(where s.entity='records'),
         count(*) filter(where s.entity='prosthetics')
  into v_appts,v_records,v_pros
  from public.sync_rows s
  where s.user_id=v_actor and s.entity in ('appointments','records','prosthetics')
    and s.clinic_id=p_clinic and not s._deleted
    and (s.payload->>'date') collate "C"=p_day::text collate "C"
    and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload);
  return jsonb_build_object('protocol',1,'actor',v_actor,'clinic',p_clinic,'day',p_day,
    'scope','exact_assigned_live_rows_only','counts',jsonb_build_object(
      'appointment_rows',v_appts,'record_rows',v_records,'prosthetic_rows',v_pros));
end;
$fn$;
revoke all on function public.scoped_owner_day_activity_v1(text,date) from public,anon;
grant execute on function public.scoped_owner_day_activity_v1(text,date) to authenticated;
notify pgrst,'reload schema';
commit;
