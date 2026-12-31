-- (A) Clinic accounts: speed only. No table, index or alert rule changes.
--
-- Cause (reproduced on PostgreSQL 17 with a 180k-row synthetic tenant): every
-- member read ran app_private.can_see_row once per tenant row. Each call re-read
-- the membership 3-6 times and, for a patient of another clinic, scanned all of
-- the member's clinic rows because "payload->>'patient_id' = id" has no index.
-- bootstrap_window, pull_tail and list_active_patients therefore never finished
-- within the statement timeout.
--
-- Fix: membership is read once per statement, visibility is a set condition the
-- planner can index, and payload projection runs on returned rows only. The
-- rules themselves (0143) are unchanged. Safe to apply alone.
-- Rollback: supabase/rollback/20261231080000_clinic_member_read_speed.sql
set local lock_timeout = '3s';
set local statement_timeout = '60s';

-- Stop if a definition replaced below is not the one this file was written for.
do $guard$
declare r record; actual text;
begin
  for r in select * from (values
    ('clinic_rpc_v5.f7_bootstrap_window(date,integer,text,text,bigint,integer,date)','64d59f4e1470958c7d1aec67460841a7'),
    ('clinic_rpc_v5.f5_pull_changes_v2(bigint,bigint,bigint,bigint,integer)','c857f85d141bbbdb615571ea9c509636'),
    ('clinic_rpc_v5.f5_pull_changes(bigint,bigint,bigint,bigint,integer)','224f6870ef1f8acae21238ff8c7d8ef4'),
    ('clinic_rpc_v5.f1_pull_tail(integer)','25e0424de394af4c32d2762507e1f5c1'),
    ('clinic_rpc_v5.f3_list_active_patients(integer,text,integer)','7b0444ebf8b0039274910869cce9ec5e'),
    ('clinic_rpc_v5.f0_server_high_water()','108bf1f8bb6daef2803a9826855be32e'),
    ('app_private.fetch_date_page_keys(text,text,text,text,text,integer,boolean,boolean,text,boolean,boolean,boolean)','a4b5c0cd7cf52262c6ddfeb020023ca8'),
    ('clinic_rpc_v5.f6_fetch_patient_history_v2(text,text,bigint,text,text,integer)','e7ab4c8bd15b239acffed9382e5d1dbd'),
    ('clinic_rpc_v5.f2_fetch_patient_history(text,text)','c0ea15a3d5d573259dcff716efb0409a'),
    ('app_private.visible_directory_v5(text)','298e3296274ba7865d8a0fb29d20855e'),
    ('clinic_rpc_v5.f3_get_clinic_booking_inbox_v2(bigint,bigint,integer)','90e162cde6bfece7f182a099938de10a'),
    ('clinic_rpc_v5.f2_get_owner_booking_alerts_v2(text,text[])','6df3c89cb7291faef64cee3f0e9e479d'),
    ('app_private.project_member_payload(text,text,jsonb)','0f346a2a1f82873671c1fbeaac6cbabc'),
    ('app_private.can_see_row(text,text,text,jsonb)','376008d44637d3ba07001b1f30ad9ec9')
  ) t(sig, fp) loop
    select md5(regexp_replace(p.prosrc, '\s+', ' ', 'g')) into actual
      from pg_catalog.pg_proc p where p.oid = to_regprocedure(r.sig);
    if actual is distinct from r.fp then
      raise exception 'Definition drift in %: expected %, found %', r.sig, r.fp, coalesce(actual, 'missing');
    end if;
  end loop;
end $guard$;

create type app_private.member_scope as (
  tenant uuid, clinics text[], records boolean, finance boolean);

-- One membership read. Same outcomes as my_tenant(), my_clinics() and
-- member_has_permission(): owner and admin have clinics = null; a revoked
-- member has no tenant.
create function app_private.member_scope_v1() returns app_private.member_scope
language plpgsql stable security definer set search_path = '' as $fn$
declare
  v_uid uuid := auth.uid();
  m app_private.tenant_members%rowtype;
  s app_private.member_scope;
begin
  if v_uid is null then return row(null, null, false, false)::app_private.member_scope; end if;
  select * into m from app_private.tenant_members where user_id = v_uid;
  if not found then return row(v_uid, null, true, true)::app_private.member_scope; end if;
  if m.active is not true or m.revoked_at is not null then
    return row(null, '{}'::text[], false, false)::app_private.member_scope;
  end if;
  if m.role = 'admin' then return row(m.tenant_id, null, true, true)::app_private.member_scope; end if;
  s.tenant  := m.tenant_id;
  s.clinics := coalesce((select array_agg(c.clinic_id order by c.clinic_id)
    from app_private.member_clinics c where c.user_id = v_uid), '{}'::text[]);
  s.records := coalesce(m.permissions->'patients_records' = 'true'::jsonb, false);
  s.finance := coalesce(m.permissions->'finance' = 'true'::jsonb, false);
  return s;
end $fn$;

-- Rows one clinic account may see, with the RAW payload. Plain SQL on purpose:
-- the planner inlines it, so a caller's date/id/txid filters use the existing
-- indexes. Only definer routines call it, with values from member_scope_v1, and
-- they must project the payload before returning it.
create function app_private.member_rows_v1(
  p_tenant uuid, p_clinics text[], p_records boolean, p_finance boolean)
returns setof public.sync_rows language sql stable as $fn$
  select s.* from public.sync_rows s
   where s.user_id = p_tenant and s.clinic_id = any(p_clinics)
     and (s.entity in ('patients','appointments','queue_patients')
       or (s.entity in ('records','prosthetics') and (p_records or p_finance))
       or (s.entity in ('expenses','debts') and p_finance))
     and s.id <> 'app.config' and s.id not like 'staff:%' and s.id not like 'stafflock:%'
  union all
  -- A patient of another clinic, shared by a row in an assigned clinic.
  select s.* from public.sync_rows s
   where s.user_id = p_tenant and s.entity = 'patients'
     and (s.clinic_id = any(p_clinics)) is not true
     and s.id <> 'app.config' and s.id not like 'staff:%' and s.id not like 'stafflock:%'
     and s.id in (select c.payload->>'patient_id' from public.sync_rows c
       where c.user_id = p_tenant and not c._deleted and c.clinic_id = any(p_clinics)
         and (c.entity in ('appointments','queue_patients')
           or (c.entity in ('records','prosthetics') and p_records)
           or (c.entity = 'debts' and p_finance)))
  union all
  select s.* from public.sync_rows s
   where s.user_id = p_tenant and s.entity = 'settings'
     and (s.id in ('app.config','cfg:s:centerName','cfg:s:setupStep','cfg:s:bookingSystem')
       or (s.id like 'cfg:l:clinics:%' and s.payload->'value'->>'v' = any(p_clinics)))
$fn$;

-- Same projection as project_member_payload, with the scope passed in.
create function app_private.project_payload_v1(
  p_entity text, p_id text, p_payload jsonb, v_cl text[], p_records boolean, p_finance boolean)
returns jsonb language plpgsql immutable security definer set search_path = '' as $fn$
declare v jsonb := coalesce(p_payload,'{}'::jsonb);
        v_installments jsonb;
