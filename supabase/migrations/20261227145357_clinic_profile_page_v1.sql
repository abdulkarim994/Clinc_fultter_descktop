-- Keyset pagination shared by phone and desktop. Existing clients keep their
-- old RPCs. The only public entry point runs with the caller's privileges.
set local lock_timeout = '3s';

-- Direct SELECT on sync_rows is deliberately unavailable to authenticated.
-- Keep indexed lookup private and apply the same visibility and projection
-- checks as member_sync_rows before paging, including on direct helper calls.
create or replace function app_private.clinic_profile_page_v1(
  p_patient_id text, p_clinic_id text, p_section text, p_after jsonb
) returns jsonb language plpgsql stable security definer
set search_path = '' set plan_cache_mode = force_custom_plan as $$
declare
  actor uuid := auth.uid();
  tenant uuid := app_private.my_tenant();
  allowed text[] := app_private.my_clinics();
  pid text := nullif(btrim(p_patient_id),'');
  cl text := nullif(btrim(p_clinic_id),'');
  kinds text[];
  page_size int := case when p_section='print' then 200 else 20 end;
  result jsonb;
begin
  if actor is null or tenant is null or pid is null or cl is null
      or app_private.member_has_permission('patients_records') is not true
      or (p_section in ('debts','print') and app_private.member_has_permission('finance') is not true)
      or (p_section='xrays' and app_private.member_has_permission('xrays') is not true)
      or (allowed is not null and (p_section='xrays' or (cl=any(allowed)) is not true))
      or not exists(select 1 from public.sync_rows s where s.user_id=tenant
        and s.entity='patients' and s.id=pid and not s._deleted
        and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)) then
    raise exception 'profile_unavailable' using errcode='42501';
  end if;
  kinds := case p_section
    when 'visits' then array['records','prosthetics']
    when 'debts' then array['debts']
    when 'appts' then array['appointments','queue_patients']
    when 'xrays' then array['xrays']
    when 'print' then array['records','prosthetics','debts']
  end;
  if kinds is null or (p_after is not null and (
    jsonb_typeof(p_after) <> 'object' or p_after->>'section' is distinct from p_section
    or p_after->>'patient' is distinct from pid or p_after->>'clinic' is distinct from cl
    or (p_after->>'entity'=any(kinds)) is not true or nullif(p_after->>'id','') is null
    or p_after->>'date' is null or jsonb_typeof(p_after->'activity') is distinct from 'number'
  )) then raise exception 'invalid_profile_cursor' using errcode='22023'; end if;

  with eligible as materialized (
    select s.entity,s.id,
      coalesce(s.payload->>'date','') collate "C" as day_key,
      case when s.payload->>'_activityAt' ~ '^[0-9]{1,19}([.][0-9]{1,6})?$'
        then (s.payload->>'_activityAt')::numeric else 0 end as act
    from public.sync_rows s
    where s.user_id=tenant and s.entity=any(kinds)
      and nullif(btrim(s.payload->>'patient_id'),'')=pid
      and s.clinic_id=cl
      and (s._deleted=false or p_section='print')
      and (p_section <> 'visits' or (
        not app_private.m_truthy(s.payload->'isDebt') and
        not app_private.m_truthy(s.payload->'isAnalysis')))
      and (allowed is null or app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload))
  ), page as materialized (
    select entity,id,day_key,act from eligible e where p_after is null or
      (e.day_key,e.act,e.id collate "C",e.entity collate "C") <
      (p_after->>'date',(p_after->>'activity')::numeric,p_after->>'id',p_after->>'entity')
    order by day_key desc,act desc,id collate "C" desc,entity collate "C" desc
    limit page_size+1
  ), limited as materialized (
    select entity,id,day_key,act, row_number() over(order by day_key desc,act desc,id collate "C" desc,entity collate "C" desc) n
    from page order by n limit page_size
  )
  select jsonb_build_object('version',1,'actor',actor,'tenant',tenant,
    'patient',pid,'clinic',cl,'section',p_section,
    'count',case when p_after is null then (select count(*) from eligible) end,
    'next',case when (select count(*) from page)>page_size then
      (select jsonb_build_object('section',p_section,'patient',pid,'clinic',cl,
        'date',day_key,'activity',act,'entity',entity,'id',id) from limited where n=page_size) end,
    'rows',coalesce(jsonb_agg(jsonb_build_object(
      'user_id',s.user_id,'entity',s.entity,'id',s.id,'clinic_id',s.clinic_id,
      '_hlc',s._hlc,'_deleted',s._deleted,'_origin',s._origin,
      'server_seq',s.server_seq,'updated_at',s.updated_at,'txid',s.txid,
      'payload',app_private.project_member_payload(s.entity,s.id,s.payload)
    ) order by l.n),'[]'::jsonb))
  into result from limited l join public.sync_rows s
    on s.user_id=tenant and s.entity=l.entity and s.id=l.id;
  return result;
end $$;
revoke all on function app_private.clinic_profile_page_v1(text,text,text,jsonb) from public,anon;
grant execute on function app_private.clinic_profile_page_v1(text,text,text,jsonb) to authenticated;

create or replace function public.clinic_profile_page_v1(
  p_patient_id text,p_clinic_id text,p_section text,p_after jsonb default null
) returns jsonb language sql stable security invoker set search_path = ''
as $$ select app_private.clinic_profile_page_v1($1,$2,$3,$4) $$;
revoke all on function public.clinic_profile_page_v1(text,text,text,jsonb) from public,anon;
grant execute on function public.clinic_profile_page_v1(text,text,text,jsonb) to authenticated;
