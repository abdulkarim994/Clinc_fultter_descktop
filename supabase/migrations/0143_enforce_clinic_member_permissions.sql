-- 0143: current member grants are the authority at every data boundary.
-- Read-only catalog comparison: 2026-12-08. Historical migrations stay intact.
begin;
set local lock_timeout = '10s';

create or replace function app_private.member_has_permission(p_section text)
returns boolean language plpgsql stable security definer set search_path = ''
as $fn$
declare m app_private.tenant_members%rowtype; v_uid uuid := auth.uid();
begin
  if v_uid is null or p_section not in ('patients_records','xrays','finance','inventory') then return false; end if;
  select * into m from app_private.tenant_members where user_id = v_uid;
  if not found then return true; end if; -- established owner contract
  if not m.active or m.revoked_at is not null then return false; end if;
  if m.role = 'admin' then return true; end if;
  -- Image access stays closed until the separate R2 worker is verified.
  if p_section in ('xrays','inventory') then return false; end if;
  return m.tenant_id = app_private.my_tenant()
     and coalesce(m.permissions->p_section = 'true'::jsonb, false);
end $fn$;

-- The old tenant isolation off-switch must not turn a clinic into an owner.
create or replace function app_private.my_clinics()
returns text[] language plpgsql stable security definer set search_path = ''
as $fn$
declare m app_private.tenant_members%rowtype;
begin
  select * into m from app_private.tenant_members where user_id = auth.uid();
  if not found then return null; end if;
  if not m.active or m.revoked_at is not null then return '{}'::text[]; end if;
  if m.role = 'admin' then return null; end if;
  return coalesce((select array_agg(c.clinic_id order by c.clinic_id)
    from app_private.member_clinics c where c.user_id = auth.uid()), '{}'::text[]);
end $fn$;

create or replace function app_private.can_see_row(p_entity text,p_id text,p_clinic text,p_payload jsonb)
returns boolean language plpgsql stable security definer set search_path = ''
as $fn$
declare v_cl text[] := app_private.my_clinics(); v_tenant uuid := app_private.my_tenant();
begin
  if auth.uid() is null or v_tenant is null then return false; end if;
  if v_cl is null then return true; end if; -- owner / internal admin
  if p_entity = 'settings' then
    -- Only these scalar reference leaves are needed for booking setup.
    return p_id in ('app.config','cfg:s:centerName','cfg:s:setupStep','cfg:s:bookingSystem')
        or (p_id like 'cfg:l:clinics:%' and p_payload->'value'->>'v' = any(v_cl));
  end if;
  if p_entity = 'staff' or p_id = 'app.config'
     or p_id like 'staff:%' or p_id like 'stafflock:%'
     or (p_entity = 'settings' and p_id like 'cfg:%') then
    return false;
  end if;
  if p_entity in ('xrays','inventory','inventory_movements','stock') then return false; end if;
  if p_entity not in ('patients','records','prosthetics','expenses','debts','appointments','queue_patients') then return false; end if;
  if p_entity in ('records','prosthetics') and not (
       app_private.member_has_permission('patients_records') or app_private.member_has_permission('finance')) then return false; end if;
  if p_entity in ('expenses','debts') and not app_private.member_has_permission('finance') then return false; end if;
  if p_clinic is not null and p_clinic = any(v_cl) then return true; end if;
  -- A patient may be shared by a booking in one of the assigned clinics. Only
  -- the minimal booking identity is projected unless clinical access is granted.
  if p_entity = 'patients' then
    return exists(select 1 from public.sync_rows c
      where c.user_id = v_tenant and not c._deleted and c.clinic_id = any(v_cl)
        and c.payload->>'patient_id' = p_id
        and (c.entity in ('appointments','queue_patients')
          or (c.entity in ('records','prosthetics') and app_private.member_has_permission('patients_records'))
          or (c.entity = 'debts' and app_private.member_has_permission('finance'))));
  end if;
  return false;
end $fn$;

create or replace function app_private.can_write_row(p_entity text,p_id text,p_new_clinic text,p_stored_clinic text)
returns text language plpgsql stable security definer set search_path = ''
as $fn$
declare v_cl text[] := app_private.my_clinics(); v_stored text;
begin
  if app_private.my_tenant() is null then return 'clinic_forbidden'; end if;
  if v_cl is null then return null; end if;
  if p_entity not in ('appointments','queue_patients') then return 'clinic_forbidden'; end if;
  -- Re-read the stored clinic even when called from an RLS INSERT/upsert policy.
  select s.clinic_id into v_stored from public.sync_rows s
   where s.user_id = app_private.my_tenant() and s.entity = p_entity and s.id = p_id;
  if found and (v_stored is null or not(v_stored = any(v_cl))) then return 'clinic_forbidden'; end if;
  if p_new_clinic is null or not(p_new_clinic = any(v_cl))
     or (p_stored_clinic is not null and not(p_stored_clinic = any(v_cl))) then return 'clinic_forbidden'; end if;
  return null;
end $fn$;

-- Recursively remove monetary keys, including the JSON-encoded `data` used by
-- older clients and nested treatment costs. Audit logs are opaque old/new values
-- and are omitted entirely: their keys do not describe the enclosed amounts.
create or replace function app_private.without_finance(p_value jsonb)
returns jsonb language plpgsql immutable set search_path = ''
as $fn$
declare v jsonb; k text; x jsonb; out_value jsonb := '{}'::jsonb;
begin
  if jsonb_typeof(p_value) = 'object' then
    for k,x in select key,value from jsonb_each(p_value) loop
      if lower(k) ~ '(amount|paid|payment|debt|share|cost|price|profit|revenue|income|balance|discount|expense|ratesnapshot|doctorpct|doctorpercent|labvalue|cash|transfer|xfer|remaining|^total$|^net$|audit)' then continue; end if;
      if k = 'data' and jsonb_typeof(x) = 'string' then
        begin
          v := (x #>> '{}')::jsonb;
          x := to_jsonb(app_private.without_finance(v)::text);
        exception when invalid_text_representation then x := '{}'::jsonb; end;
      else x := app_private.without_finance(x); end if;
      out_value := out_value || jsonb_build_object(k,x);
    end loop;
    return out_value;
  elsif jsonb_typeof(p_value) = 'array' then
    return coalesce((select jsonb_agg(app_private.without_finance(e.value) order by e.ordinality)
       from jsonb_array_elements(p_value) with ordinality e), '[]'::jsonb);
  end if;
  return p_value;
end $fn$;

create or replace function app_private.project_member_payload(p_entity text,p_id text,p_payload jsonb)
returns jsonb language plpgsql stable security definer set search_path = ''
as $fn$
declare v jsonb := coalesce(p_payload,'{}'::jsonb); v_cl text[] := app_private.my_clinics();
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
  if p_entity = 'patients' and not app_private.member_has_permission('patients_records') then
    select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into v from jsonb_each(v)
     where key = any(array['id','name','patient_name','phone','file_code','clinic','clinic_id','_hlc','_mod','_origin','_deleted']);
  elsif p_entity in ('records','prosthetics') and not app_private.member_has_permission('patients_records') then
    -- Finance alone does not authorize diagnoses, medical notes, or tooth data.
    select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) into v from jsonb_each(v)
     where key = any(array['id','patient_id','patient_name','name','clinic','clinic_id','date','type','amount','total','payment','incomeDate','isAnalysis','isPros','isDebt','isDebtPayment','debtId','doctorShare','clinicShare','labValue','_docAmount','_rateSnapshot','_hlc','_mod','_origin','_deleted']);
  elsif p_entity = 'debts' and not app_private.member_has_permission('patients_records') then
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
     and not app_private.member_has_permission('finance') then v := app_private.without_finance(v); end if;
  return v;
end $fn$;

-- RLS filters rows, not JSON object keys. Raw SELECT (including partitions) is
-- closed; this deliberately definer-owned, read-only barrier view is the direct
-- read surface. Every row explicitly checks current auth.uid(), tenant, section
-- and clinic before the payload can reach a caller or a reader's LIMIT/cursor.
-- https://supabase.com/docs/guides/database/postgres/row-level-security
create or replace view public.member_sync_rows with (security_barrier = true) as
select s.user_id,s.entity,s.id,
       app_private.project_member_payload(s.entity,s.id,s.payload) as payload,
       s.clinic_id,s._hlc,s._deleted,s._origin,s.server_seq,s.updated_at,s.txid
  from public.sync_rows s
 where s.user_id = (select app_private.my_tenant())
   and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload);
revoke all on public.member_sync_rows from public,anon,authenticated;
grant select on public.member_sync_rows to authenticated;

-- Defense in depth for server RPCs which run with definer rights. Logical
-- cancellation remains a normal upsert; sync tombstones and physical deletes
-- are never clinic actions. No caller-set GUC is an authorization decision.
create or replace function app_private.guard_clinic_sync_write()
returns trigger language plpgsql security definer set search_path = ''
as $fn$
declare v_cl text[] := app_private.my_clinics(); v_old_cl text;
begin
  if auth.uid() is null or v_cl is null then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;
  if tg_op = 'DELETE' then raise exception 'clinic_forbidden' using errcode='42501'; end if;
  if tg_op = 'UPDATE' then
    v_old_cl := old.clinic_id;
    if (new.user_id,new.entity,new.id) is distinct from (old.user_id,old.entity,old.id) then
      raise exception 'clinic_forbidden' using errcode='42501'; end if;
  end if;
  if new.user_id is distinct from app_private.my_tenant() or new._deleted
     or app_private.can_write_row(new.entity,new.id,new.clinic_id,v_old_cl) is not null
     or (nullif(new.payload->>'clinic_id','') is not null and new.payload->>'clinic_id' is distinct from new.clinic_id)
     or (nullif(new.payload->>'clinic','') is not null and new.payload->>'clinic' is distinct from new.clinic_id) then
    raise exception 'clinic_forbidden' using errcode='42501';
  end if;
  return new;
end $fn$;
drop trigger if exists guard_clinic_sync_write on public.sync_rows;
create trigger guard_clinic_sync_write before insert or update or delete on public.sync_rows
for each row execute function app_private.guard_clinic_sync_write();

drop policy if exists sync_rows_select on public.sync_rows;
create policy sync_rows_select on public.sync_rows for select to authenticated
using (user_id=(select app_private.my_tenant()) and app_private.can_see_row(entity,id,clinic_id,payload));
drop policy if exists sync_rows_insert on public.sync_rows;
create policy sync_rows_insert on public.sync_rows for insert to authenticated
with check (user_id=(select app_private.my_tenant()) and app_private.can_write_row(entity,id,clinic_id,null) is null and ((select app_private.my_clinics()) is null or not _deleted));
drop policy if exists sync_rows_update on public.sync_rows;
create policy sync_rows_update on public.sync_rows for update to authenticated
using (user_id=(select app_private.my_tenant()) and app_private.can_write_row(entity,id,clinic_id,null) is null)
with check (user_id=(select app_private.my_tenant()) and app_private.can_write_row(entity,id,clinic_id,null) is null and ((select app_private.my_clinics()) is null or not _deleted));

-- RPC replacements follow below. They retain the catalog's signatures, page
-- keys, defaults, ordering, and license/grace guards, changing only the data
-- relation used by readers and the explicit clinic write/finance checks.