begin
  if v_cl is null then return v; end if;
  if p_entity = 'settings' then
    if p_id = 'app.config' then
      -- Legacy aggregate settings remain a booking-only projection. Never
      -- return staff credentials, financial rates or clinical maps from it.
      return jsonb_build_object('id',p_id,'value',jsonb_build_object(
        'centerName',coalesce(v->'value'->>'centerName',''),
        'bookingSystem',case when v->'value'->>'bookingSystem'='queue' then 'queue' else 'traditional' end,
        'clinics',to_jsonb(v_cl),'setupStep',3));
    end if;
    return jsonb_build_object('id',p_id,'value',jsonb_build_object('v',v->'value'->'v'));
  end if;
  if p_entity = 'patients' and not p_records then
    select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into v from jsonb_each(v)
     where key = any(array['id','name','patient_name','phone','file_code','clinic','clinic_id','_hlc','_mod','_origin','_deleted']);
  elsif p_entity in ('records','prosthetics') and not p_records then
    -- Finance alone does not authorize diagnoses, medical notes, or tooth data.
    select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into v from jsonb_each(v)
     where key = any(array['id','patient_id','patient_name','name','clinic','clinic_id','date','type','amount','total','payment','incomeDate','isAnalysis','isPros','isDebt','isDebtPayment','debtId','doctorShare','clinicShare','labValue','_docAmount','_rateSnapshot','_hlc','_mod','_origin','_deleted']);
  elsif p_entity = 'debts' and not p_records then
    -- Debts contain copies of treatment reports and free-form clinical notes.
    -- Finance grants only scalar ledger/identity fields and a projected payment
    -- history. Never carry arbitrary JSON/data/audit containers through this gate,
    -- including objects smuggled under otherwise permitted scalar field names.
    if jsonb_typeof(v->'installments') = 'array' then
      select coalesce(jsonb_agg(p.payload order by e.ordinality),'[]'::jsonb)
        into v_installments
        from jsonb_array_elements(v->'installments') with ordinality e(item,ordinality)
        cross join lateral (
          select coalesce(jsonb_object_agg(k.key,k.value),'{}'::jsonb) as payload
            from jsonb_each(case when jsonb_typeof(e.item)='object' then e.item else '{}'::jsonb end) k
           where k.key = any(array['id','amount','docAmount','date','incomeDate','payment','recordId','createdAt','created_at','updatedAt','updated_at','createdBy','_hlc','_mod','_origin','_deleted'])
             and jsonb_typeof(k.value) in ('string','number','boolean','null')
        ) p
       where jsonb_typeof(e.item)='object';
    end if;
    select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into v from jsonb_each(v)
     where key = any(array['id','patient_id','patient_name','name','phone','phone2','file_code','clinic','clinic_id','date','type','status','amount','total','totalAmount','total_amount','paidAmount','paid_amount','remaining','labValue','labPaid','doctorEarned','payment','incomeDate','recordId','prostheticId','createdAt','created_at','updatedAt','updated_at','createdBy','_t','_hlc','_mod','_origin','_deleted'])
       and jsonb_typeof(value) in ('string','number','boolean','null');
    if v_installments is not null then v := v || jsonb_build_object('installments',v_installments); end if;
  end if;
  if p_entity in ('patients','records','prosthetics','appointments','queue_patients')
     and not p_finance then v := app_private.without_finance(v); end if;
  return v;
end
$fn$;

create or replace function app_private.project_member_payload(p_entity text,p_id text,p_payload jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $fn$
declare s app_private.member_scope := app_private.member_scope_v1();
begin
  return app_private.project_payload_v1(p_entity, p_id, p_payload, s.clinics, s.records, s.finance);
end $fn$;

-- Row check for callers that still test one row at a time. The trimmed key is
-- the indexed form of patient_id; the exact comparison keeps the rule. (A
-- patient whose id is blank is no longer matched; that only narrows access.)
create or replace function app_private.can_see_row(p_entity text,p_id text,p_clinic text,p_payload jsonb)
returns boolean language plpgsql stable security definer set search_path = '' as $fn$
declare v app_private.member_scope := app_private.member_scope_v1();
begin
  if v.tenant is null then return false; end if;
  if v.clinics is null then return true; end if; -- owner / internal admin
  if p_entity = 'settings' then
    return p_id in ('app.config','cfg:s:centerName','cfg:s:setupStep','cfg:s:bookingSystem')
        or (p_id like 'cfg:l:clinics:%' and p_payload->'value'->>'v' = any(v.clinics));
  end if;
  if p_id = 'app.config' or p_id like 'staff:%' or p_id like 'stafflock:%' then return false; end if;
  if p_entity not in ('patients','records','prosthetics','expenses','debts','appointments','queue_patients') then return false; end if;
  if p_entity in ('records','prosthetics') and not (v.records or v.finance) then return false; end if;
  if p_entity in ('expenses','debts') and not v.finance then return false; end if;
  if p_clinic is not null and p_clinic = any(v.clinics) then return true; end if;
  if p_entity = 'patients' then
    return exists(select 1 from public.sync_rows c
      where c.user_id = v.tenant and not c._deleted and c.clinic_id = any(v.clinics)
        and nullif(trim(c.payload->>'patient_id'), '') = nullif(trim(p_id), '')
        and c.payload->>'patient_id' = p_id
        and c.entity in ('appointments','queue_patients','records','prosthetics','debts')
        and (c.entity in ('appointments','queue_patients')
          or (c.entity in ('records','prosthetics') and v.records)
          or (c.entity = 'debts' and v.finance)));
  end if;
  return false;
end $fn$;

-- The two read views keep columns, owner, grants and barrier. The scalar
-- subqueries run once per statement instead of once per row.
create or replace view app_private.clinic_projection_v1 with (security_barrier = true) as
select s.user_id, s.entity, s.id,
       case when (select app_private.my_clinics()) is null then coalesce(s.payload,'{}'::jsonb)
            else app_private.project_payload_v1(s.entity, s.id, s.payload,
              (select app_private.my_clinics()),
              (select app_private.member_has_permission('patients_records')),
              (select app_private.member_has_permission('finance'))) end as payload,
       s.clinic_id, s._hlc, s._deleted, s._origin, s.server_seq, s.updated_at, s.txid
  from public.sync_rows s
 where s.user_id = (select app_private.my_tenant())
   and ((select app_private.my_clinics()) is null
     or case
       when s.entity = 'settings' then
         s.id in ('app.config','cfg:s:centerName','cfg:s:setupStep','cfg:s:bookingSystem')
         or (s.id like 'cfg:l:clinics:%' and s.payload->'value'->>'v' = any((select app_private.my_clinics())::text[]))
       when s.id = 'app.config' or s.id like 'staff:%' or s.id like 'stafflock:%' then false
       when s.entity in ('records','prosthetics') and not ((select app_private.member_has_permission('patients_records'))
         or (select app_private.member_has_permission('finance'))) then false
       when s.entity in ('expenses','debts') and not (select app_private.member_has_permission('finance')) then false
       when s.entity not in ('patients','records','prosthetics','expenses','debts','appointments','queue_patients') then false
       when s.clinic_id = any((select app_private.my_clinics())::text[]) then true
       when s.entity = 'patients' then s.id in (
         select c.payload->>'patient_id' from public.sync_rows c
          where c.user_id = (select app_private.my_tenant()) and not c._deleted
            and c.clinic_id = any((select app_private.my_clinics())::text[])
            and (c.entity in ('appointments','queue_patients')
              or (c.entity in ('records','prosthetics') and (select app_private.member_has_permission('patients_records')))
              or (c.entity = 'debts' and (select app_private.member_has_permission('finance')))))
       else false end)
;

create or replace view app_private.financial_sync_rows with (security_barrier = true) as
select s.user_id, s.entity, s.id, s.payload, s.clinic_id, s._hlc, s._deleted,
       s._origin, s.server_seq, s.updated_at, s.txid
  from public.sync_rows s
 where s.user_id = (select app_private.my_tenant())
   and (select app_private.member_has_permission('finance'))
   and ((select app_private.my_clinics()) is null
     or case
       when s.entity = 'settings' then
         s.id in ('app.config','cfg:s:centerName','cfg:s:setupStep','cfg:s:bookingSystem')
         or (s.id like 'cfg:l:clinics:%' and s.payload->'value'->>'v' = any((select app_private.my_clinics())::text[]))
       when s.id = 'app.config' or s.id like 'staff:%' or s.id like 'stafflock:%' then false
       when s.entity in ('records','prosthetics') and not ((select app_private.member_has_permission('patients_records'))
         or (select app_private.member_has_permission('finance'))) then false
       when s.entity in ('expenses','debts') and not (select app_private.member_has_permission('finance')) then false
       when s.entity not in ('patients','records','prosthetics','expenses','debts','appointments','queue_patients') then false
       when s.clinic_id = any((select app_private.my_clinics())::text[]) then true
       when s.entity = 'patients' then s.id in (
         select c.payload->>'patient_id' from public.sync_rows c
          where c.user_id = (select app_private.my_tenant()) and not c._deleted
            and c.clinic_id = any((select app_private.my_clinics())::text[])
            and (c.entity in ('appointments','queue_patients')
              or (c.entity in ('records','prosthetics') and (select app_private.member_has_permission('patients_records')))
              or (c.entity = 'debts' and (select app_private.member_has_permission('finance')))))
       else false end)
;

-- The projection runs inside a view the caller reads, so it needs EXECUTE; it only
-- transforms the JSON it is given. The other helpers are for definer routines.
revoke all on function app_private.member_scope_v1(),
  app_private.member_rows_v1(uuid,text[],boolean,boolean),
  app_private.project_payload_v1(text,text,jsonb,text[],boolean,boolean)
from public, anon, authenticated;
grant execute on function app_private.project_payload_v1(text,text,jsonb,text[],boolean,boolean)
  to authenticated, service_role;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f7_bootstrap_window(p_since date, p_phase integer DEFAULT 0, p_after_a text DEFAULT NULL::text, p_after_b text DEFAULT NULL::text, p_hw bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 1000, p_appt_since date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_scope   app_private.member_scope;
  v_tenant  uuid;
  v_clinics text[];
  v_lim     integer := least(greatest(coalesce(p_limit, 1000), 1), 2000);
  v_phase   integer := coalesce(p_phase, 0);
  v_since   text;
  v_hw      bigint;
  v_maxtx   bigint;
  v_maxseq  bigint;
  v_maxfc   bigint;
  v_filter  constant text :=
    ' and ($6 is null or (s.entity <> ''settings'' and s.clinic_id = any ($6))
            or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))';
  v_inner   text;
  v_ent     text;
  v_proj    text;
  v_rows    jsonb;
  v_more    boolean;
  v_last    jsonb;
  v_next    jsonb;
