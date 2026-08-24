-- ============================================================================
-- 0068 — م192/ب: العيادات النشطة والقراءة-فقط عند تخفيض الخطة
-- ============================================================================
--
--  المشكلة (تدقيق 2026-08-24): تخفيض الخطة (مثلاً 5 عيادات ← 1) كان يمرّ
--  صامتاً في activate_code، ثم يرفض حارسُ 0059 كتابةَ صفّ الإعدادات كله
--  (clinics_over_limit) — فتتعطل المزامنة بلا أي مسارٍ للمستخدم يحلّ حالته،
--  والبيانات رهينة.
--
--  التصميم (قرار المالك — لا حذف بيانات أبداً):
--   • المستخدم يختار عياداته النشطة ضمن الحد الجديد (نافذة إلزامية في
--     التطبيق)، والباقي يتحول **قراءةً فقط**: بياناته القديمة تُعرض وتُبحث
--     وتُزامَن نزولاً، ويُرفض أي إنشاء/تعديل/حذف فيه — على الخادم هنا
--     (دفاعٌ ضد عميلٍ معدَّل) وفي طبقة كتابة العميل (تجربة سليمة).
--   • القائمة النشطة تعيش في subscriptions.limits_override->'active_clinics'
--     (مصفوفة أسماء؛ اسم العيادة هو معرّفها في التطبيق) — فتصل العميلَ
--     تلقائياً عبر effective_features في حمولة verify_license، وتنجو من
--     تغيير الخطة (activate_code لا يمسّ limits_override بالتصميم).
--   • القراءة-فقط تسري فقط حين: عددُ عيادات الحساب > الحدّ الموجب
--     **والقائمة النشطة معيّنة**. ترقيةٌ تعيد الحدّ فوق العدد ⇒ تعود كل
--     العيادات للكتابة تلقائياً (القائمة تُتجاهَل بلا حاجة لمسحها).
--
--  ملاحظة تمثيل: صفوف السجلات/الديون تحمل العيادة في الحقل 'clinic'
--  (اسم نصي) بينما الأشعة في 'clinic_id' — الحارس يفحص **كليهما**.

