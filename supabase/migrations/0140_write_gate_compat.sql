-- 0140: align the sync RPC with the existing bounded completion window.
-- The decision is derived from the authenticated actor and tenant each time.
-- A caller-supplied GUC is never accepted as the licensing decision.
CREATE OR REPLACE FUNCTION app_private.write_license_state()
RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_claims text := current_setting('request.jwt.claims', true);
  v_tenant uuid;
  v_grace integer;
  v_exp timestamptz;
BEGIN
  IF v_claims IS NULL OR v_claims = '' THEN RETURN 'ok'; END IF;
  IF coalesce(v_claims::jsonb ->> 'role' = 'service_role', false) THEN
    RETURN 'ok';
  END IF;
  v_tenant := app_private.my_tenant();
  IF v_tenant IS NULL THEN
    IF auth.uid() IS NULL THEN
      RAISE EXCEPTION 'not authenticated' USING ERRCODE = '28000';
    END IF;
    RAISE EXCEPTION 'membership_revoked' USING ERRCODE = '42501';
  END IF;
  IF public.is_admin() OR public.license_allows_sync(v_tenant) THEN
    RETURN 'ok';
  END IF;
  v_grace := coalesce((SELECT (value ->> 'grace_write_days')::integer
                         FROM app_private.config WHERE key = 'gate'), 7);
  IF v_grace > 0 THEN
    -- A ban/freeze is an administrative block, never an expiry grace period.
    SELECT max(s.expires_at) INTO v_exp
      FROM public.subscriptions s
     WHERE s.user_id = v_tenant
       AND s.status IN ('active', 'trial', 'expired')
       AND s.expires_at <= now();
    IF v_exp IS NOT NULL AND now() <= v_exp + make_interval(days => v_grace) THEN
      RETURN 'grace';
    END IF;
  END IF;
  RAISE EXCEPTION 'subscription inactive: renew to sync (read/export remain available)'
    USING ERRCODE = '42501';
END;
$function$;
REVOKE ALL ON FUNCTION app_private.write_license_state() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_private.write_license_state() TO authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.assert_write_licensed()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  -- Refresh on every statement; do not retain a decision from earlier DML.
  PERFORM set_config('app_private.write_gate', app_private.write_license_state(), true);
  RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION app_private.assert_row_writable_in_grace()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_exp timestamptz;
  v_ms  bigint;
begin
  -- 🔴 المسارُ العاديُّ (مشترِكٌ سليمٌ أو خدمةٌ أو مسؤول): خروجٌ فوريٌّ
  -- بقراءةِ متغيّرٍ واحدة. والغيابُ يُعامَل معاملةَ `ok` لأنّ الحارسَ
  -- الجمليَّ يسبقُه حتماً ويكتبُه أبداً — فلا تغييرَ سلوكٍ لمن لا يمرُّ به.
  if coalesce(current_setting('app_private.write_gate', true), 'ok') <> 'grace' then
    if TG_OP = 'DELETE' then return OLD; end if;
    return NEW;
  end if;

  -- داخل النافذة: الحذفُ ليس إتماماً لعملٍ بدأ ⇒ يبقى ممنوعاً كما كان.
  -- Sync deletes are tombstone upserts, so TG_OP alone is insufficient.
  if TG_OP = 'DELETE' or coalesce(NEW._deleted, false) then
    raise exception 'subscription inactive: renew to sync (read/export remain available)'
      using errcode = '42501';
  end if;

  -- (أ) تعديلُ صفٍّ **موجودٍ على الخادم سلفاً** ⇒ إتمامٌ مسموح.
  --     (يغطّي «حضر» وأيَّ تعديلٍ لموعدٍ أو سجلٍّ قديم. والفحصُ
  --     بالوجود لا بـ`TG_OP` لأنّ المزامنةَ تصل بـupsert: المحفّزُ يراها
  --     INSERT ولو كان الصفُّ موجوداً.)
  if exists (select 1 from public.sync_rows s
              where s.user_id = NEW.user_id
                and s.entity  = NEW.entity
                and s.id      = NEW.id) then
    return NEW;
  end if;

  -- (ب) صفٌّ جديدٌ لكنّ **طابعَه قبل الانتهاء** ⇒ تفريغُ عملٍ أوفلاين.
  select max(s.expires_at) into v_exp
    from public.subscriptions s where s.user_id = NEW.user_id;
  v_ms := nullif(split_part(coalesce(NEW._hlc, ''), ':', 1), '')::bigint;
  if v_exp is not null and v_ms is not null
     and v_ms <= (extract(epoch from v_exp) * 1000)::bigint then
    return NEW;
  end if;

  raise exception 'subscription inactive: renew to sync (read/export remain available)'
    using errcode = '42501';
