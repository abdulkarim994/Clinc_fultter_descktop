-- Additive, opt-in sparse pull. Legacy pull and bootstrap contracts stay intact.
-- A control cursor covers only allowlisted split configuration leaves/items. A patient cursor covers only
-- the exact registered patient and exact-clinic linked child rows (including
-- tombstones). Neither cursor is a whole-account replication/compaction horizon.
-- Do NOT publish as a device_sync_state cursor. Clients must separately reconcile
-- legacy name-only links and access changes before enabling sparse mode.
-- Bounded settings only: no canonical app.config blob, patient maps,
-- treatment-plan rows, images, payroll, or arbitrary nested values.
begin;
set local lock_timeout='3s';
create or replace function app_private.sparse_control_setting_allowed(
  p_id text, p_payload jsonb, p_deleted boolean
) returns boolean
language plpgsql immutable security invoker set search_path = ''
as $allowed$
declare
  v jsonb := p_payload->'value';
  x jsonb := v->'v';
  slug text;
  k text;
begin
  if p_id is null or octet_length(p_id) > 768
     or jsonb_typeof(p_payload) is distinct from 'object'
     or octet_length(p_payload::text) > 4096
     or p_payload - array['id','value','clinic_id','_hlc','_origin','_mod','_deleted'] <> '{}'::jsonb
     or (p_payload ? 'id' and p_payload->>'id' is distinct from p_id)
  then return false; end if;
  -- Wire metadata must be scalar (no covert patient maps).
  foreach k in array array['id','clinic_id','_hlc','_origin','_mod','_deleted'] loop
    if p_payload ? k and jsonb_typeof(p_payload->k) not in ('string','number','boolean','null')
    then return false; end if;
  end loop;
  if p_id like 'cfg:l:clinics:%' then
    slug := substr(p_id, length('cfg:l:clinics:')+1);
    if slug = '' or position(':' in slug) > 0 or position('.' in slug) > 0
    then return false; end if;
    if p_deleted and (v is null or v = 'null'::jsonb) then return true; end if;
    if jsonb_typeof(v) is distinct from 'object' or v - array['v','o'] <> '{}'::jsonb
       or not (v ? 'v')
       or (v ? 'o' and jsonb_typeof(v->'o') is distinct from 'number')
    then return false; end if;
    if slug = '__empty__' then return x = 'null'::jsonb; end if;
    return coalesce(jsonb_typeof(x) = 'string'
      and btrim(v->>'v') <> '' and octet_length(v->>'v') <= 512
      and slug = replace(replace(replace(v->>'v','~','~0'),'.','~1'),':','~2'), false);
  end if;
  if p_id not in ('cfg:s:centerName','cfg:s:bookingSystem','cfg:s:setupStep',
    'cfg:s:setupRateChoicePending','cfg:s:setupLabsPending','cfg:s:setupLogoPending',
    'cfg:s:setupCurrencyPending','cfg:s:currency','cfg:s:autoSync') then return false; end if;
  if p_deleted and (v is null or v = 'null'::jsonb) then return true; end if;
  if jsonb_typeof(v) is distinct from 'object' or v - 'v' <> '{}'::jsonb or not (v ? 'v')
  then return false; end if;
  if p_id = 'cfg:s:centerName' then
    return coalesce(jsonb_typeof(x) = 'string' and octet_length(v->>'v') <= 512,false);
  elsif p_id = 'cfg:s:bookingSystem' then
    return coalesce(jsonb_typeof(x) = 'string' and v->>'v' in ('traditional','queue'),false);
  elsif p_id = 'cfg:s:setupStep' then
    return coalesce(jsonb_typeof(x) = 'number' and v->>'v' in ('0','1','2','3'),false);
  elsif p_id = 'cfg:s:currency' then
    return coalesce(jsonb_typeof(x) = 'string' and octet_length(v->>'v') <= 64,false);
  else
    return jsonb_typeof(x) = 'boolean';
  end if;
