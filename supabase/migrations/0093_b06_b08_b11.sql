-- ============================================================================
--  0093 — B-06 + B-08 + B-11 (P2): الفشلُ باتجاه السماح · الاحتفاظ · الخصوصية
-- ============================================================================
--
--  المصدر: ملفُّ تسليم المالك الأمنيّ (2026-09-05)، البنودُ P2 الثلاثةُ التي
--  جذرُها واضحٌ وإصلاحُها محصور. الإذن: «الصلاحيةُ لكافة التعديلات».
--
--  B-06 — تفريغُ `active_clinics` كان يجعل الحراسةَ **غائبةً** لا صارمة.
--  B-08 — `purge_rows` تقبل صفرَ أيامٍ بلا فحصِ تقدّمِ أجهزة، بينما
--         `purge_expired` تفرض سبعةَ أيامٍ وفحصاً. والتطبيقُ **لا ينادي**
--         `purge_rows` إطلاقاً (جردةُ RPC: purge_expired وarchive_rows فقط)
--         ⇒ تُسحب من العميل، وتبقى أرضيتُها سبعةَ أيامٍ لأيِّ منادٍ داخليّ.
--  B-11 — `delete_my_account` لا ينظّف `client_errors` (رسالةٌ وسياقٌ ومكدَّسٌ
--         ومعرّفا مستخدمٍ وجهاز). و`admin_audit` **لا يُحذف** بقرار التقرير.
--
--  التراجع: إعادةُ الثلاثة من `live_defs/` +
--    grant execute on function public.purge_rows(jsonb, integer) to authenticated;

begin;

CREATE OR REPLACE FUNCTION public.set_active_clinics(p_clinics jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
    -- ══ B-06 (م366) — الفشلُ باتجاه السماح ═════════════════════════════════
    --  محوُ active_clinics كان يُنتج قائمةً فعّالةً غائبة، فيعيد
    --  clinic_readonly_set قيمةَ NULL ⇒ **لا حراسةَ إطلاقاً** وكلُّ العيادات
    --  قابلةٌ للتحرير على حسابٍ فوق حدِّه. والآن: التفريغُ مرفوضٌ **حين
    --  يكون الحسابُ فوق الحدّ** — ومعه مخرجٌ صريح (أرسِل قائمةً صالحة).
    --  وبقيةُ limits_override لا تُمسّ (شرطُ التقرير).
    v_max := nullif(public.effective_features(v_uid) ->> 'max_clinics', '')::int;
    if v_max is not null and v_max > 0 then
      v_n := coalesce(jsonb_array_length(public.clinic_names(v_uid)), 0);
      if v_n > v_max then
        raise exception
          'active_clinics_required: % clinics exceed the limit of % — send the list of clinics to keep active',
          v_n, v_max using errcode = 'P0001';
      end if;
    end if;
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
$function$
;

CREATE OR REPLACE FUNCTION public.purge_rows(p_ops jsonb, p_retain_days integer DEFAULT 7)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_cut    timestamptz := now() - make_interval(days => greatest(coalesce(p_retain_days, 7), 7));  -- B-08 (م366): أرضيةٌ سبعةُ أيام (كانت 0 ⇒ حذفُ شواهدَ يحتاجها جهازٌ متأخّر)
    v_purged jsonb := '[]'::jsonb;
      op       jsonb;
        v_entity text;
          v_id     text;
          begin
            for op in select * from jsonb_array_elements(coalesce(p_ops, '[]'::jsonb)) loop
                v_entity := op->>'entity';
                    v_id     := op->>'id';
                        if v_entity is null or v_id is null then
                              continue;
                                  end if;

                                      delete from sync_rows
                                           where user_id  = auth.uid()
                                                  and entity   = v_entity
                                                         and id       = v_id
                                                                and _deleted = true
                                                                       and updated_at < v_cut;

                                                                           if found then
                                                                                 v_purged := v_purged || jsonb_build_array(jsonb_build_object('entity', v_entity, 'id', v_id));
                                                                                     end if;
                                                                                       end loop;

                                                                                         return jsonb_build_object('purged', v_purged);
                                                                                         end;
                                                                                         $function$
;

CREATE OR REPLACE FUNCTION public.delete_my_account()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  t     text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '28000';
  END IF;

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

  -- بيانات المستدعي حصراً — user_id = auth.uid() في كل جدول.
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
END;
$function$
;

-- B-08 — مدخلٌ بديلٌ لا يستعمله التطبيق: يُسحب من العميل.
revoke execute on function public.purge_rows(jsonb, integer) from anon, authenticated, public;

insert into supabase_migrations.schema_migrations (version, name)
values ('0093', 'b06_b08_b11_failopen_retention_privacy')
on conflict (version) do nothing;

commit;