end;
$function$
;

CREATE OR REPLACE FUNCTION public.apply_changes(ops jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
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

CREATE OR REPLACE FUNCTION app_private.purge_account_data(p_uid uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_uid uuid := p_uid;
  v_claims text := current_setting('request.jwt.claims', true);
  v_sub text := current_setting('request.jwt.claim.sub', true);
  v_role text := current_setting('request.jwt.claim.role', true);
  t     text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '28000';
  END IF;

  -- Supabase permits the existing runtime set_config pattern, but rejects
  -- CREATE FUNCTION ... SET request.jwt.claims. Save and restore each request
  -- identity setting explicitly, including when cleanup raises an exception.
  BEGIN
    PERFORM set_config('request.jwt.claims', '', true);
    PERFORM set_config('request.jwt.claim.sub', '', true);
    PERFORM set_config('request.jwt.claim.role', '', true);

  -- م185 — أكواد التنشيط: تجريدٌ من الهوية لا حذفاً. حذفُ الصف يمحو سجلّ
  -- الترخيص عند الإدارة، وإعادةُ الكود صالحاً تفتح ثغرة تجربةٍ لا نهائية.
  IF to_regclass('public.activation_codes') IS NOT NULL THEN
    UPDATE public.activation_codes
       SET bound_user_id = NULL,
           bound_email   = NULL,
           note          = btrim(coalesce(note, '') || ' [حساب محذوف]'),
           updated_at    = now()
     WHERE bound_user_id = v_uid;
  END IF;

  -- Only the authenticated actor saved by the public wrapper is targeted.
  -- 🔴 عند إضافة أي جدول يحمل user_id: أضِفه هنا، أو اجعل مفتاحه الأجنبي
  --    ON DELETE CASCADE. حارس account_purge_gaps() أدناه يكشف النسيان.
  FOREACH t IN ARRAY ARRAY[
    'sync_rows',                      -- الشرائح تتبع الأصل بالتتالي
    'applied_ops',
    'device_cursors',
    'device_sync_state',
    'archive_log',
    'archive_horizon',
    'audit_log',
    -- B-11 (م366) — كان غائباً عن القائمة ولا FK ولا trigger يعوّض الإغفال،
    -- والحقولُ تشمل رسالةً وسياقاً ومكدَّساً ومعرّفَي مستخدمٍ وجهاز. وسجلُّ
    -- التدقيق admin_audit **لا يُحذف** (قرارُ التقرير صريح).
    'client_errors',
    -- م185 — بقايا مهاجرات قديمة تحمل بيانات مستخدمين (كانت تبقى بعد الحذف)
    '_bool_flags_backup_20260731',
    '_thumb_cleanup_backup_20260730'
  ] LOOP
    IF to_regclass('public.' || t) IS NOT NULL THEN
      EXECUTE format('DELETE FROM public.%I WHERE user_id = $1', t)
        USING v_uid;
    END IF;
  END LOOP;

  -- صفّ المستخدم أخيراً: يتتالى معه كل ما ارتبط به بـCASCADE.
  DELETE FROM auth.users WHERE id = v_uid;
  EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('request.jwt.claim.sub', coalesce(v_sub, ''), true);
    PERFORM set_config('request.jwt.claim.role', coalesce(v_role, ''), true);
    PERFORM set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    RAISE;
  END;

  PERFORM set_config('request.jwt.claim.sub', coalesce(v_sub, ''), true);
  PERFORM set_config('request.jwt.claim.role', coalesce(v_role, ''), true);
  PERFORM set_config('request.jwt.claims', coalesce(v_claims, ''), true);
END;
$function$
;

-- Only the public wrapper accepts an authenticated call. The private helper
-- runs cleanup with transaction-local maintenance claims, then restores the
-- original claims on return and on exceptions. The saved actor is the sole target.
REVOKE ALL ON FUNCTION app_private.purge_account_data(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
CREATE OR REPLACE FUNCTION public.delete_my_account()
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '28000';
  END IF;
  PERFORM app_private.purge_account_data(v_uid);
END;
$function$;
REVOKE ALL ON FUNCTION public.delete_my_account() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated;
NOTIFY pgrst, 'reload schema';