end;
$allowed$;
revoke all on function app_private.sparse_control_setting_allowed(text,jsonb,boolean) from public,anon;
grant execute on function app_private.sparse_control_setting_allowed(text,jsonb,boolean) to authenticated;

create or replace function public.pull_sparse_scope_v1(
  p_lower bigint default 0,
  p_page_txid bigint default null,
  p_page_seq bigint default 0,
  p_upto bigint default null,
  p_limit integer default 500,
  p_patient_id text default null,
  p_clinic_id text default null
) returns jsonb
language plpgsql stable security invoker
set search_path = ''
as $function$
declare
  v_tenant uuid;
  v_now bigint := pg_catalog.pg_snapshot_xmin(pg_catalog.pg_current_snapshot())::text::bigint;
  v_safe bigint := coalesce(p_upto, v_now);
  v_rows jsonb;
  v_split_clinics jsonb;
  v_expected_clinics jsonb;
  v_limit integer := least(greatest(coalesce(p_limit, 500), 1), 500);
begin
  if auth.uid() is null then
    raise exception 'sparse pull: not authenticated' using errcode = '28000';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error','membership_revoked','rows','[]'::jsonb,'safe',0);
  end if;
  if (p_patient_id is null) <> (p_clinic_id is null)
     or (p_patient_id is not null and (btrim(p_patient_id) = '' or btrim(p_clinic_id) = ''
         or btrim(p_patient_id) <> p_patient_id or btrim(p_clinic_id) <> p_clinic_id))
     or p_lower is null or p_lower < 0 or v_safe < p_lower or v_safe > v_now
     or p_page_seq is null or p_page_seq < 0
     or (p_page_txid is not null and (p_page_txid < p_lower or p_page_txid >= v_safe))
  then
    raise exception 'sparse pull: invalid scope or position' using errcode = '22023';
  end if;

  -- member_sync_rows projects sensitive payload fields and checks current
  -- tenant, clinic and section permissions before any client receives a row.
  if p_patient_id is null then
    -- This experimental transport must never make the absence of staff rows
    -- mean full individual access. Do not send staff password hashes, and
    -- do not enable the mode for restricted membership/legacy-only setup.
    if app_private.my_clinics() is not null or exists (
      select 1 from public.member_sync_rows s
       where s.user_id = v_tenant and not s._deleted
         and (s.entity = 'staff' or (s.entity = 'settings' and (
           s.id like 'staff:%' or (s.id = 'app.config'
             and coalesce(s.payload->'value'->'staff','null'::jsonb)
                 not in ('null'::jsonb,'{}'::jsonb,'[]'::jsonb,'false'::jsonb)))))
    ) then
      return jsonb_build_object('error','sparse_control_unsupported','rows','[]'::jsonb,'safe',0);
    end if;

    -- Do not silently discard malformed rows from the allowed control set:
    -- that could turn a pending setup flag or clinic into an absence.
    if exists (
      select 1 from public.member_sync_rows s
       where s.user_id = v_tenant and s.entity = 'settings'
         and (s.id in ('cfg:s:centerName','cfg:s:bookingSystem','cfg:s:setupStep',
          'cfg:s:setupRateChoicePending','cfg:s:setupLabsPending','cfg:s:setupLogoPending',
          'cfg:s:setupCurrencyPending','cfg:s:currency','cfg:s:autoSync')
          or s.id like 'cfg:l:clinics:%')
         and not app_private.sparse_control_setting_allowed(s.id,s.payload,s._deleted)
    ) then
      return jsonb_build_object('error','sparse_control_unsupported','rows','[]'::jsonb,'safe',0);
    end if;

    -- Only a complete split center/clinic/setup configuration is supported.
    -- Validate against canonical clinic names server-side without transferring
    -- the legacy blob; a legacy-only clinic would weaken entitlement checks.
    select coalesce(jsonb_agg(name order by name),'[]'::jsonb)
      into v_split_clinics from (
        select distinct btrim(s.payload->'value'->>'v') as name
        from public.member_sync_rows s
        where s.user_id = v_tenant and s.entity = 'settings'
          and s.id like 'cfg:l:clinics:%' and not s._deleted
          and s.txid < v_safe and s.payload->'value'->>'v' is not null
      ) c;
    select coalesce(jsonb_agg(name order by name),'[]'::jsonb)
      into v_expected_clinics from (
        select distinct btrim(e.value #>> '{}') as name
        from jsonb_array_elements(public.clinic_names(v_tenant)) e
      ) c;
    if jsonb_array_length(v_split_clinics) = 0 or v_split_clinics <> v_expected_clinics
       or not exists (
         select 1 from public.member_sync_rows s
           where s.user_id=v_tenant and s.entity='settings' and s.id='cfg:s:centerName'
             and not s._deleted and s.txid < v_safe
             and btrim(s.payload->'value'->>'v') not in ('','DENTSHINE','طب الأسنان الرقمي')
       ) or not exists (
         select 1 from public.member_sync_rows s
           where s.user_id=v_tenant and s.entity='settings' and s.id='cfg:s:setupStep'
             and not s._deleted and s.txid < v_safe and s.payload->'value'->>'v' = '3'
       ) or exists (
         select 1 from unnest(array['setupRateChoicePending','setupLabsPending',
           'setupLogoPending','setupCurrencyPending']) k
         where coalesce(
           (select case when s._deleted then false else (s.payload->'value'->'v' = 'true'::jsonb) end
             from public.member_sync_rows s where s.user_id=v_tenant and s.entity='settings'
             and s.id='cfg:s:'||k),
           (select s.payload->'value'->k = 'true'::jsonb from public.member_sync_rows s
             where s.user_id=v_tenant and s.entity='settings' and s.id='app.config'
             and not s._deleted), false)
       ) then
      return jsonb_build_object('error','sparse_control_unsupported','rows','[]'::jsonb,'safe',0);
    end if;
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid,t.server_seq),'[]'::jsonb)
      into v_rows
      from (
        select s.* from public.member_sync_rows s
         where s.user_id = v_tenant and s.entity = 'settings'
           and (s.id in ('cfg:s:centerName','cfg:s:bookingSystem','cfg:s:setupStep',
             'cfg:s:setupRateChoicePending','cfg:s:setupLabsPending','cfg:s:setupLogoPending',
             'cfg:s:setupCurrencyPending','cfg:s:currency','cfg:s:autoSync')
             or s.id like 'cfg:l:clinics:%')
           and app_private.sparse_control_setting_allowed(s.id,s.payload,s._deleted)
           and s.txid >= p_lower and s.txid < v_safe
           and (p_page_txid is null or (s.txid,s.server_seq) > (p_page_txid,p_page_seq))
         order by s.txid,s.server_seq limit v_limit
      ) t;
  else
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid,t.server_seq),'[]'::jsonb)
      into v_rows
      from (
        select s.* from public.member_sync_rows s
         where s.user_id = v_tenant
           and s.txid >= p_lower and s.txid < v_safe
           and (p_page_txid is null or (s.txid,s.server_seq) > (p_page_txid,p_page_seq))
           and ((s.entity = 'patients' and s.id = p_patient_id)
             or (s.entity in ('records','prosthetics','debts','appointments','xrays','queue_patients')
                 and s.clinic_id = p_clinic_id
                 and nullif(btrim(s.payload->>'patient_id'),'') = p_patient_id))
         order by s.txid,s.server_seq limit v_limit
      ) t;
  end if;
  return jsonb_build_object('rows',v_rows,'safe',v_safe, 'control_contract',2);
end;
$function$;

revoke all on function public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text) from public, anon;
grant execute on function public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text) to authenticated;

comment on function public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text) is
'Opt-in scoped replication, exact patient+clinic or bounded split control settings. Includes linked tombstones; does not advance global replication, archive or compaction coverage.';
notify pgrst,'reload schema';
commit;
