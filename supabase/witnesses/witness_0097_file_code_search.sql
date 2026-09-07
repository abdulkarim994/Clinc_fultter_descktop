-- ============================================================================
--  شاهدُ هجرة 0097 — البحثُ السحابيُّ برقمِ الملفّ
-- ============================================================================
--
--  ⚠️ **لم يُشغَّل — ينتظر موافقةَ المالك** على الهجرة (لا تعديلَ خادميٍّ ولا
--  كتابةً على الإنتاج بلا موافقةٍ منفصلة).
--
--  والكتلةُ كلُّها معاملةٌ واحدةٌ تنتهي **دائماً** بـ`raise exception` ⇒
--  **لا صفَّ يبقى** في الإنتاج، ولا معرّفَ مستخدمٍ يظهر في أيِّ تقرير.
--
--  ## ما يُثبته — خمسُ حالاتٍ لا واحدة
--
--   ① الرقمُ الصحيحُ يجد **صفَّ صاحبه**.
--   ② 🔴 **العزل**: مستخدمٌ آخرُ له نفسُ الرقم **لا يظهر** — وهذا أخطرُ
--      تأكيدٍ هنا: لو تسرّب لصار الرقمُ قناةَ قراءةٍ لملفّات عيادةٍ أخرى.
--   ③ **مطابقةٌ تامّة**: `1102AB` لا يُطابَق بـ`102AB` — التقريبُ يفتح ملفَّ
--      مريضٍ آخر.
--   ④ المحذوفُ (`_deleted`) لا يظهر.
--   ⑤ `null`/فراغٌ لا يطابق صفوفاً بلا رقم (وإلا أعاد الحسابَ كلَّه).
--
--  🔴 وانتحالُ الهويّة يلزمه **سطران**: بلا `set_config('role', ...)` تعمل
--  الكتلةُ كـ`postgres` **فتتجاوز RLS** — فيمرّ شاهدُ العزل زائفاً.

do $$
declare
  v_a  uuid := gen_random_uuid();
  v_b  uuid := gen_random_uuid();
  v_n  int;
begin
  -- مستخدمان اصطناعيّان (لازمان: `sync_rows.user_id` يشير إلى `auth.users`).
  insert into auth.users (id, instance_id, aud, role, email)
  values (v_a, '00000000-0000-0000-0000-000000000000', 'authenticated',
          'authenticated', 'w0097a@example.invalid'),
         (v_b, '00000000-0000-0000-0000-000000000000', 'authenticated',
          'authenticated', 'w0097b@example.invalid');

  -- صفوفُ اختبارٍ: الأعمدةُ الإلزاميةُ بلا افتراضيٍّ هي entity · id · _hlc.
  insert into public.sync_rows (user_id, entity, id, payload, _hlc, _deleted)
  values
    (v_a, 'patients', 'مريض-أ', '{"name":"مريض-أ","file_code":"102AB"}'::jsonb,
     '1700000000000:1', false),
    (v_a, 'patients', 'طويل',   '{"name":"طويل","file_code":"1102AB"}'::jsonb,
     '1700000000000:2', false),
    (v_a, 'patients', 'محذوف',  '{"name":"محذوف","file_code":"109ZZ"}'::jsonb,
     '1700000000000:3', true),
    (v_a, 'patients', 'بلا',    '{"name":"بلا"}'::jsonb,
     '1700000000000:4', false),
    (v_b, 'patients', 'مريض-ب', '{"name":"مريض-ب","file_code":"102AB"}'::jsonb,
     '1700000000000:5', false);

  -- ══ انتحالُ هويّة المستخدم (أ) — سطران لا سطر ══
  perform set_config('request.jwt.claims',
    json_build_object('sub', v_a, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- ① يجد صفَّ صاحبه
  select count(*) into v_n
    from public.search_patients_by_file_code('102AB');
  if v_n <> 1 then
    raise exception 'ASSERT 1: توقّعتُ صفّاً واحداً فوجدتُ %', v_n;
  end if;

  -- ② 🔴 العزل: صفُّ المستخدم (ب) بالرقم نفسِه لا يظهر
  select count(*) into v_n
    from public.search_patients_by_file_code('102AB')
   where id = 'مريض-ب';
  if v_n <> 0 then
    raise exception 'ASSERT 2: 🔴 تسريبٌ بين حسابين — ظهر صفُّ حسابٍ آخر';
  end if;

  -- ③ مطابقةٌ تامّة: الرقمُ الأطولُ لا يُطابَق
  select count(*) into v_n
    from public.search_patients_by_file_code('102AB')
   where id = 'طويل';
  if v_n <> 0 then
    raise exception 'ASSERT 3: مطابقةٌ تقريبيّةٌ ⇒ يُفتح ملفُّ مريضٍ آخر';
  end if;

  -- ④ المحذوفُ لا يظهر
  select count(*) into v_n
    from public.search_patients_by_file_code('109ZZ');
  if v_n <> 0 then
    raise exception 'ASSERT 4: ملفٌّ محذوفٌ ظهر في البحث';
  end if;

  -- ⑤ فراغٌ لا يطابق صفوفاً بلا رقم
  select count(*) into v_n
    from public.search_patients_by_file_code('');
  if v_n <> 0 then
    raise exception 'ASSERT 5: نصٌّ فارغٌ أعاد صفوفاً (%)', v_n;
  end if;

  -- لا صفَّ يبقى: المعاملةُ تُلغى بهذا الاستثناء دائماً.
  raise exception 'WITNESS_OK';
end $$;