CREATE OR REPLACE FUNCTION public.apply_changes(ops jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_tenant        uuid := app_private.my_tenant();
  v_is_mem        boolean := auth.uid() is distinct from app_private.my_tenant();
  v_wr            text;
  op              jsonb;
  v_opid          text; v_entity text; v_action text; v_id text; v_hlc text;
  v_payload       jsonb; v_clinic text; v_origin text;
  cur             sync_rows%rowtype;
  v_cur_found     boolean;
  v_fin_seq       bigint;
  v_fin_hlc       text;
  did_apply       boolean;
  v_feat          jsonb;
  v_results_arr   jsonb[] := '{}'::jsonb[];
  v_cc            int;
  v_guard         jsonb;
  v_ro            jsonb;
  v_ro_done       boolean := false;
  v_active        jsonb;
  v_op_cl         text;
  v_cur_cl        text;
  v_max           int;
  v_names         jsonb;
  v_cl_done       boolean := false;
  v_cl_live_start int := 0;
  v_cl_batch_dels int := 0;
  v_cl_batch_adds int := 0;
begin
  if auth.uid() is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  if v_tenant is null then
    for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
      v_entity := op->>'entity';
      v_id     := coalesce(op->>'id', op->'row'->>'id');
      if v_entity is null or v_id is null then
        continue;
      end if;
      v_results_arr := array_append(v_results_arr, jsonb_build_object(
        'op_id', op->>'op_id', 'entity', v_entity, 'id', v_id,
        'rejected', 'membership_revoked'));
    end loop;
    return jsonb_build_object('results', coalesce(to_jsonb(v_results_arr), '[]'::jsonb),
                              'error', 'membership_revoked');
  end if;

  -- Use the same license/grace decision as the statement trigger.
  -- Per-row checks still reject deletes and genuinely new work in grace.
  perform app_private.write_license_state();

  if exists (
    select 1 from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) c(op)
     where c.op->>'entity' = 'settings'
       and coalesce(c.op->>'id', c.op->'row'->>'id') like 'cfg:l:clinics:%'
  ) then
    v_names := public.clinic_names(v_tenant);
    v_cl_live_start := jsonb_array_length(v_names);
    select count(*) into v_cl_batch_dels
      from (
        select distinct coalesce(d.op->>'id', d.op->'row'->>'id') as target
          from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) d(op)
         where d.op->>'entity' = 'settings'
           and coalesce(d.op->>'action', 'upsert') = 'delete'
           and coalesce(d.op->>'id', d.op->'row'->>'id') like 'cfg:l:clinics:%'
           and not (
             d.op->>'op_id' is not null
             and exists (
               select 1 from applied_ops a
                where a.user_id = v_tenant and a.op_id = d.op->>'op_id')
           )
      ) t
     where exists (
       select 1 from sync_rows r
        where r.user_id = v_tenant and r.entity = 'settings'
          and r.id = t.target
          and coalesce(r._deleted, false) = false
     );
    v_cl_done := true;
  end if;

  for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
    v_opid    := op->>'op_id';
    v_entity  := op->>'entity';
    v_action  := coalesce(op->>'action', 'upsert');
    v_payload := coalesce(op->'row', '{}'::jsonb);
    v_id      := coalesce(op->>'id',  v_payload->>'id');
    v_hlc     := coalesce(op->>'hlc', v_payload->>'_hlc');
    v_clinic  := v_payload->>'clinic_id';
    v_origin  := v_payload->>'_origin';

    if v_entity is null or v_id is null then
      continue;
    end if;

    if v_is_mem then
      if app_private.my_clinics() is not null and (
           v_action = 'delete' or coalesce(v_payload->>'_deleted','false') in ('true','1')
           or (nullif(v_payload->>'clinic','') is not null
               and v_payload->>'clinic' is distinct from nullif(v_clinic,''))) then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id',v_opid,'entity',v_entity,'id',v_id,'rejected','clinic_forbidden'));
        continue;
      end if;
      if app_private.stored_row_hidden(v_tenant, v_entity, v_id) then
        v_wr := 'clinic_forbidden';
      else
        v_wr := app_private.can_write_row(
                  v_entity, v_id, nullif(v_clinic, ''),
                  nullif(app_private.stored_clinic_of(v_tenant, v_entity, v_id), ''));
      end if;
      if v_wr is not null then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', v_wr, 'clinic', nullif(v_clinic, '')));
        continue;
      end if;
    end if;

    if v_entity = 'settings' and v_id = 'app.config' and v_action <> 'delete'
       and jsonb_typeof(v_payload->'value'->'clinics') = 'array' then
      v_cc := jsonb_array_length(v_payload->'value'->'clinics');
      if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
      v_active := v_feat->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(v_feat->>'max_clinics','')::int,
                      jsonb_array_length(v_active)) then
        null;
      else
        v_guard := public.clinics_guard(v_tenant, v_cc);
        if (v_guard->>'block')::boolean then
          raise exception 'clinics_over_limit: % of %',
            v_guard->>'count', v_guard->>'max' using errcode = 'P0001';
        end if;
      end if;
    end if;

    if v_entity = 'settings' and v_id like 'cfg:l:clinics:%'
       and v_action <> 'delete'
       and (v_payload->'value'->>'v') is not null then
      if not exists (
        select 1 from sync_rows r
         where r.user_id = v_tenant and r.entity = 'settings' and r.id = v_id
           and coalesce(r._deleted, false) = false
      ) then
        if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
        v_max := nullif(v_feat->>'max_clinics', '')::int;
        if v_max is not null and v_max > 0
           and public.clinics_enforcement_on() then
          if not v_cl_done then
            v_names := public.clinic_names(v_tenant);
            v_cl_live_start := jsonb_array_length(v_names);
            v_cl_done := true;
          end if;
          if not exists (
               select 1 from jsonb_array_elements(v_names) n
                where trim(both from n.value #>> '{}') =
                      trim(both from v_payload->'value'->>'v')
             ) then
            v_cl_batch_adds := v_cl_batch_adds + 1;
            if v_cl_live_start + v_cl_batch_adds - v_cl_batch_dels >
               greatest(v_max, v_cl_live_start) then
              v_results_arr := array_append(v_results_arr, jsonb_build_object(
                'op_id', v_opid, 'entity', v_entity, 'id', v_id,
                'rejected', 'clinics_over_limit',
                'max', v_max, 'live', v_cl_live_start));
              continue;
            end if;
          end if;
        end if;
      end if;
    end if;

    -- قراءةٌ واحدةٌ فقط للصفّ المخزون (تُستعمل لعيادة المخزون و HLC والنتيجة عند عدم التعديل)
    select * into cur from sync_rows
     where user_id = v_tenant and entity = v_entity and id = v_id;
    v_cur_found := found;

    v_op_cl := coalesce(nullif(trim(both from v_payload->>'clinic'), ''),
                        nullif(trim(both from v_payload->>'clinic_id'), ''),
                        nullif(trim(both from v_clinic), ''));
    v_cur_cl := case when v_cur_found then nullif(trim(both from cur.clinic_id), '') else null end;
    if v_entity <> 'settings' and (v_op_cl is not null or v_cur_cl is not null) then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_tenant);
        v_ro_done := true;
      end if;
      if v_ro is not null and (
           (v_op_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_op_cl))
        or (v_cur_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_cur_cl))
      ) then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', 'clinic_readonly',
          'clinic', coalesce(v_op_cl, v_cur_cl)));
        continue;
      end if;
    end if;

    v_hlc := public.hlc_clamp_future(v_hlc);
    if v_payload ? '_hlc' then
      v_payload := jsonb_set(v_payload, '{_hlc}', to_jsonb(v_hlc));
    end if;

    if v_opid is not null and exists (select 1 from applied_ops where user_id = v_tenant and op_id = v_opid) then
      v_results_arr := array_append(v_results_arr, jsonb_build_object(
        'op_id', v_opid, 'entity', v_entity, 'id', v_id,
        'server_seq', case when v_cur_found then cur.server_seq else null end,
        'applied_hlc', case when v_cur_found then cur._hlc else null end,
        'skipped', true));
      continue;
    end if;

    did_apply := false;
    v_fin_seq := case when v_cur_found then cur.server_seq else null end;
    v_fin_hlc := case when v_cur_found then cur._hlc else null end;

    if not v_cur_found
       or hlc_is_newer(v_hlc, cur._hlc)
       or (cur._hlc is distinct from public.hlc_clamp_future(cur._hlc)
           and v_hlc = public.hlc_clamp_future(v_hlc)) then
      insert into sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
      values (v_tenant, v_entity, v_id, v_payload, v_clinic, v_hlc, (v_action = 'delete'), v_origin)
      on conflict (user_id, entity, id) do update
        set payload   = excluded.payload,
            clinic_id = excluded.clinic_id,
            _hlc      = excluded._hlc,
            _deleted  = excluded._deleted,
            _origin   = excluded._origin
      returning server_seq, _hlc into v_fin_seq, v_fin_hlc;
      did_apply := true;
    end if;

    if v_opid is not null then
      insert into applied_ops (user_id, op_id) values (v_tenant, v_opid)
      on conflict (user_id, op_id) do nothing;
    end if;

    v_results_arr := array_append(v_results_arr, jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', v_fin_seq, 'applied_hlc', v_fin_hlc, 'applied', did_apply));
  end loop;

  return jsonb_build_object('results', coalesce(to_jsonb(v_results_arr), '[]'::jsonb));
end;
$function$
;
revoke all on function public.apply_changes(jsonb) from public,anon;
grant execute on function public.apply_changes(jsonb) to authenticated,service_role;

-- Raw, scoped input is needed for money calculation (service/payment flags affect
-- formulas). It is private and is never returned to a client.
create or replace view app_private.financial_sync_rows with (security_barrier=true) as
select s.* from public.sync_rows s
where s.user_id=(select app_private.my_tenant())
  and app_private.member_has_permission('finance')
  and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload);
revoke all on app_private.financial_sync_rows from public,anon,authenticated;

create or replace function app_private.require_finance()
returns void language plpgsql stable security definer set search_path=''
as $fn$ begin
  if not app_private.member_has_permission('finance') then
    raise exception 'finance_forbidden' using errcode='42501'; end if;
end $fn$;

-- Fingerprints are a finance read path too. Scope both the rows and referenced
-- debts before returning counts/hashes, otherwise a clinic could infer another
-- clinic's activity even when its snapshot rows are filtered later.
CREATE OR REPLACE FUNCTION public.money_month_fp(p_tenant uuid, p_month text)
RETURNS TABLE(fp text, live_count integer, max_txid bigint)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, app_private, pg_temp
AS $function$
DECLARE
  v_clinics text[] := app_private.my_clinics();
BEGIN
  IF auth.uid() IS NULL
     OR p_tenant IS DISTINCT FROM app_private.my_tenant()
     OR NOT app_private.member_has_permission('finance') THEN
    RETURN;
  END IF;
  RETURN QUERY
  WITH r AS (
    SELECT s.id AS rid, s.entity AS rent, s.txid AS rtx,
           s._deleted AS rdel, s.payload->>'debtId' AS rdebt,
           (substr(s.payload->>'date',1,7) = p_month) AS by_date
      FROM public.sync_rows s
     WHERE s.user_id = p_tenant
       AND s.entity IN ('records','prosthetics','expenses')
       AND ((substr(s.payload->>'date',1,7) = p_month
             AND s.payload->>'date' >= p_month
             AND s.payload->>'date' < p_month || 'z')
         OR (s.entity = 'records' AND substr(s.payload->>'incomeDate',1,7) = p_month))
       AND (v_clinics IS NULL
            OR app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload))
  ), rs AS (
    SELECT count(*)::bigint AS cnt, coalesce(max(rtx),0) AS mtx,
           count(*) FILTER (WHERE by_date AND NOT rdel)::integer AS live
      FROM r
  ), d AS (
    SELECT s.id AS did, s.txid AS dtx, s._deleted AS ddel,
           coalesce(s.payload->>'type','') AS dtype
      FROM public.sync_rows s
     WHERE s.user_id = p_tenant AND s.entity = 'debts'
       AND s.id IN (SELECT rdebt FROM r WHERE rdebt IS NOT NULL)
       AND (v_clinics IS NULL
            OR app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload))
  ), ds AS (
    SELECT md5(string_agg(did || ':' || dtype || ':' || ddel::text, ',' ORDER BY did)) AS h,
           max(dtx) AS mtx
      FROM d
  )
  SELECT md5(rs.cnt::text || ':' || rs.mtx::text || ':' || coalesce(ds.h,md5(''))),
         rs.live, greatest(rs.mtx,coalesce(ds.mtx,0))::bigint
    FROM rs, ds;
END
$function$;
REVOKE ALL ON FUNCTION public.money_month_fp(uuid,text) FROM public,anon,authenticated;