-- ── ١) القائمة النشطة — نداء المستخدم (self) ────────────────────────────────
-- p_clinics: مصفوفة JSON من أسماء العيادات. تُقبل فقط إن كان عددُها ضمن
-- الحدّ الموجب. تمريرُ null أو [] يمسح القائمة (يلغي وضع القراءة-فقط).
create or replace function public.set_active_clinics(p_clinics jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_max   int;
  v_list  jsonb;
  v_n     int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  if p_clinics is null or jsonb_typeof(p_clinics) <> 'array'
     or jsonb_array_length(p_clinics) = 0 then
    v_list := null;
  else
    -- طهّر: نصوصٌ غير فارغة، بلا تكرار، بحدٍّ أقصى 64 عنصراً.
    select jsonb_agg(distinct t.v)
      into v_list
      from (
        select trim(both from e.value #>> '{}') as v
          from jsonb_array_elements(p_clinics) e
         limit 64
      ) t
     where t.v is not null and t.v <> '';
    v_n := coalesce(jsonb_array_length(v_list), 0);
    v_max := nullif(public.effective_features(v_uid)->>'max_clinics', '')::int;
    if v_max is not null and v_max > 0 and v_n > v_max then
      raise exception 'active_clinics_over_limit: % of %', v_n, v_max
        using errcode = 'P0001';
    end if;
    if v_n = 0 then v_list := null; end if;
  end if;

  update public.subscriptions
     set limits_override = case
           when v_list is null
             then coalesce(limits_override, '{}'::jsonb) - 'active_clinics'
           else coalesce(limits_override, '{}'::jsonb)
                  || jsonb_build_object('active_clinics', v_list)
         end,
         updated_at = now()
   where user_id = v_uid;

  if not found then
    raise exception 'no subscription' using errcode = 'P0001';
  end if;

  insert into public.admin_audit
    (actor, actor_email, action, target_user, target_email, detail)
  values (v_uid, (select email from auth.users where id = v_uid),
          'active_clinics_set', v_uid,
          (select email from auth.users where id = v_uid),
          jsonb_build_object('active_clinics', v_list, 'by', 'self'));

  return jsonb_build_object('active_clinics', v_list);
end;
$$;
revoke all on function public.set_active_clinics(jsonb) from public, anon;
grant execute on function public.set_active_clinics(jsonb) to authenticated;

-- ── ٢) القائمة النشطة — نداء اللوحة (admin) ─────────────────────────────────
-- «إضافة خيار من لوحة التحكم لتغيير العيادة النشطة لو احتاج المستخدم».
create or replace function public.admin_set_active_clinics(p_user uuid, p_clinics jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_actor  uuid := (select auth.uid());
  v_email  text := public._admin_guard();
  v_target text;
  v_list   jsonb;
begin
  if p_clinics is null or jsonb_typeof(p_clinics) <> 'array'
     or jsonb_array_length(p_clinics) = 0 then
    v_list := null;
  else
    select jsonb_agg(distinct t.v)
      into v_list
      from (
        select trim(both from e.value #>> '{}') as v
          from jsonb_array_elements(p_clinics) e
         limit 64
      ) t
     where t.v is not null and t.v <> '';
  end if;

  update public.subscriptions
     set limits_override = case
           when v_list is null
             then coalesce(limits_override, '{}'::jsonb) - 'active_clinics'
           else coalesce(limits_override, '{}'::jsonb)
                  || jsonb_build_object('active_clinics', v_list)
         end,
         updated_at = now()
   where user_id = p_user;

  if not found then
    raise exception 'no subscription for user' using errcode = 'P0001';
  end if;

  select email into v_target from auth.users where id = p_user;
  insert into public.admin_audit
    (actor, actor_email, action, target_user, target_email, detail)
  values (v_actor, v_email, 'active_clinics_set', p_user, v_target,
          jsonb_build_object('active_clinics', v_list, 'by', 'admin'));

  return jsonb_build_object('active_clinics', v_list);
end;
$$;
revoke all on function public.admin_set_active_clinics(uuid, jsonb) from public, anon;
grant execute on function public.admin_set_active_clinics(uuid, jsonb) to authenticated;

-- ── ٣) مجموعة القراءة-فقط لحساب (دالة مساعدة للحارس) ────────────────────────
-- تعيد مصفوفة أسماء العيادات القراءة-فقط، أو null حين لا يسري الوضع
-- (لا حدّ، أو العدد ضمن الحد، أو لا قائمة نشطة، أو الإجبار مطفأ).
create or replace function public.clinic_readonly_set(p_uid uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_enf     boolean := coalesce(
              (select (value->>'enforce_clinics')::boolean
                 from app_private.config where key = 'gate'), false);
  v_max     int := nullif(public.effective_features(p_uid)->>'max_clinics', '')::int;
  v_active  jsonb := public.effective_features(p_uid)->'active_clinics';
  v_all     jsonb;
  v_ro      jsonb;
begin
  if not v_enf or v_max is null or v_max <= 0
     or v_active is null or jsonb_typeof(v_active) <> 'array'
     or jsonb_array_length(v_active) = 0 then
    return null;
  end if;

  select payload->'value'->'clinics' into v_all
    from public.sync_rows
   where user_id = p_uid and entity = 'settings' and id = 'app.config'
     and coalesce(_deleted, false) = false;

  if v_all is null or jsonb_typeof(v_all) <> 'array'
     or jsonb_array_length(v_all) <= v_max then
    return null; -- ضمن الحد ⇒ لا قراءة-فقط
  end if;

  select jsonb_agg(t.v) into v_ro
    from (
      select e.value #>> '{}' as v
        from jsonb_array_elements(v_all) e
       where not exists (
         select 1 from jsonb_array_elements(v_active) a
          where trim(both from a.value #>> '{}') = trim(both from e.value #>> '{}')
       )
    ) t;
  return v_ro;
end;
$$;
revoke all on function public.clinic_readonly_set(uuid) from public, anon;
grant execute on function public.clinic_readonly_set(uuid) to authenticated;

-- ── ٤) apply_changes v3 — حارس العيادات يعي القائمة النشطة + صدّ الكتابة ────
-- منسوخة حرفياً من 0059 مع تغييرين معلَّمين بـ«م192/ب»:
--   (١) حارس العدد: حين توجد قائمة نشطة صالحة ضمن الحد يُسمح بصفّ إعداداتٍ
--       يتجاوز عددُ عياداته الحدَّ — الزائد قراءةٌ فقط لا حذف.
--   (٢) صدّ الكتابة: أي عملية لعيادةٍ قراءة-فقط تُرفض (upsert وdelete معاً).
CREATE OR REPLACE FUNCTION public.apply_changes(ops jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_uid     uuid := auth.uid();
  op        jsonb;
  v_opid    text; v_entity text; v_action text; v_id text; v_hlc text;
  v_payload jsonb; v_clinic text; v_origin text;
  cur       sync_rows%rowtype;
  fin       sync_rows%rowtype;
  did_apply boolean;
  results   jsonb := '[]'::jsonb;
  v_cc      int;
  v_guard   jsonb;
  v_ro      jsonb;             -- م192/ب: مجموعة القراءة-فقط (تُحسب مرة)
  v_ro_done boolean := false;  -- م192/ب: كسولةٌ — لا حساب إن لم يلزم
  v_active  jsonb;             -- م192/ب: القائمة النشطة لحارس العدد
  v_op_cl   text;              -- م192/ب: عيادة العملية الحالية
begin
  if v_uid is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  -- م135 — حارس الترخيص (المرحلة ٥): يمنع كتابة المزامنة لاشتراكٍ غير فعّال
  -- **حين يكون الإجبار مفعَّلاً فقط**.
  if not public.license_allows_sync(v_uid) then
    raise exception 'license: subscription inactive — activate to sync'
      using errcode = 'P0001';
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
      continue; -- malformed op; skip defensively
    end if;

    -- المرحلة ب — حارس عدد العيادات: صفّ الإعدادات app.config يحمل مصفوفة
    -- clinics. حين يتجاوز عددُها الحدَّ والمفتاح مفعّل تُرفض الدفعة كلها
    -- (عميلٌ سليم لا يرسل تجاوزاً لأن الواجهة تمنعه؛ فهذا صدٌّ لعميلٍ معدَّل).
    -- م192/ب: إلا حين توجد قائمة عياداتٍ نشطة صالحة ضمن الحد — عندها الزائد
    -- قراءةٌ فقط بالتصميم، وصفُّ الإعدادات يمرّ (لا تُحذف بيانات أحد).
    if v_entity = 'settings' and v_id = 'app.config' and v_action <> 'delete'
       and jsonb_typeof(v_payload->'value'->'clinics') = 'array' then
      v_cc := jsonb_array_length(v_payload->'value'->'clinics');
      v_active := public.effective_features(v_uid)->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(public.effective_features(v_uid)->>'max_clinics','')::int,
                      jsonb_array_length(v_active)) then
        null; -- م192/ب: قائمة نشطة صالحة ⇒ العدد الكلي يجوز أن يفوق الحد
      else
        v_guard := public.clinics_guard(v_uid, v_cc);
        if (v_guard->>'block')::boolean then
          raise exception 'clinics_over_limit: % of %',
            v_guard->>'count', v_guard->>'max' using errcode = 'P0001';
        end if;
      end if;
    end if;

    -- م192/ب — صدّ الكتابة لعيادة قراءة-فقط (upsert وdelete معاً).
    -- العيادة قد تسكن 'clinic' (السجلات/الديون) أو 'clinic_id' (الأشعة).
    v_op_cl := coalesce(nullif(trim(both from v_payload->>'clinic'), ''),
                        nullif(trim(both from v_payload->>'clinic_id'), ''),
                        nullif(trim(both from v_clinic), ''));
    if v_op_cl is not null and v_entity <> 'settings' then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_uid);
        v_ro_done := true;
      end if;
      if v_ro is not null and exists (
        select 1 from jsonb_array_elements(v_ro) r
         where trim(both from r.value #>> '{}') = v_op_cl
      ) then
        raise exception 'clinic_readonly: %', v_op_cl using errcode = 'P0001';
      end if;
    end if;

    -- م84 — قصّ الختم المستقبلي البعيد.
    v_hlc := public.hlc_clamp_future(v_hlc);
    if v_payload ? '_hlc' then
      v_payload := jsonb_set(v_payload, '{_hlc}', to_jsonb(v_hlc));
    end if;

    if v_opid is not null and exists (select 1 from applied_ops where op_id = v_opid) then
      select * into fin from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
      results := results || jsonb_build_object(
        'op_id', v_opid, 'entity', v_entity, 'id', v_id,
        'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'skipped', true);
      continue;
    end if;

    select * into cur from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
    did_apply := false;

    if not found
       or hlc_is_newer(v_hlc, cur._hlc)
       or (cur._hlc is distinct from public.hlc_clamp_future(cur._hlc)
           and v_hlc = public.hlc_clamp_future(v_hlc)) then
      insert into sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
      values (v_uid, v_entity, v_id, v_payload, v_clinic, v_hlc, (v_action = 'delete'), v_origin)
      on conflict (user_id, entity, id) do update
        set payload   = excluded.payload,
            clinic_id = excluded.clinic_id,
            _hlc      = excluded._hlc,
            _deleted  = excluded._deleted,
            _origin   = excluded._origin;
      did_apply := true;
    end if;

    if v_opid is not null then
      insert into applied_ops (user_id, op_id) values (v_uid, v_opid)
      on conflict (op_id) do nothing;
    end if;

    select * into fin from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
    results := results || jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'applied', did_apply);
  end loop;

  return jsonb_build_object('results', results);
end;
$function$;