begin
  if auth.uid() is null then
    raise exception 'bootstrap_window: not authenticated' using errcode = '28000';
  end if;
  if p_since is null then
    raise exception 'bootstrap_window: p_since required' using errcode = '22023';
  end if;
  if v_phase < 0 or v_phase > 13 then
    raise exception 'bootstrap_window: bad phase %', v_phase using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'has_more', false, 'next', null,
                              'high_water', coalesce(p_hw, 0), 'max_file_seq', null);
  end if;
  v_scope := app_private.member_scope_v1();
  v_clinics := v_scope.clinics;

  v_hw := coalesce(p_hw, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  if p_hw is null and v_clinics is null then
    select s.txid, s.server_seq into v_maxtx, v_maxseq
      from public.sync_rows s where s.user_id = v_tenant
     order by s.txid desc, s.server_seq desc limit 1;
  elsif p_hw is null then
    select s.txid, s.server_seq into v_maxtx, v_maxseq
      from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s
     order by s.txid desc, s.server_seq desc
     limit 1;
  end if;

  if v_phase = 0 and p_after_a is null and p_after_b is null then
    if v_clinics is null then
      select max((substring(upper(btrim(coalesce(s.payload ->> 'file_code', ''))) from '([0-9]{1,9})'))::bigint)
        into v_maxfc
        from public.sync_rows s
       where s.user_id = v_tenant
         and s.entity = 'patients'
         and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") ~>~ '';
    else
      select max((substring(upper(btrim(coalesce(s.payload ->> 'file_code', ''))) from '([0-9]{1,9})'))::bigint)
        into v_maxfc
        from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s
       where s.entity = 'patients'
         and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") ~>~ '';
    end if;
  end if;

  v_since := to_char(case when v_phase = 6 then coalesce(p_appt_since, p_since) else p_since end,
                     'YYYY-MM-DD');

  if v_phase = 0 then
    -- T2 النظيف بلا تكرار: نجمع المعرّفات المؤهَّلة عبر UNION (فهرسياً) ثم keyset على id وحده.
    v_inner := format($q$
      with
      refs_raw as (
        select nullif(trim(r.payload ->> 'patient_id'), '')   as k_id,
               nullif(trim(r.payload ->> 'patient_name'), '') as k_nm,
               nullif(trim(r.payload ->> 'name'), '')         as k_n2
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'records' and not r._deleted
           and (r.payload ->> 'date') >= $2 collate "C"
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'prosthetics' and not r._deleted
           and (r.payload ->> 'date') >= $2 collate "C"
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'appointments' and not r._deleted
           and (r.payload ->> 'date') >= $7 collate "C"
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'debts' and not r._deleted
           and (r.payload ->> 'date') >= $2 collate "C"
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'debts' and not r._deleted
           and public.debt_is_open(r.payload)
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and not r._deleted
           and coalesce(r.payload ->> 'date', '') = ''
           and r.entity in ('records', 'prosthetics', 'appointments', 'debts')
      ),
      refs as materialized (
        select k_id, k_nm, k_n2 from refs_raw
      ),
      ref_ids as materialized (
        select distinct k_id as pid from refs where k_id is not null
      ),
      ref_names as materialized (
        select k_nm as pnm from refs where k_nm is not null
        union
        select k_n2 as pnm from refs where k_n2 is not null
      ),
      raw_ids as (
        select s.id
          from public.member_sync_rows s
         where s.user_id = $1 and s.entity = 'patients' and not s._deleted
           and s.updated_at >= now() - interval '30 days'
           and s.id > coalesce($4, '')
        union
        select s.id
          from public.member_sync_rows s
          join ref_ids ri on ri.pid = s.id
         where s.user_id = $1 and s.entity = 'patients' and not s._deleted
           and s.id > coalesce($4, '')
        union
        select s.id
          from public.member_sync_rows s
          join ref_names rn on rn.pnm = nullif(trim(s.payload ->> 'name'), '')
         where s.user_id = $1 and s.entity = 'patients' and not s._deleted
           and s.id > coalesce($4, '')
      )
      select s.*, ''::text as _ka, s.id as _kb
        from public.member_sync_rows s
       where s.user_id = $1 and s.entity = 'patients' and not s._deleted
         and s.id = any(array(select id from raw_ids order by id limit $5))
         %1$s
       order by s.id
       limit $5
    $q$, v_filter);
  elsif v_phase in (1, 2) then
    v_ent := (array['patients', 'settings', 'employees'])[v_phase + 1];
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = %L and not s._deleted
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_ent, v_filter);
  elsif v_phase between 3 and 8 then
    v_ent := (array['records', 'prosthetics', 'expenses', 'appointments', 'debts',
                    'queue_patients'])[v_phase - 2];
    v_inner := format(
      'select s.*, (s.payload ->> ''date'') as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = %L and not s._deleted
          and (s.payload ->> ''date'') >= $2 collate "C"
          and (((s.payload ->> ''date'') collate "C") > (coalesce($3, '''') collate "C")
               or (((s.payload ->> ''date'') collate "C") = (coalesce($3, '''') collate "C")
                   and s.id > coalesce($4, ''''))) %s
        order by (s.payload ->> ''date'') collate "C", s.id limit $5', v_ent, v_filter);
  elsif v_phase = 9 then
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = ''debts'' and not s._deleted
          and public.debt_is_open(s.payload)
          and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2 collate "C")
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_filter);
  elsif v_phase = 10 then
    v_inner :=
      'select l.*, d.id as _ka, l.id as _kb
         from public.member_sync_rows d
        cross join lateral (
          select s.* from public.member_sync_rows s
           where s.user_id = $1 and s.entity = ''records'' and not s._deleted
             and (s.payload ->> ''debtId'') = d.id
             and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2 collate "C")' || v_filter || '
        ) l
        where d.user_id = $1 and d.entity = ''debts'' and not d._deleted
          and public.debt_is_open(d.payload)
          and d.id >= coalesce($3, '''')
          and (d.id, l.id) > (coalesce($3, ''''), coalesce($4, ''''))
        order by d.id, l.id limit $5';
  elsif v_phase = 12 then
    v_inner := format(
      'select s.*, s.entity as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and not s._deleted
          and coalesce(s.payload ->> ''date'', '''') = ''''
          and s.entity in (''records'', ''prosthetics'', ''expenses'', ''appointments'',
                           ''debts'', ''queue_patients'')
          and (s.entity, s.id) > (coalesce($3, ''''), coalesce($4, '''')) %s
        order by s.entity, s.id limit $5', v_filter);
  elsif v_phase = 13 then
    -- مرحلة 13: بياناتُ xrays الوصفية الخفيفة (تجريد thumbnail_data المضمَّنة)
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = ''xrays'' and not s._deleted
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_filter);
  else
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = ''prosthetics'' and not s._deleted
          and s.id > coalesce($4, '''')
          and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2 collate "C")
          and s.id in (select d.payload ->> ''prostheticId'' from public.member_sync_rows d
                        where d.user_id = $1 and d.entity = ''debts'' and not d._deleted
                          and public.debt_is_open(d.payload)
                          and (d.payload ->> ''prostheticId'') is not null) %s
        order by s.id limit $5', v_filter);
  end if;

  -- The inner SQL contains only constant templates. User values stay in USING.
  -- Unrestricted owner/admin: the tenant's rows as stored. Clinic account: its
  -- visible rows with the raw payload; v_proj projects the returned page only.
  if v_clinics is null then
    v_inner := replace(v_inner, 'public.member_sync_rows',
      '(select user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin, server_seq, updated_at, txid
          from public.sync_rows where user_id = $1)');
  else
    v_inner := replace(replace(v_inner, v_filter, ''), 'public.member_sync_rows',
      'app_private.member_rows_v1($1, $6, $8, $9)');
  end if;

  if v_phase = 13 then
    v_proj := 'jsonb_set(to_jsonb(r) - ''_ka'' - ''_kb'' - ''_k_rn'', ''{payload}'', coalesce(r.payload, ''{}''::jsonb) - ''thumbnail_data'')';
  else
    v_proj := 'to_jsonb(r) - ''_ka'' - ''_kb'' - ''_k_rn''';
  end if;
  if v_clinics is not null then
    v_proj := 'jsonb_set(' || replace(v_proj, 'coalesce(r.payload, ''{}''::jsonb)', '''{}''::jsonb')
      || ', ''{payload}'', app_private.project_payload_v1(r.entity, r.id, r.payload, $6, $8, $9))';
  end if;

  execute format(
    'select coalesce(jsonb_agg((%3$s) order by r._k_rn)
                       filter (where r._k_rn <= %1$s), ''[]''::jsonb),
            count(*) > %1$s,
            (array_agg(jsonb_build_object(''a'', r._ka, ''b'', r._kb))
               filter (where r._k_rn = %1$s))[1]
       from (select q.*, row_number() over (order by q._ka, q._kb) as _k_rn
               from (%2$s) q) r', v_lim, v_inner, v_proj)
    into v_rows, v_more, v_last
    using v_tenant, v_since, p_after_a, p_after_b, v_lim + 1, v_clinics,
          to_char(coalesce(p_appt_since, p_since), 'YYYY-MM-DD'), v_scope.records, v_scope.finance;

  if v_more then
    v_next := jsonb_build_object('phase', v_phase, 'a', v_last -> 'a', 'b', v_last -> 'b');
  elsif v_phase < 13 then
    v_next := jsonb_build_object('phase', v_phase + 1, 'a', null, 'b', null);
  else
    v_next := null;
  end if;

  return jsonb_build_object('rows', v_rows, 'has_more', v_next is not null, 'next', v_next,
                            'high_water', v_hw, 'max_txid', v_maxtx, 'max_server_seq', v_maxseq,
                            'max_file_seq', v_maxfc);
end
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f5_pull_changes_v2(p_lower bigint DEFAULT 0, p_page_txid bigint DEFAULT NULL::bigint, p_page_seq bigint DEFAULT 0, p_upto bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_scope       app_private.member_scope;
  v_tenant      uuid;
  v_clinics     text[];
  v_safe        bigint;
  v_rows        jsonb;
  v_hor         bigint;
  v_horizon     bigint;
  v_seq_horizon bigint;
  v_lim         integer := least(greatest(coalesce(p_limit, 500), 1), 2000);
begin
  if auth.uid() is null then raise exception 'pull_changes: not authenticated'; end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'safe', coalesce(p_lower, 0), 'archive_horizon', 0,
                              'seq_horizon', 0);
  end if;
  v_scope := app_private.member_scope_v1();
  v_clinics := v_scope.clinics;
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);

  if v_clinics is null then
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin, server_seq, updated_at, txid
          from public.sync_rows
         where user_id = v_tenant
           and txid >= greatest(coalesce(p_lower, 0), p_page_txid) and txid < v_safe
           and (p_page_txid is null or (txid,server_seq) > (p_page_txid,coalesce(p_page_seq,0)))
         order by txid, server_seq limit v_lim
      ) t;
  else
    select coalesce(jsonb_agg(jsonb_set(to_jsonb(t), '{payload}',
             app_private.project_payload_v1(t.entity, t.id, t.payload, v_scope.clinics, v_scope.records, v_scope.finance))
             order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select * from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) m
         where m.txid >= greatest(coalesce(p_lower, 0), p_page_txid) and m.txid < v_safe
           and (p_page_txid is null or (m.txid, m.server_seq) > (p_page_txid, coalesce(p_page_seq, 0)))
         order by m.txid, m.server_seq
         limit v_lim
      ) t;
  end if;

  select max_archived_txid into v_hor from public.archive_horizon where user_id = v_tenant;

  select coalesce(min(cursor_txid), 0)
    into v_horizon
    from public.device_sync_state
   where user_id = v_tenant
     and last_seen_at > now() - interval '180 days';

  if v_horizon > 0 and v_clinics is null then
    select coalesce((
      select s.server_seq from public.sync_rows s
       where s.user_id = v_tenant and s.txid < v_horizon
       order by s.txid desc, s.server_seq desc limit 1
    ), 0) into v_seq_horizon;
  elsif v_horizon > 0 then
    select coalesce((
      select s.server_seq
        from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s
       where s.txid < v_horizon
       order by s.txid desc, s.server_seq desc
       limit 1
    ), 0) into v_seq_horizon;
  else
    v_seq_horizon := 0;
  end if;

  return jsonb_build_object(
    'rows',            v_rows,
    'safe',            v_safe,
    'archive_horizon', coalesce(v_hor, 0),
    'horizon',         v_horizon,
    'seq_horizon',     v_seq_horizon
  );
end
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f5_pull_changes(p_lower bigint DEFAULT 0, p_page_txid bigint DEFAULT NULL::bigint, p_page_seq bigint DEFAULT 0, p_upto bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_scope   app_private.member_scope;
  v_tenant  uuid;
  v_clinics text[];
  v_safe    bigint;
  v_rows    jsonb;
  v_hor     bigint;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'pull_changes: not authenticated'; END IF;
  v_tenant := app_private.my_tenant();
  IF v_tenant IS NULL THEN
    RETURN jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'safe', coalesce(p_lower, 0), 'archive_horizon', 0);
  END IF;
  v_scope := app_private.member_scope_v1();
  v_clinics := v_scope.clinics;
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  IF v_clinics IS NOT NULL THEN
  SELECT coalesce(jsonb_agg(jsonb_set(to_jsonb(t), '{payload}',
           app_private.project_payload_v1(t.entity, t.id, t.payload, v_scope.clinics, v_scope.records, v_scope.finance))
           ORDER BY t.txid, t.server_seq), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT * FROM app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) m
    WHERE m.txid >= p_lower AND m.txid < v_safe
      AND (p_page_txid IS NULL OR m.txid > p_page_txid
           OR (m.txid = p_page_txid AND m.server_seq > p_page_seq))
    ORDER BY m.txid, m.server_seq
    LIMIT least(coalesce(p_limit, 500), 2000)
  ) t;
  ELSE
  SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.txid, t.server_seq), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT * FROM public.sync_rows
    WHERE user_id = v_tenant AND txid >= p_lower AND txid < v_safe
      AND (p_page_txid IS NULL OR txid > p_page_txid
           OR (txid = p_page_txid AND server_seq > p_page_seq))
    ORDER BY txid, server_seq
    LIMIT least(coalesce(p_limit, 500), 2000)
  ) t;
  END IF;
  SELECT max_archived_txid INTO v_hor FROM public.archive_horizon WHERE user_id = v_tenant;
  RETURN jsonb_build_object('rows', v_rows, 'safe', v_safe,
                            'archive_horizon', coalesce(v_hor, 0),
    'horizon', coalesce((select min(cursor_txid) from public.device_sync_state
                          where user_id = v_tenant
                            and last_seen_at > now() - interval '30 days'), 0));
END $function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f1_pull_tail(p_count integer)
 RETURNS SETOF sync_rows
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_scope  app_private.member_scope := app_private.member_scope_v1();
  v_tenant uuid := v_scope.tenant;
  v_lim    integer := least(greatest(coalesce(p_count, 1000), 1), 2000);
begin
  if v_tenant is null then return; end if;
  if v_scope.clinics is null then
    return query select s.* from public.sync_rows s where s.user_id = v_tenant
      order by s.txid desc, s.server_seq desc limit v_lim;
    return;
  end if;
  return query
    select t.user_id, t.entity, t.id,
           app_private.project_payload_v1(t.entity, t.id, t.payload, v_scope.clinics, v_scope.records, v_scope.finance),
           t.clinic_id, t._hlc, t._deleted, t._origin, t.server_seq, t.updated_at, t.txid
      from (select * from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) m
             order by m.txid desc, m.server_seq desc limit v_lim) t
     order by t.txid desc, t.server_seq desc;
end
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f3_list_active_patients(p_months integer DEFAULT 6, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 200)
 RETURNS SETOF sync_rows
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_scope  app_private.member_scope := app_private.member_scope_v1();
  v_tenant uuid := v_scope.tenant;
begin
  if v_tenant is null then return; end if;
  if v_scope.clinics is null then
    return query
  with cfg as (
    select
      least(greatest(coalesce(p_months, 6), 1), 36) as months,
      least(greatest(coalesce(p_limit, 200), 1), 500) as lim
  ),
  cut as (
    select to_char(current_date - make_interval(months => (select months from cfg)),
                   'YYYY-MM-DD') as cutoff,
           (select lim from cfg) as lim
  ),
  -- المفاتيح النشطة: patient_id من سجلات/تركيبات حديثة، والاسم احتياطاً.
  active_keys as (
    select distinct nullif(trim(s.payload->>'patient_id'), '') as key,
                    nullif(trim(s.payload->>'patient_name'), '') as nm
      from public.sync_rows s, cut
     where s.user_id = v_tenant
       and s.entity in ('records', 'prosthetics')
       and s._deleted = false
       and (s.payload->>'date') >= cut.cutoff
  )
  select p.* from public.sync_rows p
   where p.user_id = v_tenant
     and p.entity = 'patients'
     and p._deleted = false
     and (p_after_id is null or p.id > p_after_id)
     and (
       p.id in (select key from active_keys where key is not null)
       or nullif(trim(p.payload->>'name'), '') in
          (select nm from active_keys where nm is not null)
     )
   order by p.id
   limit (select lim from cut);
    return;
  end if;
  return query
  with cfg as (
    select
      least(greatest(coalesce(p_months, 6), 1), 36) as months,
      least(greatest(coalesce(p_limit, 200), 1), 500) as lim
  ),
  cut as (
    select to_char(current_date - make_interval(months => (select months from cfg)),
                   'YYYY-MM-DD') as cutoff,
           (select lim from cfg) as lim
  ),
  -- المفاتيح النشطة: patient_id من سجلات/تركيبات حديثة، والاسم احتياطاً.
  active_keys as (
    select distinct nullif(trim(s.payload->>'patient_id'), '') as key,
                    nullif(trim(s.payload->>'patient_name'), '') as nm
      from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s, cut
     where s.user_id = v_tenant
       and s.entity in ('records', 'prosthetics')
       and s._deleted = false
       and (s.payload->>'date') >= cut.cutoff
  )
  select p.user_id, p.entity, p.id,
         app_private.project_payload_v1(p.entity, p.id, p.payload, v_scope.clinics, v_scope.records, v_scope.finance),
         p.clinic_id, p._hlc, p._deleted, p._origin, p.server_seq, p.updated_at, p.txid
    from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) p
   where p.user_id = v_tenant
     and p.entity = 'patients'
     and p._deleted = false
     and (p_after_id is null or p.id > p_after_id)
     and (
       p.id in (select key from active_keys where key is not null)
       or nullif(trim(p.payload->>'name'), '') in
          (select nm from active_keys where nm is not null)
     )
   order by p.id
   limit (select lim from cut);
end
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f0_server_high_water()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_scope   app_private.member_scope;
  v_tenant  uuid;
  v_clinics text[];
  v_tx bigint;
  v_sq bigint;
begin
  if auth.uid() is null then
    raise exception 'server_high_water: not authenticated' using errcode = '28000';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'max_txid', null,
                              'max_server_seq', null, 'safe', 0);
  end if;
  v_scope := app_private.member_scope_v1();
  v_clinics := v_scope.clinics;
  if v_clinics is null then
    select s.txid, s.server_seq into v_tx, v_sq
      from public.sync_rows s where s.user_id = v_tenant
     order by s.txid desc, s.server_seq desc limit 1;
  else
    select s.txid, s.server_seq into v_tx, v_sq
      from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s
     order by s.txid desc, s.server_seq desc limit 1;
  end if;
  return jsonb_build_object('max_txid', v_tx, 'max_server_seq', v_sq,
                            'safe', pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
end
$function$;

CREATE OR REPLACE FUNCTION app_private.fetch_date_page_keys(p_entity text, p_from text, p_to text, p_after_date text, p_after_id text, p_limit integer, p_include_deleted boolean, p_to_inclusive boolean DEFAULT false, p_prefix text DEFAULT NULL::text, p_match_prefix boolean DEFAULT false, p_nonempty_date boolean DEFAULT true, p_force_visibility boolean DEFAULT true)
 RETURNS TABLE(row_user_id uuid, row_entity text, row_id text, row_date text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET enable_sort TO 'off'
AS $function$
DECLARE
  v_scope   app_private.member_scope;
  v_tenant uuid := app_private.my_tenant();
  v_clinics text[];
  v_limit integer := least(coalesce(p_limit, 20001), 20001);
  v_sql text;
BEGIN
  -- Preserve the legacy month RPC's negative-LIMIT error, including no-session calls.
  IF v_limit < 0 THEN
    RAISE EXCEPTION 'LIMIT must not be negative' USING ERRCODE = '2201W';
  END IF;
  IF v_tenant IS NULL OR v_limit = 0 THEN
    RETURN;
  END IF;
  v_scope := app_private.member_scope_v1();
  v_clinics := v_scope.clinics;

  -- Only fixed SQL fragments are concatenated. Caller values are bound with USING.
  -- EXECUTE replans each bounded page, avoiding a generic plan that cannot resolve
  -- optional bounds and chooses a whole-tenant scan after repeated calls.
  v_sql := 'SELECT s.user_id, s.entity, s.id, s.payload->>''date''
              FROM public.member_sync_rows s
             WHERE s.user_id = $1 AND s.entity = $2
               AND s.payload->>''date'' IS NOT NULL';
  IF NOT coalesce(p_include_deleted, true) THEN
    v_sql := v_sql || ' AND NOT s._deleted';
  END IF;
  IF coalesce(p_nonempty_date, true) THEN
    v_sql := v_sql || ' AND s.payload->>''date'' <> ''''';
  END IF;
  IF p_from IS NOT NULL THEN
    v_sql := v_sql || ' AND s.payload->>''date'' >= $3';
  END IF;
  IF p_to IS NOT NULL THEN
    v_sql := v_sql || CASE WHEN coalesce(p_to_inclusive, false)
      THEN ' AND s.payload->>''date'' <= $4'
      ELSE ' AND s.payload->>''date'' < $4' END;
  END IF;
  IF p_after_date IS NOT NULL THEN
    v_sql := v_sql || ' AND (s.payload->>''date'', s.id) > ($5, $6)';
  END IF;
  IF coalesce(p_match_prefix, false) THEN
    v_sql := v_sql || ' AND s.payload->>''date'' LIKE $8 || ''%''';
  END IF;
  -- Owner/admin read the tenant's rows. A clinic account reads its visible rows.
  IF v_clinics IS NULL THEN
    v_sql := replace(v_sql, 'public.member_sync_rows', 'public.sync_rows');
  ELSE
    v_sql := replace(v_sql, 'public.member_sync_rows',
      'app_private.member_rows_v1($1, $9, $10, $11)');
  END IF;
  v_sql := v_sql || ' ORDER BY s.payload->>''date'', s.id LIMIT $7';
  RETURN QUERY EXECUTE v_sql
    USING v_tenant, p_entity, p_from, p_to, p_after_date,
          coalesce(p_after_id, ''), v_limit, p_prefix,
          v_clinics, v_scope.records, v_scope.finance;
END
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f6_fetch_patient_history_v2(p_key text, p_name text, p_after_txid bigint DEFAULT NULL::bigint, p_after_entity text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_scope   app_private.member_scope;
  v_tenant  uuid;
  v_clinics text[];
  v_lim     integer := least(greatest(coalesce(p_limit, 1000), 1), 2000);
  v_key     text := nullif(trim(coalesce(p_key, '')), '');
  v_nm      text := nullif(trim(coalesce(p_name, '')), '');
  v_ae      text := coalesce(p_after_entity, '');
  v_ai      text := coalesce(p_after_id, '');
  v_rows    jsonb;
  v_more    boolean;
  v_next    jsonb;
begin
  if auth.uid() is null then
    raise exception 'fetch_patient_history_v2: not authenticated' using errcode = '28000';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'has_more', false, 'next', null);
  end if;
  if v_key is null and v_nm is null then
    return jsonb_build_object('rows', '[]'::jsonb, 'has_more', false, 'next', null);
  end if;
  v_scope := app_private.member_scope_v1();
  v_clinics := v_scope.clinics;

  -- Owner-only, exact registry key. Select index keys before reading JSON.
  -- Include deletion markers so an outdated device cannot revive a visit.
  if v_key is not null and v_nm is null
     and v_tenant = auth.uid() and v_clinics is null then
    with candidates as (
      select s.txid, s.entity, s.id
        from public.sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients' and s.id = v_key
         and (p_after_txid is null or
              (s.txid,s.entity,s.id) > (p_after_txid,v_ae,v_ai))
      union all
      select x.txid, x.entity, x.id
        from unnest(array['records','prosthetics','debts','appointments',
                          'xrays','queue_patients']) e(ent)
        cross join lateral (
          select s.txid, s.entity, s.id from public.sync_rows s
           where s.user_id = v_tenant and s.entity = e.ent
             and nullif(trim(s.payload->>'patient_id'), '') = v_key
             and (p_after_txid is null or
                  (s.txid,s.entity,s.id) > (p_after_txid,v_ae,v_ai))
           order by s.txid,s.id limit v_lim + 1
        ) x
    ), page as materialized (
      select c.txid,c.entity,c.id,
             row_number() over (order by c.txid,c.entity,c.id) as rn
        from candidates c order by c.txid,c.entity,c.id limit v_lim + 1
    )
    select coalesce(jsonb_agg(to_jsonb(r) order by p.rn)
                    filter (where p.rn <= v_lim), '[]'::jsonb),
           count(*) > v_lim,
           (array_agg(jsonb_build_object('txid',p.txid,'entity',p.entity,'id',p.id))
              filter (where p.rn = v_lim))[1]
      into v_rows,v_more,v_next
      from page p cross join lateral (
        select s.user_id,s.entity,s.id,coalesce(s.payload,'{}'::jsonb) payload,
               s.clinic_id,s._hlc,s._deleted,s._origin,s.server_seq,s.updated_at,s.txid
          from public.sync_rows s
         where s.user_id = v_tenant and s.entity = p.entity and s.id = p.id
         offset 0
      ) r;
    return jsonb_build_object('rows',v_rows,'has_more',v_more,
                              'next',case when v_more then v_next else null end);
  end if;

  -- M4: كلُّ OR مفصولٌ إلى فروع UNION ALL **مفصولةِ المجموعات** (لا تكرار): كلُّ فرعٍ يطابق فهرسه
  -- الجزئيّ ويتوقّف عند LIMIT بترتيب (txid, id). الفرعُ الثاني يستثني ما طابقه الأوّل
  -- (`v_key is null or … is distinct from v_key`) فلا صفَّ يظهر مرّتين؛ وranked يحذف أيَّ تكرارٍ
  -- متبقٍّ بـ (entity, id) احتياطاً (dedupe by id).
  if v_clinics is null then
  with page as (
    (select s.*
        from public.sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients'
         and s.id = v_key
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    (select s.*
        from public.sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients'
         and (v_key is null or s.id <> v_key)
         and nullif(trim(s.payload ->> 'name'), '') = v_nm
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from public.sync_rows s
        where s.user_id = v_tenant
          and s.entity = e.ent
          and nullif(trim(s.payload ->> 'patient_id'), '') = v_key
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from public.sync_rows s
        where s.user_id = v_tenant
          and s.entity = e.ent
          and nullif(trim(s.payload ->> 'patient_name'), '') = v_nm
          and (v_key is null
               or nullif(trim(s.payload ->> 'patient_id'), '') is distinct from v_key)
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
  ),
  dedup as (
    select distinct on (p.entity, p.id) p.* from page p
     order by p.entity, p.id
  ),
  ranked as (
    select p.*, row_number() over (order by p.txid, p.entity, p.id) as _k_rn
      from dedup p
  )
  select coalesce(jsonb_agg(to_jsonb(r) - '_k_rn' order by r._k_rn)
                    filter (where r._k_rn <= v_lim), '[]'::jsonb),
         count(*) > v_lim,
         (array_agg(jsonb_build_object('txid', r.txid, 'entity', r.entity, 'id', r.id))
            filter (where r._k_rn = v_lim))[1]
    into v_rows, v_more, v_next
    from ranked r
   where r._k_rn <= v_lim + 1;
  else
  with page as (
    (select s.*
        from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s
       where s.user_id = v_tenant and s.entity = 'patients'
         and s.id = v_key
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    (select s.*
        from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s
       where s.user_id = v_tenant and s.entity = 'patients'
         and (v_key is null or s.id <> v_key)
         and nullif(trim(s.payload ->> 'name'), '') = v_nm
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s
        where s.user_id = v_tenant
          and s.entity = e.ent
          and nullif(trim(s.payload ->> 'patient_id'), '') = v_key
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s
        where s.user_id = v_tenant
          and s.entity = e.ent
          and nullif(trim(s.payload ->> 'patient_name'), '') = v_nm
          and (v_key is null
               or nullif(trim(s.payload ->> 'patient_id'), '') is distinct from v_key)
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
  ),
  dedup as (
    select distinct on (p.entity, p.id) p.* from page p
     order by p.entity, p.id
  ),
  ranked as (
    select p.*, row_number() over (order by p.txid, p.entity, p.id) as _k_rn
      from dedup p
  )
  select coalesce(jsonb_agg(jsonb_set(to_jsonb(r) - '_k_rn', '{payload}',
                      app_private.project_payload_v1(r.entity, r.id, r.payload, v_scope.clinics, v_scope.records, v_scope.finance))
                    order by r._k_rn)
                    filter (where r._k_rn <= v_lim), '[]'::jsonb),
         count(*) > v_lim,
         (array_agg(jsonb_build_object('txid', r.txid, 'entity', r.entity, 'id', r.id))
            filter (where r._k_rn = v_lim))[1]
    into v_rows, v_more, v_next
    from ranked r
   where r._k_rn <= v_lim + 1;
  end if;

  return jsonb_build_object('rows', v_rows, 'has_more', v_more,
                            'next', case when v_more then v_next else null end);
end
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f2_fetch_patient_history(p_key text, p_name text)
 RETURNS SETOF sync_rows
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_scope  app_private.member_scope := app_private.member_scope_v1();
  v_tenant uuid := v_scope.tenant;
begin
  if v_tenant is null then return; end if;
  if v_scope.clinics is null then
    return query
  with k as (
    select nullif(trim(coalesce(p_key, '')), '') as key,
           nullif(trim(coalesce(p_name, '')), '') as nm
  )
  select s.* from public.sync_rows s, k
   where (k.key is not null or k.nm is not null)
     and s.user_id = v_tenant
     and s.entity in ('patients', 'records', 'prosthetics', 'debts',
                      'appointments', 'xrays', 'queue_patients')
     and ((s.entity = 'patients'
           and (s.id = k.key or nullif(trim(s.payload->>'name'), '') = k.nm))
          or (s.entity <> 'patients'
           and (nullif(trim(s.payload->>'patient_id'), '') = k.key
                or nullif(trim(s.payload->>'patient_name'), '') = k.nm)))
   order by s.txid desc
   limit 2000;
    return;
  end if;
  return query
  select t.user_id, t.entity, t.id,
         app_private.project_payload_v1(t.entity, t.id, t.payload, v_scope.clinics, v_scope.records, v_scope.finance),
         t.clinic_id, t._hlc, t._deleted, t._origin, t.server_seq, t.updated_at, t.txid
    from (
  with k as (
    select nullif(trim(coalesce(p_key, '')), '') as key,
           nullif(trim(coalesce(p_name, '')), '') as nm
  )
  select s.* from app_private.member_rows_v1(v_tenant, v_scope.clinics, v_scope.records, v_scope.finance) s, k
   where (k.key is not null or k.nm is not null)
     and s.user_id = v_tenant
     and s.entity in ('patients', 'records', 'prosthetics', 'debts',
                      'appointments', 'xrays', 'queue_patients')
     and ((s.entity = 'patients'
           and (s.id = k.key or nullif(trim(s.payload->>'name'), '') = k.nm))
          or (s.entity <> 'patients'
           and (nullif(trim(s.payload->>'patient_id'), '') = k.key
                or nullif(trim(s.payload->>'patient_name'), '') = k.nm)))
   order by s.txid desc
   limit 2000
    ) t order by t.txid desc;
end
$function$;

CREATE OR REPLACE FUNCTION app_private.visible_directory_v5(p_clinic text)
 RETURNS TABLE(patient_key text, display_name text, file_code text, clinic_ids text[], last_activity text, registered boolean, norm_name text, phone_norm text)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare v_scope app_private.member_scope := app_private.member_scope_v1();
begin
  return query
  with activity as (
    select app_private.patient_key_of(s.entity,s.id,s.payload) k, s.clinic_id,
      coalesce(left(s.payload->>'date',10),'') dt,
      coalesce(nullif(btrim(s.payload->>'patient_name'),''),btrim(s.payload->>'name')) nm
    from public.sync_rows s where s.user_id=v_scope.tenant
       and not s._deleted and s.clinic_id=any(v_scope.clinics)
       and (p_clinic is null or p_clinic=s.clinic_id)
       and (s.entity in ('appointments','queue_patients','patients')
         or (v_scope.records and s.entity in ('records','prosthetics'))
         or (v_scope.finance and s.entity='debts'))
  ), grouped as (
    select k, array_agg(distinct clinic_id order by clinic_id) ids,max(dt) dt,
      max(nm) visible_name
    from activity where k is not null group by k
  ), projected as (
    select g.*,p.id,coalesce(nullif(btrim(p.payload->>'name'),''),g.visible_name) nm,
      coalesce(p.payload->>'file_code','') fc, p.payload->>'phone' ph
    from grouped g left join app_private.member_rows_v1(v_scope.tenant, v_scope.clinics, v_scope.records, v_scope.finance) p
      on p.entity='patients' and p.id=g.k and not p._deleted and g.k not like 'n:%'
  )
  select x.k,x.nm,x.fc,x.ids,x.dt,x.id is not null,public.norm_name(x.nm),public.norm_phone(x.ph)
    from projected x where nullif(btrim(x.nm),'') is not null;
end
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f3_get_clinic_booking_inbox_v2(p_before_seq bigint DEFAULT NULL::bigint, p_after_seq bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  lim integer := greatest(1, least(coalesce(p_limit,30),100));
  uid uuid := auth.uid();
  v_scope app_private.member_scope;
  result jsonb;
  unread_count bigint;
begin
  if uid is null then return jsonb_build_object('error','not_authenticated'); end if;
  if not exists(select 1 from app_private.tenant_members where user_id=uid and role='clinic' and active and revoked_at is null) then
    return jsonb_build_object('error','membership_revoked'); end if;
  v_scope := app_private.member_scope_v1();
  -- booking_event_access as one set condition: the event and the booking must
  -- both be in a currently assigned clinic, and the booking must still exist.
  select coalesce(jsonb_agg(x.j order by x.event_seq desc),'[]') into result from (
    select v.event_seq,
           app_private.booking_event_status_json(v.e, uid)
           || jsonb_build_object(
                'my_delivered_at', v.delivered_at, 'my_read_at', v.read_at,
                'booking', app_private.project_payload_v1((v.e).entity, (v.e).booking_id, v.payload,
                  v_scope.clinics, v_scope.records, v_scope.finance)) as j
      from (select e.event_seq, e, r.delivered_at, r.read_at, s.payload
              from app_private.booking_event_recipients r
              join app_private.booking_events e on e.event_id = r.event_id
              join public.sync_rows s on s.user_id = v_scope.tenant and s.entity = e.entity
                and s.id = e.booking_id and not s._deleted and s.clinic_id = any(v_scope.clinics)
             where r.user_id = uid and e.tenant_id = v_scope.tenant and uid = any(e.recipient_ids)
               and e.clinic_id = any(v_scope.clinics)
               and (p_before_seq is null or e.event_seq < p_before_seq)
               and (p_after_seq  is null or e.event_seq > p_after_seq)
             order by e.event_seq desc
             limit lim) v) x;
  select count(*) into unread_count
    from app_private.booking_event_recipients r
    join app_private.booking_events e on e.event_id = r.event_id
    join public.sync_rows s on s.user_id = v_scope.tenant and s.entity = e.entity
      and s.id = e.booking_id and not s._deleted and s.clinic_id = any(v_scope.clinics)
   where r.user_id = uid and r.read_at is null
     and e.tenant_id = v_scope.tenant and uid = any(e.recipient_ids)
     and e.clinic_id = any(v_scope.clinics);
  return jsonb_build_object('events', result, 'unread', unread_count);
end;
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f2_get_owner_booking_alerts_v2(p_entity text, p_booking_ids text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare result jsonb;
begin
  if auth.uid() is null or exists(select 1 from app_private.tenant_members where user_id=auth.uid()) then
    return jsonb_build_object('error','forbidden_not_owner'); end if;
  if p_entity not in ('appointments','queue_patients') or cardinality(p_booking_ids)>500 then
    return jsonb_build_object('error','invalid_request'); end if;
  select coalesce(jsonb_agg(
           st.j
           || jsonb_build_object(
                'status', case when h.any_read then 'read' when h.any_delivered then 'delivered'
                               else st.j->>'status' end,
                'sticky_from_previous', (h.any_read or h.any_delivered)
                      and (st.j->>'status') in ('sent','delivered'),
                'history_recipients', h.per_account)),'[]'::jsonb)
    into result
    from (select distinct on (e.booking_id) e as l from app_private.booking_events e
           where e.tenant_id=auth.uid() and e.entity=p_entity and e.booking_id=any(p_booking_ids)
           order by e.booking_id, e.event_seq desc) latest
    cross join lateral (select app_private.booking_event_status_json(latest.l) as j offset 0) st
    cross join lateral (
      select coalesce(bool_or(r.read_at is not null),false) any_read,
             coalesce(bool_or(r.delivered_at is not null),false) any_delivered,
             coalesce(jsonb_agg(jsonb_build_object('user_id',r.user_id,'event_id',r.event_id,
               'delivered_at',r.delivered_at,'read_at',r.read_at) order by r.created_at),'[]'::jsonb) per_account
        from app_private.booking_events p
        join app_private.booking_event_recipients r on r.event_id=p.event_id
       where p.tenant_id=(latest.l).tenant_id and p.entity=(latest.l).entity and p.booking_id=(latest.l).booking_id) h;
  return jsonb_build_object('events', result);
end $function$;

-- The views span 64 partitions, so their estimated cost can trigger JIT, which
-- then spends seconds compiling a query that runs in milliseconds.
do $jit$
declare f text;
begin
  foreach f in array array[
    'app_private.fetch_date_page_keys(text,text,text,text,text,integer,boolean,boolean,text,boolean,boolean,boolean)',
    'app_private.visible_directory_v5(text)',
    'clinic_rpc_v5.f0_account_config_probe()',
    'clinic_rpc_v5.f0_find_duplicate_phones()',
    'clinic_rpc_v5.f0_hot_window_watermark()',
    'clinic_rpc_v5.f0_server_high_water()',
    'clinic_rpc_v5.f1_pull_tail(integer)',
    'clinic_rpc_v5.f1_search_patients_by_file_code(text)',
    'clinic_rpc_v5.f1_search_patients_by_name(text)',
    'clinic_rpc_v5.f1_search_patients_by_phone(text)',
    'clinic_rpc_v5.f2_clinic_registry_match(text,text)',
    'clinic_rpc_v5.f2_compute_money_month(text,numeric)',
    'clinic_rpc_v5.f2_fetch_patient_history(text,integer)',
    'clinic_rpc_v5.f2_fetch_patient_history(text,text)',
    'clinic_rpc_v5.f2_get_monthly_summary(text,integer)',
    'clinic_rpc_v5.f2_get_owner_booking_alerts_v2(text,text[])',
    'clinic_rpc_v5.f2_month_fingerprints(text,text)',
    'clinic_rpc_v5.f3_fetch_entity_month(text,text,integer)',
    'clinic_rpc_v5.f3_get_clinic_booking_inbox_v2(bigint,bigint,integer)',
    'clinic_rpc_v5.f3_list_active_patients(integer,text,integer)',
    'clinic_rpc_v5.f4_list_patients_page(text,text,text,integer)',
    'clinic_rpc_v5.f4_pull_hot_window(integer,text,text,integer)',
    'clinic_rpc_v5.f4_search_patients_paged(text,text,text,integer)',
    'clinic_rpc_v5.f5_pull_changes(bigint,bigint,bigint,bigint,integer)',
    'clinic_rpc_v5.f5_pull_changes_v2(bigint,bigint,bigint,bigint,integer)',
    'clinic_rpc_v5.f5_search_patients_v2(text,integer,text,text,integer)',
    'clinic_rpc_v5.f6_fetch_entity_range(text,text,text,text,text,integer)',
    'clinic_rpc_v5.f6_fetch_patient_history_v2(text,text,bigint,text,text,integer)',
    'clinic_rpc_v5.f6_search_patients_page(text,text,integer,text,text,integer)',
    'clinic_rpc_v5.f7_bootstrap_window(date,integer,text,text,bigint,integer,date)',
    'clinic_rpc_v5.f7_fetch_entity_range_v2(text,text,text,text,text,integer,boolean)',
    'clinic_rpc_v5.f8_search_debts(text,text,text,text,text,text,text,integer)'
  ] loop
    execute format('alter function %s set jit to off', f::regprocedure);
  end loop;
end $jit$;
notify pgrst, 'reload schema';
