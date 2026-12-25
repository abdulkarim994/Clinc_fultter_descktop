-- Read-only multi-clinic owner capability. Existing v1 and selective
-- admission are unchanged. No enrollment, writes, aggregate clinic guess,
-- legacy name-based links, or canonical data changes.
begin;
set local lock_timeout='3s';

create or replace function app_private.owner_selected_clinic_v2(p_clinic text)
returns boolean language plpgsql stable security invoker set search_path=''
as $fn$
declare
  v_actor uuid := auth.uid();
  v_clinics jsonb;
begin
  if v_actor is null or app_private.my_tenant() is distinct from v_actor
     or app_private.my_clinics() is not null
     or p_clinic is null or btrim(p_clinic)='' or btrim(p_clinic)<>p_clinic
     or octet_length(p_clinic)>512 then
    return false;
  end if;
  v_clinics := public.clinic_names(v_actor);
  if jsonb_typeof(v_clinics) is distinct from 'array' then return false; end if;
  if jsonb_array_length(v_clinics)=0 or exists(
    select 1 from jsonb_array_elements(v_clinics) e(value)
    where jsonb_typeof(e.value)<>'string'
      or btrim(e.value#>>'{}')=''
      or btrim(e.value#>>'{}')<>e.value#>>'{}'
      or octet_length(e.value#>>'{}')>512
  ) or (select count(distinct e.value) from jsonb_array_elements(v_clinics) e(value))
      <>jsonb_array_length(v_clinics) then
    return false;
  end if;
  return exists(select 1 from jsonb_array_elements(v_clinics) e(value)
    where e.value=to_jsonb(p_clinic));
end
$fn$;
revoke all on function app_private.owner_selected_clinic_v2(text) from public,anon,authenticated;

create or replace function public.scoped_calendar_week_page_v2(
    p_clinic text, p_from date, p_to date,
    p_after_date date default null, p_after_id text default null,
    p_limit integer default 20)
returns jsonb
language plpgsql stable security definer set search_path=''
set datestyle='ISO, YMD'
as $fn$
declare
  v_actor uuid := auth.uid();
  v_rows jsonb;
  v_more boolean;
  v_next jsonb;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  -- This contract permits multiple configured clinics, but each request must
  -- explicitly select exactly one. Its canonical row predicate remains exact.
  if not app_private.owner_selected_clinic_v2(p_clinic) then
    raise exception 'calendar_scope_unavailable' using errcode='42501';
  end if;
  if p_from is null or p_to is null or not isfinite(p_from) or not isfinite(p_to)
      or p_from < date '0001-01-01' or p_to > date '9999-12-31'
      or p_to-p_from not between 1 and 7 or p_limit is null or p_limit not between 1 and 20
      or (p_after_date is null) <> (p_after_id is null)
      or (p_after_date is not null and (p_after_date < p_from or p_after_date >= p_to
          or btrim(p_after_id)='' or octet_length(p_after_id)>256)) then
    raise exception 'invalid_calendar_cursor' using errcode='22023';
  end if;
  -- Visibility and canonical clinic filtering precede the limit. Do not
  -- infer clinic from historical payload names. Do not return patient
  -- registry/clinical records, raw attachment data, or appointment notes.
  with page as materialized (
    select s.id,s.payload->>'date' as row_date,
      app_private.project_member_payload(s.entity,s.id,s.payload) as payload
    from public.sync_rows s
    where s.user_id=v_actor and s.entity='appointments' and not s._deleted
      and s.clinic_id=p_clinic
      and (s.payload->>'date') collate "C" >= p_from::text collate "C"
      and (s.payload->>'date') collate "C" < p_to::text collate "C"
      -- Keep the indexed lexical bounds, but reject impossible calendar
      -- dates (e.g. December 32) without ever casting untrusted legacy text.
      -- The requested interval is already validated as 1..7 finite days.
      and jsonb_typeof(s.payload->'date')='string'
      and s.payload->>'date' in (
        select (p_from+d)::text from generate_series(0,p_to-p_from-1) d
      )
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
      and (p_after_date is null or ((s.payload->>'date') collate "C",s.id collate "C")
          > (p_after_date::text collate "C",p_after_id collate "C"))
    order by (s.payload->>'date') collate "C",s.id collate "C"
    limit p_limit+1
  ), numbered as (
    select p.*,row_number() over(order by p.row_date collate "C",p.id collate "C") rn
    from page p
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id',id,'date',row_date,'clinic_id',p_clinic,
      -- Never stringify objects/arrays under permitted legacy field names:
      -- those may contain nested notes or clinical payloads. Nullable scalar
      -- strings are the complete public calendar display contract.
      'patient_name',case when jsonb_typeof(payload->'patient_name')='string' then left(payload->>'patient_name',512) end,
      'time',case when jsonb_typeof(payload->'time')='string' then left(payload->>'time',64) end,
      'service',case when jsonb_typeof(payload->'service')='string' then left(payload->>'service',512) end,
      'status',case when jsonb_typeof(payload->'status')='string' then left(payload->>'status',64) end) order by rn)
      filter(where rn<=p_limit),'[]'::jsonb), count(*)>p_limit,
      (array_agg(jsonb_build_object('date',row_date,'id',id)) filter(where rn=p_limit))[1]
  into v_rows,v_more,v_next from numbered;
  return jsonb_build_object('protocol',1,'actor',v_actor,'clinic',p_clinic,
      'from',p_from,'to',p_to,'scope','exact_assigned_server_rows',
      'has_more',v_more,'next',case when v_more then v_next else null end,'rows',v_rows);
end;
$fn$;
revoke all on function public.scoped_calendar_week_page_v2(text,date,date,date,text,integer) from public,anon;
grant execute on function public.scoped_calendar_week_page_v2(text,date,date,date,text,integer) to authenticated;


-- Exact owner directory for a *selected configured clinic*, not an account
-- aggregate. Reuse the existing live registry/link proof and 20-row hard cap.
create or replace function public.list_thin_patients_owner_clinic_v2(
  p_clinic text,p_after_name text default null,p_after_id text default null,p_limit integer default 20)
returns table(id text,name text,file_code text,clinic_id text,sort_key text)
language plpgsql stable security definer set search_path=''
as $fn$
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if not app_private.owner_selected_clinic_v2(p_clinic)
     or not app_private.member_has_permission('patients_records') then
    raise exception 'patient_directory_scope_unavailable' using errcode='42501';
  end if;
  if (p_after_name is null)<>(p_after_id is null)
     or (p_after_id is not null and (btrim(p_after_id)='' or octet_length(p_after_id)>256))
     or p_limit is null or p_limit not between 1 and 20 then
    raise exception 'invalid_patient_directory_cursor' using errcode='22023';
  end if;
  return query
  select r.id,r.name,r.file_code,r.clinic_id,r.sort_key
  from public.list_thin_patients_v1(p_clinic,array[p_clinic],p_after_name,p_after_id,p_limit) r;
end
$fn$;
revoke all on function public.list_thin_patients_owner_clinic_v2(text,text,text,integer) from public,anon;
grant execute on function public.list_thin_patients_owner_clinic_v2(text,text,text,integer) to authenticated;
notify pgrst,'reload schema';
commit;