CREATE OR REPLACE FUNCTION public.search_debts(p_q text DEFAULT NULL::text, p_from text DEFAULT NULL::text, p_to text DEFAULT NULL::text, p_status text DEFAULT NULL::text, p_clinic text DEFAULT NULL::text, p_after_date text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 20)
 RETURNS TABLE(id text, patient_name text, patient_id text, file_code text, clinic_id text, date text, total_amount numeric, paid_amount numeric, remaining numeric, status text, type text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  perform app_private.require_finance();
  return query
  with args as (
    select
      nullif(public.norm_name(coalesce(p_q, '')), '') as nq,
      case when p_from ~ '^\d{4}-\d{2}-\d{2}$' then p_from end as d_from,
      case when p_to   ~ '^\d{4}-\d{2}-\d{2}$' then p_to   end as d_to,
      nullif(lower(btrim(coalesce(p_status, ''))), '') as st,
      nullif(btrim(coalesce(p_clinic, '')), '') as cl,
      nullif(btrim(coalesce(p_after_id, '')), '') as a_id,
      coalesce(p_after_date, '') as a_date,
      greatest(1, least(coalesce(p_limit, 20), 50)) as lim
  ),
  base as (
    select
      r.id,
      coalesce(r.payload->>'name', r.payload->>'patient_name', '') as nm,
      coalesce(r.payload->>'patient_id', '') as pid,
      coalesce(nullif(btrim(r.clinic_id::text), ''),
               btrim(coalesce(r.payload->>'clinic', ''))) as cl,
      left(btrim(coalesce(r.payload->>'date', '')), 10) as d,
      public.debt_safe_num(coalesce(r.payload->>'totalAmount',
                                    r.payload->>'total_amount',
                                    r.payload->>'total')) as tot,
      public.debt_safe_num(coalesce(r.payload->>'paidAmount',
                                    r.payload->>'paid_amount')) as pd,
      r.payload ? 'remaining' as has_rem,
      public.debt_safe_num(r.payload->>'remaining') as rem_raw,
      btrim(coalesce(r.payload->>'status', '')) as st_raw,
      coalesce(r.payload->>'type', '') as typ
    from app_private.financial_sync_rows r, args a
    where r.user_id = (select app_private.my_tenant())
      and r.entity = 'debts'
      and r._deleted = false
      and (a.nq is null
           or public.norm_name(coalesce(r.payload->>'name',
                                        r.payload->>'patient_name', ''))
              like '%' || replace(replace(replace(a.nq, '\', '\\'),
                                          '%', '\%'), '_', '\_') || '%'
              escape '\')
  ),
  shaped as (
    select
      b.*,
      case when b.has_rem then b.rem_raw else greatest(b.tot - b.pd, 0) end as rem,
      case
        when b.st_raw in ('unpaid', 'partial', 'paid') then b.st_raw
        when b.tot > 0
             and (case when b.has_rem then b.rem_raw
                       else greatest(b.tot - b.pd, 0) end) <= 0.01 then 'paid'
        when b.pd > 0.01 then 'partial'
        else 'unpaid'
      end as st_eff
    from base b
  )
  select
    s.id,
    s.nm as patient_name,
    s.pid as patient_id,
    fc.file_code,
    s.cl as clinic_id,
    s.d as date,
    s.tot as total_amount,
    s.pd as paid_amount,
    s.rem as remaining,
    s.st_eff as status,
    s.typ as type
  from shaped s
  cross join args a
  left join lateral (
    select nullif(btrim(p.payload->>'file_code'), '') as file_code
    from app_private.financial_sync_rows p
    where p.user_id = (select app_private.my_tenant())
      and p.entity = 'patients'
      and p._deleted = false
      and s.pid <> ''
      and p.id = s.pid
    limit 1
  ) fc on true
  where (a.d_from is null or (s.d <> '' and s.d >= a.d_from))
    and (a.d_to   is null or (s.d <> '' and s.d <= a.d_to))
    and (a.cl is null or s.cl = a.cl)
    and (a.st is null
         or (a.st = 'open' and s.st_eff <> 'paid')
         or (a.st <> 'open' and s.st_eff = a.st))
    and (a.a_id is null
         or s.d < a.a_date
         or (s.d = a.a_date and s.id > a.a_id))
  order by s.d desc, s.id asc
  limit (select lim from args);
end
$function$;
revoke all on function public.search_debts(text,text,text,text,text,text,text,integer) from public,anon;
grant execute on function public.search_debts(text,text,text,text,text,text,text,integer) to authenticated;

-- Legacy JSON search RPCs predate sync_rows and are not used by the current
-- Flutter transport. Keep their owner-only contract so an old client cannot
-- use a broad p_user_id argument to read a clinic member's finance/records.
revoke all on function public.search_debts_by_name(uuid,text) from public,anon,authenticated;
revoke all on function public.search_patient_by_name(uuid,text) from public,anon,authenticated;
grant execute on function public.search_debts_by_name(uuid,text) to service_role;
grant execute on function public.search_patient_by_name(uuid,text) to service_role;

CREATE OR REPLACE FUNCTION public.compute_money_month(p_month text, p_doctor_pct numeric)
 RETURNS TABLE(clinic_key text, month text, calc_version integer, fields jsonb, uses_fallback boolean, doctor_pct numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
 SET work_mem TO '32MB'
AS $function$
declare
  v_uid     uuid := auth.uid();
  v_tenant  uuid;
  v_clinics text[];
  v_pct     float8;
  v_next    text;
  v_from01  text;
  v_next01  text;
begin
  perform app_private.require_finance();
  if v_uid is null then
    raise exception 'compute_money_month: not authenticated' using errcode = '28000';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'compute_money_month: bad month format' using errcode = '22023';
  end if;
  if p_doctor_pct is null or p_doctor_pct < 0 or p_doctor_pct > 100 then
    raise exception 'compute_money_month: bad doctor pct' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return;
  end if;
  v_clinics := app_private.my_clinics();
  v_pct     := p_doctor_pct::float8;
  v_next    := app_private.m_next_month(p_month);
  v_from01  := p_month || '-01';
  v_next01  := v_next || '-01';

  return query
  with
  exp_agg as (
    -- SQLite monthExpenseTotals sums ROUND(amount*100) per row, not ROUND(SUM).
    select coalesce(sum(app_private.m_c(app_private.m_exp_amt(s.payload -> 'amount'))), 0) as v_exp
      from app_private.financial_sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'expenses'
       and not s._deleted
       and (s.payload ->> 'date') >= v_from01 collate "C"
       and (s.payload ->> 'date') <  v_next01 collate "C"
  ),
  rec_date as materialized (
    select s.id,
           s.payload as p,
           (s.payload ->> 'date') as dstr,
           case when jsonb_typeof(s.payload -> 'clinic') = 'string' then s.payload ->> 'clinic' end as clinic
      from app_private.financial_sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'records'
       and not s._deleted
       and (s.payload ->> 'date') >= p_month collate "C"
       and (s.payload ->> 'date') <  v_next collate "C"
  ),
  rec_inc as materialized (
    select s.payload as p
      from app_private.financial_sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'records'
       and not s._deleted
       and (s.payload ->> 'incomeDate') >= p_month collate "C"
       and (s.payload ->> 'incomeDate') <  v_next collate "C"
       and not ((s.payload ->> 'date') >= p_month collate "C"
                and (s.payload ->> 'date') < v_next collate "C")
  ),
  pros_date as materialized (
    select s.payload as p,
           case when jsonb_typeof(s.payload -> 'clinic') = 'string' then s.payload ->> 'clinic' end as clinic
      from app_private.financial_sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'prosthetics'
       and not s._deleted
       and (s.payload ->> 'date') >= p_month collate "C"
       and (s.payload ->> 'date') <  v_next collate "C"
  ),
  pros_debts as materialized (
    select d.id
      from app_private.financial_sync_rows d
     where d.user_id = v_tenant
       and d.entity = 'debts'
       and not d._deleted
       and d.id = any (array(
             select distinct (rd.p ->> 'debtId')
               from rec_date rd
              where app_private.m_truthy(rd.p -> 'isDebtPayment')
                and app_private.m_truthy(rd.p -> 'debtId')
                and jsonb_typeof(rd.p -> 'debtId') = 'string'
           ))
       and (d.payload ->> 'type') = 'prosthetic'
  ),
  ana_agg as (
    select coalesce(sum(app_private.m_c(app_private.m_n0(x.p -> 'amount'))), 0) as v_ana
      from (
        select rd.p from rec_date rd
        union all
        select ri.p from rec_inc ri
      ) x
     where (x.p -> 'isAnalysis' in ('true'::jsonb, '1'::jsonb, '"1"'::jsonb, '"true"'::jsonb))
       and left(case when (x.p ->> 'incomeDate') is not null
                          and app_private.m_ws(x.p ->> 'incomeDate') <> ''
                          and (x.p ->> 'incomeDate') <> 'null'
                     then x.p ->> 'incomeDate'
                     else coalesce(x.p ->> 'date', '') end, 7) = p_month
  ),
  rc as materialized (
    select rr.clinic,
           app_private.m_cash(rr.p -> 'payment') as cash,
           app_private.m_truthy(rr.p -> 'isAnalysis') as an,
           (app_private.m_ws(coalesce(rr.p ->> 'service', 'null')) = 'مراجعة') as doc_only,
           app_private.m_truthy(rr.p -> 'isDebt') as is_debt,
           app_private.m_truthy(rr.p -> 'isPros') as is_pros,
           app_private.m_truthy(rr.p -> 'isDebtPayment') as is_dp,
           (jsonb_typeof(rr.p -> 'payment') = 'string' and (rr.p ->> 'payment') = 'دين') as pay_lit,
           (app_private.m_truthy(rr.p -> 'isDebtPayment')
            and app_private.m_truthy(rr.p -> 'debtId')
            and jsonb_typeof(rr.p -> 'debtId') = 'string'
            and pd_ref.id is not null) as pd,
           app_private.m_n0(rr.p -> 'amount') as amt_f,
           rr.p as p,
           case when jsonb_typeof(rr.p -> '_rateSnapshot') = 'object'
                then app_private.m_rate_js(rr.p -> '_rateSnapshot' -> 'doctorPct') end as snap_pct
      from rec_date rr
      left join pros_debts pd_ref on pd_ref.id = (rr.p ->> 'debtId')
  ),
  snap_miss as (
    -- Reuse the parsed record rate; absence differs from frozen null/zero.
    select (exists (
      select 1 from rc c where not c.an
       and (c.snap_pct is null or c.snap_pct in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8))
    ) or exists (
      select 1 from pros_date p
       where not app_private.m_truthy(p.p -> 'isAnalysis')
         and (jsonb_typeof(p.p -> '_rateSnapshot') = 'object'
              and app_private.m_rate_js(p.p -> '_rateSnapshot' -> 'doctorPct')
                  not in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8)) is not true
    )) as struct_uses
  ),
  rf as (
    select c.clinic, c.cash, c.amt_f,
           app_private.m_c(c.amt_f) as amt_c,
            -- shareCents(toCents(amount), pct): round base BEFORE the percentage.
            app_private.m_round(app_private.m_c(c.amt_f)::float8 * (case when c.snap_pct is null or c.snap_pct in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8) then v_pct else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_c,
            app_private.m_round(app_private.m_c(c.amt_f)::float8 * (case when c.snap_pct is null or c.snap_pct in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8) then 0 else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_0,
            app_private.m_round(app_private.m_c(c.amt_f)::float8 * (case when c.snap_pct is null or c.snap_pct in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8) then 100 else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_100,
           case when c.pd then app_private.m_c(app_private.m_full(c.p)) else 0::bigint end as full_c,
           case when c.pd then app_private.m_c(app_private.m_pay_lab(c.p, v_pct)) else 0::bigint end as pdlab_c,
           case when c.pd then app_private.m_c(app_private.m_pay_clin(c.p, v_pct)) else 0::bigint end as pdclin_c,
           case when c.pd then app_private.m_c(app_private.m_pd_doc(c.p)) else 0::bigint end as pddoc_c,
           case when c.pd then app_private.m_pd_doc(c.p) else 0::float8 end as pddoc_f,
           case when c.pd then app_private.m_c(app_private.m_pay_lab(c.p, 0))    else 0::bigint end as pdlab_0,
           case when c.pd then app_private.m_c(app_private.m_pay_clin(c.p, 0))   else 0::bigint end as pdclin_0,
           case when c.pd then app_private.m_c(app_private.m_pay_lab(c.p, 100))  else 0::bigint end as pdlab_100,
           case when c.pd then app_private.m_c(app_private.m_pay_clin(c.p, 100)) else 0::bigint end as pdclin_100,
           (not c.an and not c.doc_only and not c.is_debt and not c.is_pros
              and not c.is_dp and not c.pay_lit) as fa,
           (c.is_dp and not c.pd) as fb,
           c.pd as fc,
           c.an as fd,
           (not c.an and not c.is_debt and not c.is_pros and not c.is_dp and not c.pay_lit) as fe
      from rc c
  ),
  pp as materialized (
    select pd.clinic,
           app_private.m_cash(pd.p -> 'payment') as cash,
           app_private.m_truthy(pd.p -> 'isDebt') as is_debt,
           app_private.m_n0(pd.p -> 'total') as tot_f,
           app_private.m_c(app_private.m_n0(pd.p -> 'total')) as tot_c,
           app_private.m_c(app_private.m_n0(pd.p -> 'labValue')) as lab_c,
           app_private.m_c(app_private.m_n0(pd.p -> 'clinicShare')) as clin_c,
           app_private.m_n0(pd.p -> 'doctorShare') as doc_f,
           app_private.m_c(app_private.m_n0(pd.p -> 'doctorShare')) as doc_c
      from pros_date pd
  ),
  ra as (
    select case when grouping(f.clinic)=1 then '*' else 'c:' || f.clinic end as g,
      count(*) filter (where f.fa) as rec_count,
      coalesce(sum(f.amt_c) filter (where (f.fa or f.fb) and f.cash), 0) as cash_c,
      coalesce(sum(f.amt_c) filter (where (f.fa or f.fb) and not f.cash), 0) as xfer_c,
       coalesce(sum(f.share_c) filter (where f.fa or f.fb), 0) as share_raw_c,
       coalesce(sum(f.share_0) filter (where f.fa or f.fb), 0) as share_raw_0,
       coalesce(sum(f.share_100) filter (where f.fa or f.fb), 0) as share_raw_100,
      coalesce(sum(f.full_c) filter (where f.fc), 0) as pd_full_c,
      coalesce(sum(f.pdlab_c) filter (where f.fc), 0) as pd_lab_c,
      coalesce(sum(f.pdclin_c) filter (where f.fc), 0) as pd_clin_c,
      coalesce(sum(f.pdlab_0) filter (where f.fc), 0) as pd_lab_0,
      coalesce(sum(f.pdclin_0) filter (where f.fc), 0) as pd_clin_0,
      coalesce(sum(f.pdlab_100) filter (where f.fc), 0) as pd_lab_100,
      coalesce(sum(f.pdclin_100) filter (where f.fc), 0) as pd_clin_100,
      coalesce(sum(f.pddoc_c) filter (where f.fc), 0) as pd_doc_c,
      coalesce(sum(f.pddoc_f) filter (where f.fc and f.cash), 0) as pd_doc_cash_f,
      coalesce(sum(f.pddoc_f) filter (where f.fc and not f.cash), 0) as pd_doc_xfer_f,
      coalesce(sum(f.amt_f) filter (where f.fa and f.cash), 0) as a_cash_f,
      coalesce(sum(f.amt_f) filter (where f.fb and f.cash), 0) as b_cash_f,
      coalesce(sum(f.amt_f) filter (where f.fa and not f.cash), 0) as a_xfer_f,
      coalesce(sum(f.amt_f) filter (where f.fb and not f.cash), 0) as b_xfer_f,
      coalesce(sum(f.amt_f) filter (where f.fc), 0) as pd_amt_f,
      coalesce(sum(f.amt_c) filter (where f.fb and f.cash), 0) as b_cash_c,
      coalesce(sum(f.amt_c) filter (where f.fb and not f.cash), 0) as b_xfer_c,
      count(*) filter (where f.fb) as b_count,
      count(*) filter (where f.fc) as c_count,
      coalesce(sum(f.amt_c) filter (where f.fe and f.cash), 0) as e_cash_c,
      coalesce(sum(f.amt_c) filter (where f.fe and not f.cash), 0) as e_xfer_c,
      coalesce(sum(f.amt_c) filter (where f.fd and f.cash), 0) as an_cash_c,
      coalesce(sum(f.amt_c) filter (where f.fd and not f.cash), 0) as an_xfer_c
    from rf f
    group by grouping sets ((), (f.clinic))
    having grouping(f.clinic)=1 or (f.clinic is not null and f.clinic <> '')
  ),
  pa as (
    select case when grouping(p.clinic)=1 then '*' else 'c:' || p.clinic end as g,
      count(p.cash) as pros_count,
      coalesce(sum(p.tot_c) filter (where not p.is_debt), 0) as nd_total_c,
      coalesce(sum(p.lab_c) filter (where not p.is_debt), 0) as nd_lab_c,
      coalesce(sum(p.clin_c) filter (where not p.is_debt), 0) as nd_clin_c,
      coalesce(sum(p.doc_c) filter (where not p.is_debt), 0) as nd_doc_c,
      coalesce(sum(p.doc_f) filter (where not p.is_debt and p.cash), 0) as nd_doc_cash_f,
      coalesce(sum(p.doc_f) filter (where not p.is_debt and not p.cash), 0) as nd_doc_xfer_f,
      coalesce(sum(p.tot_f) filter (where not p.is_debt), 0) as nd_total_f
    from pp p
    group by grouping sets ((), (p.clinic))
    having grouping(p.clinic)=1 or (p.clinic is not null and p.clinic <> '')
  ),
  probe as (
    select (
      sm.struct_uses
      or exists (
        select 1 from ra a
         where a.pd_lab_0 is distinct from a.pd_lab_100
            or a.pd_clin_0 is distinct from a.pd_clin_100
            -- Truthy analyses skip the structural check but regular debt pays
            -- still contribute shares. Compare FINAL whole units per group.
            or (case when a.share_raw_0 >= 0 then div(a.share_raw_0 + 50, 100)
                     else -div(-a.share_raw_0 + 50, 100) end)
               is distinct from
               (case when a.share_raw_100 >= 0 then div(a.share_raw_100 + 50, 100)
                     else -div(-a.share_raw_100 + 50, 100) end)
      )
    ) as uses_fb
    from snap_miss sm
  ),
  d1 as (
    select coalesce(a.g, b.g) as g,
      coalesce(a.rec_count, 0) as rec_count, coalesce(a.cash_c, 0) as cash_c, coalesce(a.xfer_c, 0) as xfer_c,
      (coalesce(a.cash_c, 0) + coalesce(a.xfer_c, 0)) as total_c,
      -- Preserve historical whole-unit doctor rounding, independently per group.
      (case when coalesce(a.share_raw_c, 0) >= 0 then div(coalesce(a.share_raw_c, 0) + 50, 100)
            else -div(-coalesce(a.share_raw_c, 0) + 50, 100) end) as doc_rec,
      (coalesce(b.nd_total_c, 0) + coalesce(a.pd_full_c, 0)) as pros_rev_c,
      (coalesce(b.nd_lab_c, 0) + coalesce(a.pd_lab_c, 0)) as lab_c,
      (coalesce(b.nd_clin_c, 0) + coalesce(a.pd_clin_c, 0)) as pros_clin_c,
      coalesce(b.pros_count, 0) as pros_count,
      (coalesce(b.nd_doc_cash_f, 0) + coalesce(a.pd_doc_cash_f, 0)) as pcash_f,
      (coalesce(b.nd_doc_xfer_f, 0) + coalesce(a.pd_doc_xfer_f, 0)) as pxfer_f,
      (coalesce(b.nd_doc_c, 0) + coalesce(a.pd_doc_c, 0)) as t_prosdoc_c,
      (coalesce(a.e_cash_c, 0) + coalesce(a.b_cash_c, 0)) as yt_cash_c,
      (coalesce(a.e_xfer_c, 0) + coalesce(a.b_xfer_c, 0)) as yt_xfer_c,
      coalesce(a.an_cash_c, 0) as an_cash_c, coalesce(a.an_xfer_c, 0) as an_xfer_c,
      (coalesce(a.a_cash_f, 0) + coalesce(a.b_cash_f, 0)) as arch_cash_f,
      (coalesce(a.a_xfer_f, 0) + coalesce(a.b_xfer_f, 0)) as arch_xfer_f,
      (coalesce(b.nd_total_f, 0) + coalesce(a.pd_amt_f, 0)) as arch_ptotal_f,
      (coalesce(a.rec_count, 0) + coalesce(a.b_count, 0) + coalesce(a.c_count, 0) + coalesce(b.pros_count, 0)) as any_cnt
    from ra a full join pa b using (g)
  ),
  d2 as (
    select d1.*,
           (d1.pcash_f + d1.pxfer_f) as pdoc_f,
           (d1.total_c - d1.doc_rec * 100) as rec_clin_c
      from d1
  ),
  d3 as (
    select d2.*,
           (d2.total_c + d2.pros_rev_c) as grand_c,
           (d2.doc_rec::float8 + d2.pdoc_f) as doctor_f,
           (d2.rec_clin_c + d2.pros_clin_c) as clinic_c
      from d2
  ),
  main_row as (
    select '*'::text as ck,
      jsonb_build_object(
        'report/recCount', t.rec_count,
        'report/recCash', t.cash_c,
        'report/recXfer', t.xfer_c,
        'report/recTotal', t.total_c,
        'report/recDoctor', t.doc_rec * 100,
        'report/recClinic', t.rec_clin_c,
        'report/prosCount', t.pros_count,
        'report/prosRevenue', t.pros_rev_c,
        'report/prosLabCost', t.lab_c,
        'report/prosProfit', t.pros_rev_c - t.lab_c,
        'report/prosDoctor', app_private.m_c(t.pdoc_f),
        'report/prosClinic', t.pros_clin_c,
        'report/doctorTotal', app_private.m_c(t.doctor_f),
        'report/clinicTotal', t.clinic_c,
        'report/grandTotal', t.grand_c,
        'treasury/cash', t.cash_c,
        'treasury/xfer', t.xfer_c,
        'treasury/prosDoc', t.t_prosdoc_c,
        'treasury/prosPaid', t.pros_rev_c,
        'treasury/grand', t.cash_c + t.xfer_c + t.pros_rev_c,
        'analyses/total', t.an_cash_c + t.an_xfer_c,
        'analyses/cash', t.an_cash_c,
        'analyses/transfer', t.an_xfer_c,
        'archive/cash', app_private.m_c(t.arch_cash_f),
        'archive/xfer', app_private.m_c(t.arch_xfer_f),
        'archive/prosDoc', app_private.m_c(t.pdoc_f),
        'archive/prosTotal', app_private.m_c(t.arch_ptotal_f),
        'archive/total', app_private.m_c(t.arch_cash_f + t.arch_xfer_f + t.arch_ptotal_f),
        'archive/inMem', case when t.any_cnt > 0 then 1 else 0 end,
        'yt/cash', t.yt_cash_c,
        'yt/xfer', t.yt_xfer_c,
        'yt/prosDoc', app_private.m_c(t.pdoc_f),
        'yt/prosCash', app_private.m_c(t.pcash_f),
        'yt/prosXfer', app_private.m_c(t.pxfer_f),
        'yr/analyses', (select v_ana from ana_agg),
        'exp/total', (select v_exp from exp_agg)) as fields
      from d3 t where t.g = '*'
  ),
  clinic_rows as (
    select substr(t.g, 3) as nm, t.grand_c, t.doctor_f, t.clinic_c, t.lab_c
      from d3 t
     where t.g <> '*'
       and (t.grand_c <> 0 or t.doctor_f <> 0 or t.clinic_c <> 0)
  ),
  clinic_ord as (
    select c.*, (row_number() over (order by c.grand_c desc, c.nm collate "C" asc) - 1) as ord
      from clinic_rows c
  ),
  out_rows as (
    select m.ck as clinic_key, m.fields from main_row m
    union all
    select 'c:' || o.nm as clinic_key,
           jsonb_build_object('revenue', o.grand_c,
                              'doctor', app_private.m_c(o.doctor_f),
                              'clinicShare', o.clinic_c,
                              'lab', o.lab_c,
                              'ord', o.ord) as fields
      from clinic_ord o
  )
  select o.clinic_key, p_month, 3, o.fields, pr.uses_fb, p_doctor_pct
    from out_rows o
   cross join probe pr
   where v_clinics is null
      or (o.clinic_key like 'c:%' and substr(o.clinic_key, 3) = any (v_clinics));
end
$function$
;
revoke all on function public.compute_money_month(text,numeric) from public,anon;
grant execute on function public.compute_money_month(text,numeric) to authenticated;

CREATE OR REPLACE FUNCTION public.get_monthly_summary(p_month text, p_doctor_pct integer DEFAULT 50)
 RETURNS TABLE(count_recs bigint, cash numeric, total numeric, xfer numeric, doctor numeric, clinic numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
begin
  perform app_private.require_finance();
  return query
  with rec as (
    select (r.payload->>'amount')::numeric as amount,
           r.payload->>'payment' as payment,
           flag_int(r.payload->'isDebt') as isDebt,
           flag_int(r.payload->'isPros') as isPros,
           flag_int(r.payload->'isDebtPayment') as isDebtPayment,
           r.payload->>'debtId' as debtId,
           case when d.payload->>'type' = 'prosthetic' then 1 else 0 end as isProsDebtPay
    from app_private.financial_sync_rows r
    left join app_private.financial_sync_rows d
      on d.user_id = r.user_id and d.entity = 'debts'
     and d.id = r.payload->>'debtId' and d._deleted = false
    where r.user_id = (select app_private.my_tenant()) and r.entity = 'records' and r._deleted = false
      and (r.payload->>'date') like p_month || '%'),
  inc as (
    select * from rec where isProsDebtPay = 0 and
      ((isDebt = 0 and isPros = 0 and isDebtPayment = 0 and coalesce(payment, '') <> 'دين')
       or isDebtPayment = 1)),
  agg as (
    select sum(case when isDebtPayment = 0 then 1 else 0 end)::bigint as count_recs,
           round(coalesce(sum(case when payment in ('كاش','نقد','نقدي') then amount else 0 end), 0), 2) as cash,
           round(coalesce(sum(amount), 0), 2) as total
    from inc)
  select count_recs,
         cash,
         total,
         round(total - cash, 2) as xfer,
         round(total * p_doctor_pct / 100.0) as doctor,
         round(total - round(total * p_doctor_pct / 100.0), 2) as clinic
  from agg;
end
$function$;
revoke all on function public.get_monthly_summary(text,integer) from public,anon;
grant execute on function public.get_monthly_summary(text,integer) to authenticated;

CREATE OR REPLACE FUNCTION public.month_fingerprints(p_from text, p_to text)
 RETURNS TABLE(month text, row_count bigint, max_txid bigint, amount_hash text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
begin
  perform app_private.require_finance();
  return query
  with months as (
    select to_char(d, 'YYYY-MM') as m
      from generate_series(
        (p_from || '-01')::date,
        (p_to || '-01')::date,
        interval '1 month'
      ) d
  ),
  financial_rows as (
    select
      substring(s.payload->>'date', 1, 7) as m,
      s.entity,
      s.id,
      s.txid,
      s._deleted
      from app_private.financial_sync_rows s
     where s.user_id = (select app_private.my_tenant())
       and s.entity in ('records', 'prosthetics', 'debts', 'expenses', 'xrays')
       and s.payload->>'date' is not null
       and length(s.payload->>'date') >= 7
  )
  select
    m.m as month,
    count(fr.*)::bigint as row_count,
    coalesce(max(fr.txid), 0)::bigint as max_txid,
    md5(coalesce(
      string_agg(
        fr.entity || ':' || fr.id || ':' || fr.txid::text,
        ',' order by fr.entity, fr.id
      ),
      ''
    )) as amount_hash
    from months m
    left join financial_rows fr on fr.m = m.m
   group by m.m
   order by m.m;
end
$function$;
revoke all on function public.month_fingerprints(text,text) from public,anon;
grant execute on function public.month_fingerprints(text,text) to authenticated;

CREATE OR REPLACE FUNCTION public.money_month_fingerprints(p_months text[])
 RETURNS TABLE(month text, fp text, live_count integer, max_txid bigint)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare
  v_uid    uuid := auth.uid();
  v_tenant uuid;
  m        text;
begin
  perform app_private.require_finance();
  if v_uid is null then
    raise exception 'money_month_fingerprints: not authenticated' using errcode = '28000';
  end if;
  if p_months is null or coalesce(array_length(p_months, 1), 0) = 0 then
    return;
  end if;
  if array_length(p_months, 1) > 36 then
    raise exception 'money_month_fingerprints: too many months' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_months) u(x) where u.x is null or u.x !~ '^[0-9]{4}-[0-9]{2}$') then
    raise exception 'money_month_fingerprints: bad month format' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return;
  end if;
  for m in select distinct u.x from unnest(p_months) u(x) order by 1 loop
    return query
      select m, f.fp, f.live_count, f.max_txid
        from public.money_month_fp(v_tenant, m) f;
  end loop;
end;
$function$
;
revoke all on function public.money_month_fingerprints(text[]) from public,anon;
grant execute on function public.money_month_fingerprints(text[]) to authenticated;

CREATE OR REPLACE FUNCTION public.get_money_snapshots(p_months text[])
 RETURNS TABLE(clinic_key text, month text, calc_version integer, fields jsonb, uses_fallback boolean, doctor_pct numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare
  v_uid     uuid := auth.uid();
  v_tenant  uuid;
  v_clinics text[];
  m         text;
  v_fp      text;
begin
  perform app_private.require_finance();
  if v_uid is null then
    raise exception 'get_money_snapshots: not authenticated' using errcode = '28000';
  end if;
  if p_months is null or coalesce(array_length(p_months, 1), 0) = 0 then
    return;
  end if;
  if array_length(p_months, 1) > 36 then
    raise exception 'get_money_snapshots: too many months' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_months) u(x) where u.x is null or u.x !~ '^[0-9]{4}-(0[1-9]|1[0-2])$') then
    raise exception 'get_money_snapshots: bad month format' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return;
  end if;
  v_clinics := app_private.my_clinics();
  for m in select distinct s0.month
             from public.money_month_snapshots s0
            where s0.user_id = v_tenant
              and s0.month = any (p_months)
              and s0.calc_version = 3
              and s0.built_by is null
              and (v_clinics is null
                   or (s0.clinic_key like 'c:%'
                       and substr(s0.clinic_key, 3) = any (v_clinics)))
            order by 1 loop
    select f.fp into v_fp from public.money_month_fp(v_tenant, m) f;
    return query
      select s.clinic_key, s.month, s.calc_version, s.fields, s.uses_fallback, s.doctor_pct
        from public.money_month_snapshots s
       where s.user_id = v_tenant
         and s.month = m
         and s.fp = v_fp
         and s.calc_version = 3
         and s.built_by is null
         and (v_clinics is null
              or (s.clinic_key like 'c:%'
                  and substr(s.clinic_key, 3) = any (v_clinics)));
  end loop;
end;
$function$
;
revoke all on function public.get_money_snapshots(text[]) from public,anon;
grant execute on function public.get_money_snapshots(text[]) to authenticated;

revoke all on function public.money_month_fp(uuid,text) from public,anon,authenticated;
revoke all on function public.upsert_money_snapshots(text,text,jsonb) from public,anon;
revoke all on function public.build_money_snapshots(integer) from public,anon,authenticated;
-- Finance writes/physical retention are owner-only, including legacy RPCs.

CREATE OR REPLACE FUNCTION public.upsert_money_snapshots(p_expected_fp text, p_month text, p_rows jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare
  v_uid    uuid := auth.uid();
  v_tenant uuid;
  v_fp     text;
  e        jsonb;
begin
  if auth.uid() is not null and app_private.my_clinics() is not null then
    raise exception 'clinic_forbidden' using errcode='42501'; end if;
  if v_uid is null then
    raise exception 'upsert_money_snapshots: not authenticated' using errcode = '28000';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-[0-9]{2}$' then
    raise exception 'upsert_money_snapshots: bad month format' using errcode = '22023';
  end if;
  if p_expected_fp is null or p_rows is null or jsonb_typeof(p_rows) <> 'array'
     or jsonb_array_length(p_rows) > 200 then
    raise exception 'upsert_money_snapshots: bad arguments' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  -- مالك فقط: my_tenant = auth.uid() ولا صفَّ عضوية.
  if v_tenant is null or v_tenant <> v_uid
     or exists (select 1 from app_private.tenant_members tm where tm.user_id = v_uid) then
    return false;
  end if;
  select f.fp into v_fp from public.money_month_fp(v_tenant, p_month) f;
  if v_fp is distinct from p_expected_fp then
    return false;                              -- تغيّر الشهر: لا كتابة
  end if;
  for e in select x from jsonb_array_elements(p_rows) x loop
    if jsonb_typeof(e) <> 'object'
       or not (coalesce(e ->> 'clinic_key', '') = '*' or coalesce(e ->> 'clinic_key', '') like 'c:%')
       or jsonb_typeof(e -> 'fields') <> 'object'
       or (e ->> 'calc_version') !~ '^[0-9]{1,9}$' then
      raise exception 'upsert_money_snapshots: bad row' using errcode = '22023';
    end if;
  end loop;
  insert into public.money_month_snapshots as t
         (user_id, clinic_key, month, calc_version, fields, uses_fallback, doctor_pct,
          fp, built_at, built_by)
  select v_tenant, x ->> 'clinic_key', p_month, (x ->> 'calc_version')::int, x -> 'fields',
         coalesce((x ->> 'uses_fallback')::boolean, false),
         nullif(x ->> 'doctor_pct', '')::numeric, p_expected_fp, now(), v_uid
    from jsonb_array_elements(p_rows) x
  on conflict (user_id, clinic_key, month) do update
     set calc_version = excluded.calc_version, fields = excluded.fields,
         uses_fallback = excluded.uses_fallback, doctor_pct = excluded.doctor_pct,
         fp = excluded.fp, built_at = now(), built_by = excluded.built_by;
  return true;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.archive_rows(p_items jsonb, p_min_age_days integer DEFAULT 90, p_caller_txid bigint DEFAULT NULL::bigint, p_abandon_days integer DEFAULT 180)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := app_private.my_tenant(); v_my text[] := app_private.my_clinics(); v_cut timestamptz; v_guard bigint;
  v_n integer := 0; v_ents jsonb; v_max bigint;
begin
  if auth.uid() is not null and app_private.my_clinics() is not null then
    raise exception 'clinic_forbidden' using errcode='42501'; end if;
  IF v_uid IS NULL THEN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'auth required'; END IF;
    RAISE EXCEPTION 'membership_revoked' USING ERRCODE = '42501';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
     OR jsonb_array_length(p_items) = 0 THEN RETURN 0; END IF;
  IF jsonb_array_length(p_items) > 10000 THEN
    RAISE EXCEPTION 'too many items (max 10000)'; END IF;

  v_cut := now() - make_interval(days => GREATEST(coalesce(p_min_age_days, 90), 90));

  SELECT min(cursor_txid) INTO v_guard FROM (
    SELECT cursor_txid FROM public.device_sync_state
    WHERE user_id = v_uid
      AND last_seen_at > now() - make_interval(days => GREATEST(coalesce(p_abandon_days, 180), 30))
    UNION ALL
    SELECT coalesce(p_caller_txid, 0) WHERE p_caller_txid IS NOT NULL
  ) g;
  -- م224 — فشلٌ مغلق: غيابُ كلِّ مؤشر (لا جهازَ نشطاً ولا مؤشرَ
  -- متصل) كان يعطي الحارسَ أقصى قيمة فيُحذف كلُّ مؤهّل — ورأسُ
  -- cold_archive.dart ينصّ على «فشلٍ مغلقٍ في كل خطوة». صار صفراً:
  -- لا أرشفةَ إطلاقاً حتى يُعرَف تقدّمُ جهازٍ واحدٍ على الأقل.
  IF v_guard IS NULL THEN v_guard := 0; END IF;

  WITH req AS (
    SELECT DISTINCT it->>'entity' AS entity, it->>'id' AS id
    FROM jsonb_array_elements(p_items) it
    WHERE it->>'entity' IN ('records', 'appointments', 'xrays')
      AND coalesce(it->>'id', '') <> ''
  ),
  del AS (
    DELETE FROM public.sync_rows s USING req r
    WHERE s.user_id = v_uid AND s.entity = r.entity AND s.id = r.id
      AND s.updated_at < v_cut AND s.txid < v_guard
      AND (v_my IS NULL OR app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
    RETURNING s.entity, s.txid
  )
  SELECT coalesce(sum(cnt), 0)::int, jsonb_object_agg(entity, cnt), max(mx)
    INTO v_n, v_ents, v_max
    FROM (SELECT entity, count(*) AS cnt, max(txid) AS mx FROM del GROUP BY entity) x;

  v_n := coalesce(v_n, 0);
  IF v_n > 0 THEN
    INSERT INTO public.archive_log(user_id, n_rows, entities) VALUES (v_uid, v_n, v_ents);
    INSERT INTO public.archive_horizon(user_id, max_archived_txid, updated_at)
    VALUES (v_uid, coalesce(v_max, 0), now())
    ON CONFLICT (user_id) DO UPDATE
      SET max_archived_txid = GREATEST(public.archive_horizon.max_archived_txid, EXCLUDED.max_archived_txid),
          updated_at = now();
  END IF;
  RETURN v_n;
END $function$
;

CREATE OR REPLACE FUNCTION public.purge_rows(p_ops jsonb, p_retain_days integer DEFAULT 7)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_tenant uuid   := app_private.my_tenant();
  v_my     text[] := app_private.my_clinics();
  v_cut    timestamptz := now() - make_interval(days => greatest(coalesce(p_retain_days, 7), 7));  -- B-08 (م366): أرضيةٌ سبعةُ أيام (كانت 0 ⇒ حذفُ شواهدَ يحتاجها جهازٌ متأخّر)
  v_purged jsonb := '[]'::jsonb;
  op       jsonb;
  v_entity text;
  v_id     text;
begin
  if auth.uid() is not null and app_private.my_clinics() is not null then
    raise exception 'clinic_forbidden' using errcode='42501'; end if;
  if v_tenant is null then
    -- المنطقُ القديمُ كان `user_id = auth.uid()` فيحذف صفراً لمن لا هويةَ له: نبقى على ذلك.
    return jsonb_build_object('purged', v_purged);
  end if;
  for op in select * from jsonb_array_elements(coalesce(p_ops, '[]'::jsonb)) loop
    v_entity := op->>'entity';
    v_id     := op->>'id';
    if v_entity is null or v_id is null then
      continue;
    end if;

    delete from sync_rows
     where user_id  = v_tenant
       and entity   = v_entity
       and id       = v_id
       and _deleted = true
       and updated_at < v_cut
       and (v_my is null or app_private.can_see_row(entity, id, clinic_id, payload));

    if found then
      v_purged := v_purged || jsonb_build_array(jsonb_build_object('entity', v_entity, 'id', v_id));
    end if;
  end loop;

  return jsonb_build_object('purged', v_purged);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.purge_expired(p_retain_days integer DEFAULT 7, p_abandon_days integer DEFAULT 180)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_uid        uuid := app_private.my_tenant();
  v_my         text[] := app_private.my_clinics();
  v_min_cursor bigint;
  v_devices    int;
  n            int;
begin
  if auth.uid() is not null and app_private.my_clinics() is not null then
    raise exception 'clinic_forbidden' using errcode='42501'; end if;
  if v_uid is null then
    if auth.uid() is null then raise exception 'غير مصادَق'; end if;
    raise exception 'membership_revoked' using errcode = '42501';
  end if;

  select count(*), min(cursor_txid)
    into v_devices, v_min_cursor
    from public.device_sync_state
   where user_id = v_uid
     and last_seen_at > now() - make_interval(days => greatest(coalesce(p_abandon_days, 180), 1));

  delete from sync_rows
   where user_id = v_uid
     and _deleted = true
     and entity in ('appointments', 'queue', 'queue_patients')
     and updated_at <
         now() - make_interval(days => greatest(coalesce(p_retain_days, 7), 7))
     and (v_devices = 0 or txid < coalesce(v_min_cursor, 0))
     and (v_my is null or app_private.can_see_row(entity, id, clinic_id, payload));

  get diagnostics n = row_count;

  return jsonb_build_object(
    'purged', n,
    'active_devices', v_devices,
    'min_cursor', v_min_cursor
  );
end;
$function$
;


-- The live SQL bodies below were inspected before replacing their read relation.

-- list_active_patients: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.list_active_patients(p_months integer DEFAULT 6, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 200)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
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
      from public.member_sync_rows s, cut
     where s.user_id = (select app_private.my_tenant())
       and s.entity in ('records', 'prosthetics')
       and s._deleted = false
       and (s.payload->>'date') >= cut.cutoff
  )
  select p.* from public.member_sync_rows p
   where p.user_id = (select app_private.my_tenant())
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
$function$
;
revoke all on function public.list_active_patients(integer,text,integer) from public,anon;
grant execute on function public.list_active_patients(integer,text,integer) to authenticated;

-- find_duplicate_phones: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.find_duplicate_phones()
 RETURNS TABLE(phone_norm text, patient_ids text[])
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select norm_phone(payload->>'phone'), array_agg(distinct id)
  from public.member_sync_rows
  where user_id = (select app_private.my_tenant()) and entity = 'patients' and _deleted = false
    and nullif(norm_phone(payload->>'phone'), '') is not null
  group by 1 having count(distinct id) > 1
$function$
;
revoke all on function public.find_duplicate_phones() from public,anon;
grant execute on function public.find_duplicate_phones() to authenticated;

-- fetch_entity_range: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.fetch_entity_range(p_entity text, p_from text, p_to text, p_after_date text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO ''
AS $function$
  SELECT s.*
    FROM app_private.fetch_date_page_keys(
      CASE WHEN p_entity IN ('records','prosthetics','expenses','debts','appointments')
           THEN p_entity ELSE NULL END,
      coalesce(p_from,''), coalesce(p_to,'9999-12-31'),
      p_after_date, p_after_id,
      greatest(1,least(coalesce(p_limit,1000),2000)), true,
      true, NULL, false, true, false) k
    CROSS JOIN LATERAL (
      SELECT r.* FROM public.member_sync_rows r
       WHERE r.user_id = k.row_user_id
         AND r.entity = k.row_entity AND r.id = k.row_id
       OFFSET 0
    ) s
   ORDER BY k.row_date,k.row_id;
$function$
;
revoke all on function public.fetch_entity_range(text,text,text,text,text,integer) from public,anon;
grant execute on function public.fetch_entity_range(text,text,text,text,text,integer) to authenticated;

-- fetch_patient_history_v2: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.fetch_patient_history_v2(p_key text, p_name text, p_after_txid bigint DEFAULT NULL::bigint, p_after_entity text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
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
  v_clinics := app_private.my_clinics();

  -- M4: كلُّ OR مفصولٌ إلى فروع UNION ALL **مفصولةِ المجموعات** (لا تكرار): كلُّ فرعٍ يطابق فهرسه
  -- الجزئيّ ويتوقّف عند LIMIT بترتيب (txid, id). الفرعُ الثاني يستثني ما طابقه الأوّل
  -- (`v_key is null or … is distinct from v_key`) فلا صفَّ يظهر مرّتين؛ وranked يحذف أيَّ تكرارٍ
  -- متبقٍّ بـ (entity, id) احتياطاً (dedupe by id).
  with page as (
    (select s.*
        from public.member_sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients'
         and s.id = v_key
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
         and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    (select s.*
        from public.member_sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients'
         and (v_key is null or s.id <> v_key)
         and nullif(trim(s.payload ->> 'name'), '') = v_nm
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
         and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from public.member_sync_rows s
        where s.user_id = v_tenant
          and s.entity = e.ent
         
          and nullif(trim(s.payload ->> 'patient_id'), '') = v_key
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
          and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from public.member_sync_rows s
        where s.user_id = v_tenant
          and s.entity = e.ent
         
          and nullif(trim(s.payload ->> 'patient_name'), '') = v_nm
          and (v_key is null
               or nullif(trim(s.payload ->> 'patient_id'), '') is distinct from v_key)
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
          and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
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

  return jsonb_build_object('rows', v_rows, 'has_more', v_more,
                            'next', case when v_more then v_next else null end);
end
$function$
;
revoke all on function public.fetch_patient_history_v2(text,text,bigint,text,text,integer) from public,anon;
grant execute on function public.fetch_patient_history_v2(text,text,bigint,text,text,integer) to authenticated;

-- search_patients_v2: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.search_patients_v2(p_q text, p_after_bucket integer DEFAULT NULL::integer, p_after_key text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 20)
 RETURNS TABLE(id text, name text, file_code text, clinic_id text, bucket integer, sort_key text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_tenant   uuid := app_private.my_tenant();
  v_trimmed  text := btrim(coalesce(p_q, ''));
  v_qlen     integer := char_length(v_trimmed);
  v_nq       text := public.norm_name(p_q);
  v_dq       text := public.norm_phone(p_q);
  v_cq       text := upper(v_trimmed);
  v_nq_esc   text;
  v_dq_esc   text;
  v_cq_esc   text;
  v_is_phone boolean;
  v_lim      integer := greatest(1, least(coalesce(p_limit, 20), 50));
  v_hi_c     text;
begin
  if v_tenant is null or v_qlen < 2 then
    return;
  end if;

  v_nq_esc   := replace(replace(replace(v_nq, '\', '\\'), '%', '\%'), '_', '\_');
  v_dq_esc   := replace(replace(replace(v_dq, '\', '\\'), '%', '\%'), '_', '\_');
  v_cq_esc   := replace(replace(replace(v_cq, '\', '\\'), '%', '\%'), '_', '\_');
  v_is_phone := (v_trimmed ~ '^[0-9٠-٩۰-۹ +()./-]+$') and char_length(v_dq) >= 3;
  v_hi_c     := v_cq || chr(1114111);

  return query
  with
  exact_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      coalesce(s.clinic_id::text, '')            as h_clinic,
      0                                          as r_bucket,
      public.norm_name(s.payload ->> 'name')     as r_sort_key
    from public.member_sync_rows s
    where (p_after_bucket is null or p_after_bucket <= 0)
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') = v_nq)
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') = v_dq)
        or (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") = v_cq)
      )
      and (p_after_bucket is null or p_after_bucket < 0
           or (public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C")
              > (p_after_key collate "C", p_after_id collate "C"))
    order by public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C"
    limit v_lim
  ),
  prefix_file_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      coalesce(s.clinic_id::text, '')            as h_clinic,
      1                                          as r_bucket,
      public.norm_name(s.payload ->> 'name')     as r_sort_key
    from public.member_sync_rows s
    where (p_after_bucket is null or p_after_bucket <= 1)
      and v_cq <> ''
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") ~>=~ v_cq
      and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") ~<=~ v_hi_c
      and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") like v_cq_esc || '%' escape '\'
      and not (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') = v_nq)
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') = v_dq)
        or (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") = v_cq
      )
      and (p_after_bucket is null or p_after_bucket < 1
           or (public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C")
              > (p_after_key collate "C", p_after_id collate "C"))
    order by public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C"
    limit v_lim
  ),
  prefix_name_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      coalesce(s.clinic_id::text, '')            as h_clinic,
      1                                          as r_bucket,
      public.norm_name(s.payload ->> 'name')     as r_sort_key
    from public.member_sync_rows s
    where (p_after_bucket is null or p_after_bucket <= 1)
      and v_nq <> ''
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and public.norm_name(s.payload ->> 'name') like '%' || v_nq_esc || '%' escape '\'
      and (public.norm_name(s.payload ->> 'name') like v_nq_esc || '%' escape '\'
           or ' ' || public.norm_name(s.payload ->> 'name') like '% ' || v_nq_esc || '%' escape '\')
      and not (
        public.norm_name(s.payload ->> 'name') = v_nq
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') = v_dq)
        or (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") = v_cq)
      )
      and (p_after_bucket is null or p_after_bucket < 1
           or (public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C")
              > (p_after_key collate "C", p_after_id collate "C"))
    order by public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C"
    limit v_lim
  ),
  prefix_b as (
    select distinct on (u.h_id) u.*
      from (
        select * from prefix_file_b
        union all
        select * from prefix_name_b
      ) u
     order by u.h_id, u.r_sort_key collate "C"
  ),
  prefix_lim as (
    select * from prefix_b
     order by r_sort_key collate "C", h_id collate "C"
     limit v_lim
  ),
  contains_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      coalesce(s.clinic_id::text, '')            as h_clinic,
      2                                          as r_bucket,
      public.norm_name(s.payload ->> 'name')     as r_sort_key
    from public.member_sync_rows s
    where (p_after_bucket is null or p_after_bucket <= 2)
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') like '%' || v_nq_esc || '%' escape '\')
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') like '%' || v_dq_esc || '%' escape '\')
      )
      -- استبعادُ الدلوين 0 و 1
      and not (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') = v_nq)
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') = v_dq)
        or (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") like v_cq_esc || '%' escape '\')
        or (v_nq <> '' and (public.norm_name(s.payload ->> 'name') like v_nq_esc || '%' escape '\'
                            or ' ' || public.norm_name(s.payload ->> 'name') like '% ' || v_nq_esc || '%' escape '\'))
      )
      and (p_after_bucket is null or p_after_bucket < 2
           or (public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C")
              > (p_after_key collate "C", p_after_id collate "C"))
    order by public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C"
    limit v_lim
  ),
  fuzzy_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      coalesce(s.clinic_id::text, '')            as h_clinic,
      3                                          as r_bucket,
      -- ترميزُ (1 - similarity) بأصفارٍ بادئةٍ يحفظ ترتيب similarity DESC داخل sort_key:
      -- الأعلى تشابهاً يحصل على sort_key أصغر فلا يُفسده الترتيب التصاعدي الخارجي!
      lpad((1000000 - least(1000000, greatest(0,
            round(similarity(public.norm_name(s.payload ->> 'name'), v_nq) * 1000000)::int)))::text, 7, '0')
        || ':' || public.norm_name(s.payload ->> 'name') as r_sort_key
    from public.member_sync_rows s
    where (p_after_bucket is null or p_after_bucket <= 3)
      and char_length(v_nq) >= 3
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and public.norm_name(s.payload ->> 'name') % v_nq
      and similarity(public.norm_name(s.payload ->> 'name'), v_nq) >= 0.3
      and not (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') like '%' || v_nq_esc || '%' escape '\')
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') like '%' || v_dq_esc || '%' escape '\')
        or (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") like v_cq_esc || '%' escape '\')
      )
    order by similarity(public.norm_name(s.payload ->> 'name'), v_nq) desc,
             public.norm_name(s.payload ->> 'name') collate "C",
             s.id collate "C"
    limit 200
  ),
  all_buckets as (
    select * from exact_b
    union all
    select * from prefix_lim
    union all
    select * from contains_b
    union all
    select * from fuzzy_b
  )
  select
    a.h_id       as id,
    a.h_name     as name,
    a.h_fc       as file_code,
    a.h_clinic   as clinic_id,
    a.r_bucket   as bucket,
    a.r_sort_key as sort_key
  from all_buckets a
  where p_after_bucket is null
     or (a.r_bucket, a.r_sort_key collate "C", a.h_id collate "C")
        > (p_after_bucket, p_after_key collate "C", p_after_id collate "C")
  order by a.r_bucket, a.r_sort_key collate "C", a.h_id collate "C"
  limit v_lim;
end
$function$
;
revoke all on function public.search_patients_v2(text,integer,text,text,integer) from public,anon;
grant execute on function public.search_patients_v2(text,integer,text,text,integer) to authenticated;

-- server_high_water: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.server_high_water()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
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
  v_clinics := app_private.my_clinics();
  select s.txid, s.server_seq into v_tx, v_sq
    from public.member_sync_rows s
   where s.user_id = v_tenant
     and (v_clinics is null
        or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
        or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
   order by s.txid desc, s.server_seq desc
   limit 1;
  return jsonb_build_object('max_txid', v_tx, 'max_server_seq', v_sq,
                            'safe', pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
end
$function$
;
revoke all on function public.server_high_water() from public,anon;
grant execute on function public.server_high_water() to authenticated;

-- fetch_patient_history: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.fetch_patient_history(p_patient_id text, p_limit integer DEFAULT 5000)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from public.member_sync_rows
  where user_id = (select app_private.my_tenant()) and _deleted = false
    and entity in ('records', 'prosthetics', 'debts', 'appointments', 'xrays')
    and payload->>'patient_id' = p_patient_id
  order by (payload->>'date') limit least(coalesce(p_limit, 5000), 50000)
$function$
;
revoke all on function public.fetch_patient_history(text,integer) from public,anon;
grant execute on function public.fetch_patient_history(text,integer) to authenticated;

-- search_patients_by_phone: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.search_patients_by_phone(p_phone text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from public.member_sync_rows
  where user_id = (select app_private.my_tenant()) and entity = 'patients' and _deleted = false
    and norm_phone(payload->>'phone') = nullif(norm_phone(p_phone), '')
$function$
;
revoke all on function public.search_patients_by_phone(text) from public,anon;
grant execute on function public.search_patients_by_phone(text) to authenticated;

-- pull_changes: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.pull_changes(p_lower bigint DEFAULT 0, p_page_txid bigint DEFAULT NULL::bigint, p_page_seq bigint DEFAULT 0, p_upto bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE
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
  v_clinics := app_private.my_clinics();
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.txid, t.server_seq), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT * FROM public.member_sync_rows
    WHERE user_id = v_tenant AND txid >= p_lower AND txid < v_safe
      AND (p_page_txid IS NULL OR txid > p_page_txid
           OR (txid = p_page_txid AND server_seq > p_page_seq))
      AND (v_clinics IS NULL
           OR app_private.can_see_row(entity, id, clinic_id, payload))
    ORDER BY txid, server_seq
    LIMIT least(coalesce(p_limit, 500), 2000)
  ) t;
  SELECT max_archived_txid INTO v_hor FROM public.archive_horizon WHERE user_id = v_tenant;
  RETURN jsonb_build_object('rows', v_rows, 'safe', v_safe,
                            'archive_horizon', coalesce(v_hor, 0),
    'horizon', coalesce((select min(cursor_txid) from public.device_sync_state
                          where user_id = v_tenant
                            and last_seen_at > now() - interval '30 days'), 0));
END $function$
;
revoke all on function public.pull_changes(bigint,bigint,bigint,bigint,integer) from public,anon;
grant execute on function public.pull_changes(bigint,bigint,bigint,bigint,integer) to authenticated;

-- search_patients_by_file_code: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.search_patients_by_file_code(p_code text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from public.member_sync_rows
   where user_id = (select app_private.my_tenant())
     and entity = 'patients'
     and _deleted = false
     -- مطابقةٌ تامّةٌ بعد تطبيعِ الحالة: العميلُ يطبّع الرقمَ (أرقامٌ عربيةٌ
     -- وشرطاتٌ وبادئةُ QR) ويرسله بأحرفٍ كبيرة، ويبقى `upper` هنا حرزاً
     -- من صفٍّ قديمٍ كُتب بأحرفٍ صغيرةٍ قبل التطبيع.
     and upper(nullif(trim(payload->>'file_code'), '')) = upper(nullif(trim(p_code), ''))
   limit 50
$function$
;
revoke all on function public.search_patients_by_file_code(text) from public,anon;
grant execute on function public.search_patients_by_file_code(text) to authenticated;

-- pull_tail: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.pull_tail(p_count integer)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from public.member_sync_rows
   where user_id = (select app_private.my_tenant())
   order by txid desc, server_seq desc
   limit least(greatest(coalesce(p_count, 1000), 1), 2000)
$function$
;
revoke all on function public.pull_tail(integer) from public,anon;
grant execute on function public.pull_tail(integer) to authenticated;

-- search_patients_by_name: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.search_patients_by_name(p_q text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with q as (
    select nullif(trim(coalesce(p_q, '')), '') as needle
  )
  select s.* from public.member_sync_rows s, q
   where q.needle is not null
     and s.user_id = (select app_private.my_tenant())
     and s.entity = 'patients'
     and s._deleted = false
     and s.payload->>'name' ilike '%' ||
         replace(replace(replace(q.needle, '\', '\\'), '%', '\%'), '_', '\_') ||
         '%' escape '\'
   order by s.txid desc
   limit 50
$function$
;
revoke all on function public.search_patients_by_name(text) from public,anon;
grant execute on function public.search_patients_by_name(text) to authenticated;

-- hot_window_watermark: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.hot_window_watermark()
 RETURNS bigint
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select coalesce(max(txid), 0)
    from public.member_sync_rows
   where user_id = (select app_private.my_tenant())
$function$
;
revoke all on function public.hot_window_watermark() from public,anon;
grant execute on function public.hot_window_watermark() to authenticated;

-- pull_hot_window: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.pull_hot_window(p_months integer DEFAULT 6, p_after_entity text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 500)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with cfg as (
    select
      least(greatest(coalesce(p_months, 6), 3), 24) as months,
      least(greatest(coalesce(p_limit, 500), 1), 1000) as lim
  ),
  cut as (
    select to_char(current_date - make_interval(months => (select months from cfg)),
                   'YYYY-MM-DD') as cutoff,
           to_char(current_date - interval '30 days', 'YYYY-MM-DD') as appt_cutoff,
           (select lim from cfg) as lim
  ),
  -- المرضى النشطون: من له سجل/تركيبة بتاريخ >= cutoff
  active_patients as (
    select distinct s.*
      from public.member_sync_rows s, cut
     where s.user_id = (select app_private.my_tenant())
       and s.entity = 'patients'
       and s._deleted = false
       and (
         exists (
           select 1 from public.member_sync_rows r, cut c2
            where r.user_id = (select app_private.my_tenant())
              and r.entity in ('records', 'prosthetics')
              and r._deleted = false
              and (r.payload->>'date') >= (select cutoff from cut)
              and (
                nullif(trim(r.payload->>'patient_id'), '') = s.id
                or nullif(trim(r.payload->>'patient_name'), '') = (s.payload->>'name')
              )
         )
       )
  ),
  -- الكيانات المرجعية كاملة (ليست مؤرخة)
  ref_entities as (
    select s.*
      from public.member_sync_rows s
     where s.user_id = (select app_private.my_tenant())
       and s.entity in ('settings', 'doctors', 'clinics', 'templates', 'prices')
       and s._deleted = false
  ),
  -- السجلات المؤرخة داخل النافذة
  dated_rows as (
    select s.*
      from public.member_sync_rows s, cut
     where s.user_id = (select app_private.my_tenant())
       and s.entity in ('records', 'prosthetics', 'xrays', 'expenses')
       and s._deleted = false
       and (s.payload->>'date') >= (select cutoff from cut)
  ),
  -- المواعيد: من قبل 30 يوماً فصاعداً
  appointments as (
    select s.*
      from public.member_sync_rows s, cut
     where s.user_id = (select app_private.my_tenant())
       and s.entity = 'appointments'
       and s._deleted = false
       and (s.payload->>'date') >= (select appt_cutoff from cut)
  ),
  -- الديون المفتوحة مهما كان عمرها
  open_debts as (
    select s.*
      from public.member_sync_rows s
     where s.user_id = (select app_private.my_tenant())
       and s.entity = 'debts'
       and s._deleted = false
       and coalesce(s.payload->>'status', '') <> 'paid'
  ),
  -- آباء الديون: المرضى والسجلات المرتبطة
  debt_parents as (
    select s.*
      from public.member_sync_rows s
     where s.user_id = (select app_private.my_tenant())
       and s._deleted = false
       and (
         -- المريض صاحب الدين
         (s.entity = 'patients' and s.id in (
           select distinct nullif(trim(d.payload->>'patient_id'), '')
             from open_debts d
            where nullif(trim(d.payload->>'patient_id'), '') is not null
         ))
         or
         -- السجل أو التركيبة المرتبطة بالدين
         (s.entity in ('records', 'prosthetics') and s.id in (
           select distinct nullif(trim(d.payload->>'record_id'), '')
             from open_debts d
            where nullif(trim(d.payload->>'record_id'), '') is not null
         ))
       )
  ),
  -- الاتحاد الكلي
  all_rows as (
    select * from ref_entities
    union
    select * from active_patients
    union
    select * from dated_rows
    union
    select * from appointments
    union
    select * from open_debts
    union
    select * from debt_parents
  )
  select all_rows.*
    from all_rows, cut
   where (p_after_entity is null or p_after_id is null
          or (all_rows.entity, all_rows.id) > (p_after_entity, p_after_id))
   order by all_rows.entity, all_rows.id
   limit (select lim from cut)
$function$
;
revoke all on function public.pull_hot_window(integer,text,text,integer) from public,anon;
grant execute on function public.pull_hot_window(integer,text,text,integer) to authenticated;

-- bootstrap_window: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.bootstrap_window(p_since date, p_phase integer DEFAULT 0, p_after_a text DEFAULT NULL::text, p_after_b text DEFAULT NULL::text, p_hw bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 1000, p_appt_since date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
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
  v_clinics := app_private.my_clinics();

  v_hw := coalesce(p_hw, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  if p_hw is null then
    select s.txid, s.server_seq into v_maxtx, v_maxseq
      from public.member_sync_rows s
     where s.user_id = v_tenant
       and (v_clinics is null
            or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
            or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
     order by s.txid desc, s.server_seq desc
     limit 1;
  end if;

  if v_phase = 0 and p_after_a is null and p_after_b is null then
    select max((substring(upper(btrim(coalesce(s.payload ->> 'file_code', ''))) from '([0-9]{1,9})'))::bigint)
      into v_maxfc
      from public.member_sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'patients'
       and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") ~>~ '';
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
        join raw_ids p on p.id = s.id
       where s.user_id = $1 and s.entity = 'patients' and not s._deleted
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

  if v_phase = 13 then
    v_proj := 'jsonb_set(to_jsonb(r) - ''_ka'' - ''_kb'' - ''_k_rn'', ''{payload}'', coalesce(r.payload, ''{}''::jsonb) - ''thumbnail_data'')';
  else
    v_proj := 'to_jsonb(r) - ''_ka'' - ''_kb'' - ''_k_rn''';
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
          to_char(coalesce(p_appt_since, p_since), 'YYYY-MM-DD');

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
$function$
;
revoke all on function public.bootstrap_window(date,integer,text,text,bigint,integer,date) from public,anon;
grant execute on function public.bootstrap_window(date,integer,text,text,bigint,integer,date) to authenticated;

-- fetch_patient_history: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.fetch_patient_history(p_key text, p_name text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with k as (
    select nullif(trim(coalesce(p_key, '')), '') as key,
           nullif(trim(coalesce(p_name, '')), '') as nm
  )
  select s.* from public.member_sync_rows s, k
   where (k.key is not null or k.nm is not null)
     and s.user_id = (select app_private.my_tenant())
     and s.entity in ('patients', 'records', 'prosthetics', 'debts',
                      'appointments', 'xrays', 'queue_patients')
     and ((s.entity = 'patients'
           and (s.id = k.key or nullif(trim(s.payload->>'name'), '') = k.nm))
          or (s.entity <> 'patients'
           and (nullif(trim(s.payload->>'patient_id'), '') = k.key
                or nullif(trim(s.payload->>'patient_name'), '') = k.nm)))
   order by s.txid desc
   limit 2000
$function$
;
revoke all on function public.fetch_patient_history(text,text) from public,anon;
grant execute on function public.fetch_patient_history(text,text) to authenticated;

-- search_patients_paged: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.search_patients_paged(p_q text, p_kind text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 25)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 SECURITY DEFINER
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with q as (
    select
      public.norm_name(p_q)                    as nq,
      nullif(public.norm_phone(p_q), '')       as dq,
      upper(btrim(coalesce(p_q, '')))          as cq
  ),
  qq as (
    select
      nq, dq, cq,
      replace(replace(replace(nq, '\', '\\'), '%', '\%'), '_', '\_') as nq_esc,
      replace(replace(replace(cq, '\', '\\'), '%', '\%'), '_', '\_') as cq_esc
    from q
  )
  select s.*
  from public.member_sync_rows s, qq
  where s.user_id = (select app_private.my_tenant())
    and s.entity = 'patients'
    and s._deleted = false
    and (p_after_id is null or s.id > p_after_id)
    and (
      (p_kind = 'phone'
         and qq.dq is not null
         and public.norm_phone(s.payload->>'phone') = qq.dq)
      or
      (p_kind = 'file'
         and qq.cq <> ''
         and upper(coalesce(s.payload->>'file_code', ''))
             like qq.cq_esc || '%' escape '\')
      or
      (p_kind = 'name'
         and qq.nq <> ''
         and public.norm_name(s.payload->>'name')
             like '%' || qq.nq_esc || '%' escape '\')
    )
  order by s.id
  limit greatest(1, least(coalesce(p_limit, 25), 50));
$function$
;
revoke all on function public.search_patients_paged(text,text,text,integer) from public,anon;
grant execute on function public.search_patients_paged(text,text,text,integer) to authenticated;

-- fetch_entity_month: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.fetch_entity_month(p_entity text, p_month text, p_limit integer DEFAULT 5000)
 RETURNS SETOF sync_rows
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  v_lim integer := least(coalesce(p_limit, 5000), 20000);
  v_lo text;
  v_hi text;
BEGIN
  IF p_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
     AND left(p_month, 4) <> '0000' AND p_month <> '9999-12' THEN
    v_lo := p_month;
    v_hi := to_char(to_date(p_month || '-01', 'YYYY-MM-DD') + interval '1 month', 'YYYY-MM');
  END IF;
  RETURN QUERY
    SELECT s.*
      FROM app_private.fetch_date_page_keys(
        p_entity, v_lo, v_hi, NULL, NULL, v_lim, false,
        false, p_month, true, false, false) k
      CROSS JOIN LATERAL (
        SELECT r.* FROM public.member_sync_rows r
         WHERE r.user_id = k.row_user_id
           AND r.entity = k.row_entity AND r.id = k.row_id
         OFFSET 0
      ) s
     ORDER BY k.row_date, k.row_id;
END
$function$
;
revoke all on function public.fetch_entity_month(text,text,integer) from public,anon;
grant execute on function public.fetch_entity_month(text,text,integer) to authenticated;

-- fetch_entity_range_v2: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.fetch_entity_range_v2(p_entity text, p_from text, p_to text, p_after_date text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000, p_include_deleted boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO ''
AS $function$
DECLARE
  v_tenant uuid;
  v_lim integer := least(greatest(coalesce(p_limit,1000),1),2000);
  v_rows jsonb;
  v_more boolean;
  v_next jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'fetch_entity_range_v2: not authenticated' USING ERRCODE = '28000';
  END IF;
  v_tenant := app_private.my_tenant();
  IF v_tenant IS NULL THEN
    RETURN jsonb_build_object('error','membership_revoked','rows','[]'::jsonb,
                             'has_more',false,'next',NULL);
  END IF;
  IF p_entity IS NULL OR p_entity NOT IN ('records','prosthetics','expenses','debts','appointments') THEN
    RETURN jsonb_build_object('rows','[]'::jsonb,'has_more',false,'next',NULL);
  END IF;
  WITH page AS (
    SELECT s.*,k.row_date AS _k_date
      FROM app_private.fetch_date_page_keys(
        p_entity, coalesce(p_from,''), coalesce(p_to,'9999-12-31'),
        coalesce(p_after_date,''), coalesce(p_after_id,''), v_lim+1,
        coalesce(p_include_deleted,true), false, NULL, false, true) k
      CROSS JOIN LATERAL (
        SELECT r.* FROM public.member_sync_rows r
         WHERE r.user_id = k.row_user_id
           AND r.entity = k.row_entity AND r.id = k.row_id
         OFFSET 0
      ) s
  ), ranked AS (
    SELECT p.*,row_number() OVER (ORDER BY p._k_date,p.id) AS _k_rn FROM page p
  )
  SELECT coalesce(jsonb_agg(to_jsonb(r)-'_k_rn'-'_k_date' ORDER BY r._k_rn)
                    FILTER (WHERE r._k_rn<=v_lim),'[]'::jsonb),
         count(*)>v_lim,
         (array_agg(jsonb_build_object('date',r._k_date,'id',r.id))
            FILTER (WHERE r._k_rn=v_lim))[1]
    INTO v_rows,v_more,v_next FROM ranked r;
  RETURN jsonb_build_object('rows',v_rows,'has_more',v_more,
                           'next',CASE WHEN v_more THEN v_next ELSE NULL END);
END
$function$
;
revoke all on function public.fetch_entity_range_v2(text,text,text,text,text,integer,boolean) from public,anon;
grant execute on function public.fetch_entity_range_v2(text,text,text,text,text,integer,boolean) to authenticated;

-- pull_changes_v2: visibility + projection are applied before LIMIT.
CREATE OR REPLACE FUNCTION public.pull_changes_v2(p_lower bigint DEFAULT 0, p_page_txid bigint DEFAULT NULL::bigint, p_page_seq bigint DEFAULT 0, p_upto bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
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
  v_clinics := app_private.my_clinics();
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);

  if p_page_txid is null then
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select * from public.member_sync_rows
         where user_id = v_tenant
           and txid >= coalesce(p_lower, 0) and txid < v_safe
           and (v_clinics is null
                or (entity <> 'settings' and clinic_id = any (v_clinics))
                or app_private.can_see_row(entity, id, clinic_id, payload))
         order by txid, server_seq
         limit v_lim
      ) t;
  else
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select * from public.member_sync_rows
         where user_id = v_tenant
           and txid >= greatest(coalesce(p_lower, 0), p_page_txid) and txid < v_safe
           and (txid, server_seq) > (p_page_txid, coalesce(p_page_seq, 0))
           and (v_clinics is null
                or (entity <> 'settings' and clinic_id = any (v_clinics))
                or app_private.can_see_row(entity, id, clinic_id, payload))
         order by txid, server_seq
         limit v_lim
      ) t;
  end if;

  select max_archived_txid into v_hor from public.archive_horizon where user_id = v_tenant;

  select coalesce(min(cursor_txid), 0)
    into v_horizon
    from public.device_sync_state
   where user_id = v_tenant
     and last_seen_at > now() - interval '180 days';

  if v_horizon > 0 then
    select coalesce((
      select s.server_seq
        from public.member_sync_rows s
       where s.user_id = v_tenant
         and s.txid < v_horizon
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
$function$
;
revoke all on function public.pull_changes_v2(bigint,bigint,bigint,bigint,integer) from public,anon;
grant execute on function public.pull_changes_v2(bigint,bigint,bigint,bigint,integer) to authenticated;

-- Key lookup cannot reveal an unauthorized id/date before a projected row join.
CREATE OR REPLACE FUNCTION app_private.fetch_date_page_keys(p_entity text, p_from text, p_to text, p_after_date text, p_after_id text, p_limit integer, p_include_deleted boolean, p_to_inclusive boolean DEFAULT false, p_prefix text DEFAULT NULL::text, p_match_prefix boolean DEFAULT false, p_nonempty_date boolean DEFAULT true, p_force_visibility boolean DEFAULT true)
 RETURNS TABLE(row_user_id uuid, row_entity text, row_id text, row_date text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET enable_sort TO 'off'
AS $function$
DECLARE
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
  v_clinics := app_private.my_clinics();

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
  IF v_clinics IS NOT NULL AND
     (coalesce(p_force_visibility, true)
      OR current_setting('role', true) IS DISTINCT FROM 'service_role') THEN
    -- Exact current SELECT policy, including shared patients and special settings.
    v_sql := v_sql || ' AND app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload)';
  END IF;
  v_sql := v_sql || ' ORDER BY s.payload->>''date'', s.id LIMIT $7';
  RETURN QUERY EXECUTE v_sql
    USING v_tenant, p_entity, p_from, p_to, p_after_date,
          coalesce(p_after_id, ''), v_limit, p_prefix;
END
$function$
;

CREATE OR REPLACE FUNCTION public.account_config_probe()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid     uuid := (select app_private.my_tenant());   -- P10: المستأجر
  v_my      text[] := (select app_private.my_clinics()); -- NULL = كلُّ العيادات
  v_name    text;
  v_clinics jsonb;
  v_step    text;
  v_rows    int := 0;
  v_ok      boolean;
begin
  if app_private.my_clinics() is not null then
    if app_private.my_tenant() is null then
      raise exception 'membership_revoked' using errcode='42501'; end if;
    return jsonb_build_object(
      'configured',true,'center_name','',
      'clinics',to_jsonb(app_private.my_clinics()),
      'clinic_count',cardinality(app_private.my_clinics()),
      'setup_step','3','settings_rows',0,'server_time',now());
  end if;
  if v_uid is null then
    if (select auth.uid()) is null then
      raise exception 'not authenticated' using errcode = '28000';
    end if;
    raise exception 'membership_revoked' using errcode = '42501';
  end if;

  -- اسم المركز: صفُّ الورقة المستقل أولاً (مصدرُ الحقيقة بعد v30)، ثم
  -- الكتلة القديمة تراجعاً لحسابٍ لم يُكتب منه شيءٌ بعد الترقية.
  select coalesce(
      (select nullif(btrim(s.payload->'value'->>'v'), '')
         from public.member_sync_rows s
        where s.user_id = v_uid and s.entity = 'settings'
          and s.id = 'cfg:s:centerName'
          and coalesce(s._deleted, false) = false
          and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))),
      (select nullif(btrim(s.payload->'value'->>'centerName'), '')
         from public.member_sync_rows s
        where s.user_id = v_uid and s.entity = 'settings'
          and s.id = 'app.config'
          and coalesce(s._deleted, false) = false
          and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))))
    into v_name;

  v_clinics := coalesce(public.clinic_names(v_uid), '[]'::jsonb);

  select nullif(btrim(s.payload->'value'->>'v'), '')
    into v_step
    from public.member_sync_rows s
   where s.user_id = v_uid and s.entity = 'settings'
     and s.id = 'cfg:s:setupStep'
     and coalesce(s._deleted, false) = false
     and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload));
  if v_step is null then
    -- تراجعٌ للكتلة القديمة (حسابٌ كُتب قبل v30).
    select nullif(btrim(s.payload->'value'->>'setupStep'), '')
      into v_step
      from public.member_sync_rows s
     where s.user_id = v_uid and s.entity = 'settings'
       and s.id = 'app.config'
       and coalesce(s._deleted, false) = false
       and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload));
  end if;

  select count(*) into v_rows
    from public.member_sync_rows s
   where s.user_id = v_uid and s.entity = 'settings'
     and coalesce(s._deleted, false) = false
     and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload));

  v_ok := v_name is not null
      and v_name <> 'DENTSHINE'
      and v_name <> 'طب الأسنان الرقمي'
      and jsonb_array_length(v_clinics) > 0
      -- معالجٌ انقطع (خطوة 1 أو 2) ⇒ ليس مهيَّأً: يُستأنف لا يُتجاوز.
      and (v_step is null or coalesce((v_step)::numeric, 0) >= 3);

  return jsonb_build_object(
    'configured',    v_ok,
    'center_name',   coalesce(v_name, ''),
    'clinics',       v_clinics,
    'clinic_count',  jsonb_array_length(v_clinics),
    'setup_step',    v_step,
    -- عددُ صفوف الإعدادات: تشخيصٌ يميّز «حسابٌ فارغ تماماً» من «حسابٌ فيه
    -- إعداداتٌ لكن معالجه لم يُختم» — الأول جديدٌ حقاً والثاني يُستأنف.
    'settings_rows', v_rows,
    'server_time',   to_char(now() at time zone 'utc',
                             'YYYY-MM-DD"T"HH24:MI:SS"Z"')
  );
exception
  when invalid_text_representation then
    -- setupStep بقيمةٍ غير رقمية (بيانٌ تالف): نعامله كغائب لا كمانعٍ للدخول.
    return jsonb_build_object(
      'configured',   v_name is not null
                        and v_name <> 'DENTSHINE'
                        and v_name <> 'طب الأسنان الرقمي'
                        and jsonb_array_length(v_clinics) > 0,
      'center_name',  coalesce(v_name, ''),
      'clinics',      v_clinics,
      'clinic_count', jsonb_array_length(v_clinics),
      'setup_step',   null,
      'settings_rows', v_rows
    );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.my_membership()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare
  v_uid uuid := auth.uid();
  m     app_private.tenant_members%rowtype;
begin
  if v_uid is null then
    return jsonb_build_object('error', 'not_authenticated');
  end if;
  select * into m from app_private.tenant_members where user_id = v_uid;
  if not found then
    return jsonb_build_object(
      'tenant_id', v_uid, 'role', 'owner', 'clinics', null,
      'active', true, 'lease_days', null, 'last_renewed_at', null,
      'epoch', 0, 'permission_epoch', 0, 'permissions', '{"patients_records":true,"xrays":true,"finance":true,"inventory":true}'::jsonb, 'is_owner', true, 'server_now', now());
  end if;
  return jsonb_build_object(
    'tenant_id', m.tenant_id,
    'role', m.role,
    'clinics', case when m.role = 'admin' then null
                    else to_jsonb(coalesce(
                      (select array_agg(mc.clinic_id order by mc.clinic_id)
                         from app_private.member_clinics mc
                        where mc.user_id = v_uid), '{}'::text[])) end,
    'active', (m.active and m.revoked_at is null),
    'lease_days', m.lease_days,
    'last_renewed_at', m.last_renewed_at,
    'epoch', m.epoch,
    'permission_epoch', m.epoch,
    'permissions', case when m.role='admin' then '{"patients_records":true,"xrays":true,"finance":true,"inventory":true}'::jsonb else m.permissions end,
    'is_owner', false,
    'server_now', now());
end;
$function$
;

CREATE OR REPLACE FUNCTION public.renew_membership()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_n   int;
begin
  if v_uid is null then
    return jsonb_build_object('error', 'not_authenticated');
  end if;
  if not exists (select 1 from app_private.tenant_members where user_id = v_uid) then
    return public.my_membership();                  -- مالك: is_owner:true
  end if;
  update app_private.tenant_members
     set last_renewed_at = now()
   where user_id = v_uid and active and revoked_at is null;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return jsonb_build_object('error', 'membership_revoked', 'active', false,
                              'is_owner', false);
  end if;
  return public.my_membership();
end;
$function$
;

-- Both flags and clinic assignment changes invalidate the membership cache even
-- if changed by a trusted server path other than clinic-accounts.
create or replace function app_private.bump_permission_epoch()
returns trigger language plpgsql security definer set search_path=''
as $fn$ begin
 if new.permissions is distinct from old.permissions and new.epoch <= old.epoch then
   new.epoch := old.epoch + 1;
 end if;
 return new;
end $fn$;
drop trigger if exists bump_permission_epoch on app_private.tenant_members;
create trigger bump_permission_epoch before update on app_private.tenant_members
for each row execute function app_private.bump_permission_epoch();

create or replace function app_private.bump_assignment_epoch()
returns trigger language plpgsql security definer set search_path=''
as $fn$ begin
 if tg_op <> 'INSERT' then
   update app_private.tenant_members set epoch=epoch+1 where user_id=old.user_id;
 end if;
 if tg_op <> 'DELETE' and (tg_op='INSERT' or new.user_id is distinct from old.user_id) then
   update app_private.tenant_members set epoch=epoch+1 where user_id=new.user_id;
 end if;
 return null;
end $fn$;
drop trigger if exists bump_assignment_epoch on app_private.member_clinics;
create trigger bump_assignment_epoch after insert or update or delete on app_private.member_clinics
for each row execute function app_private.bump_assignment_epoch();

revoke all on public.sync_rows from public,anon,authenticated;
do $fn$ declare r record;
begin
 for r in select relid from pg_partition_tree('public.sync_rows'::regclass) loop
   execute format('revoke all on table %s from public,anon,authenticated',r.relid::regclass);
 end loop;
end $fn$;
revoke all on app_private.tenant_members,app_private.member_clinics from public,anon,authenticated;

-- No private implementation/function accepting another tenant can be called
-- directly by authenticated clients. Grant only identity-based policy helpers.
revoke all on function app_private.member_has_permission(text) from public,anon,authenticated;
revoke all on function app_private.my_clinics() from public,anon,authenticated;
revoke all on function app_private.can_see_row(text,text,text,jsonb) from public,anon,authenticated;
revoke all on function app_private.can_write_row(text,text,text,text) from public,anon,authenticated;
revoke all on function app_private.without_finance(jsonb) from public,anon,authenticated;
revoke all on function app_private.project_member_payload(text,text,jsonb) from public,anon,authenticated;
revoke all on function app_private.guard_clinic_sync_write() from public,anon,authenticated;
revoke all on function app_private.require_finance() from public,anon,authenticated;
revoke all on function app_private.bump_permission_epoch() from public,anon,authenticated;
revoke all on function app_private.bump_assignment_epoch() from public,anon,authenticated;
revoke all on function app_private.fetch_date_page_keys(text,text,text,text,text,integer,boolean,boolean,text,boolean,boolean,boolean) from public,anon,authenticated;
revoke all on function app_private.stored_clinic_of(uuid,text,text) from public,anon,authenticated;
revoke all on function app_private.stored_row_hidden(uuid,text,text) from public,anon,authenticated;
revoke all on function app_private.clinic_names_full(uuid) from public,anon,authenticated;
revoke all on function app_private.money_month_core(uuid,text,double precision) from public,anon,authenticated;
revoke all on function app_private.money_month_core_v2(uuid,text,double precision) from public,anon,authenticated;
revoke all on function app_private.money_month_uses_fb(uuid,text) from public,anon,authenticated;
grant execute on function app_private.member_has_permission(text), app_private.my_clinics(),
 app_private.can_see_row(text,text,text,jsonb),app_private.can_write_row(text,text,text,text),
 app_private.project_member_payload(text,text,jsonb) to authenticated;
revoke all on function public.my_membership(),public.renew_membership(),public.account_config_probe() from public,anon;
grant execute on function public.my_membership(),public.renew_membership(),public.account_config_probe() to authenticated;
notify pgrst,'reload schema';
commit;


