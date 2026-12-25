-- Additive/read-only: exact owner, single configured clinic, at most one week
-- and twenty appointments. This is not a complete calendar snapshot (date/ID
-- cursor is mutable), a legacy identity reconciliation, or a sync watermark.
begin;
set local lock_timeout='3s';
create or replace function public.scoped_calendar_week_page_v1(
    p_clinic text, p_from date, p_to date,
    p_after_date date default null, p_after_id text default null,
    p_limit integer default 20)
returns jsonb
language plpgsql stable security definer set search_path=''
set datestyle='ISO, YMD'
as $fn$
declare
  v_actor uuid := auth.uid();
  v_clinics jsonb;
  v_rows jsonb;
  v_more boolean;
  v_next jsonb;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  -- Deliberately owner-only: a restricted member must never infer owner
  -- permissions or query even their own supplied clinic via this contract.
  if app_private.my_tenant() is distinct from v_actor or
      app_private.my_clinics() is not null then
    raise exception 'calendar_scope_unavailable' using errcode='42501';
  end if;
  v_clinics := public.clinic_names(v_actor);
  if p_clinic is null or btrim(p_clinic)='' or btrim(p_clinic)<>p_clinic or
     octet_length(p_clinic)>512 or jsonb_array_length(v_clinics) is distinct from 1 or
     v_clinics->>0 is distinct from p_clinic then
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
revoke all on function public.scoped_calendar_week_page_v1(text,date,date,date,text,integer) from public,anon;
grant execute on function public.scoped_calendar_week_page_v1(text,date,date,date,text,integer) to authenticated;
notify pgrst,'reload schema';
commit;
