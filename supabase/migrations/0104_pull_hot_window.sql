-- ============================================================================
--  م481 / هجرة 0104 — الدالة الخادمية pull_hot_window (قراءةٌ فقط)
-- ============================================================================
--
--  ## الغرض
--  دالة واحدة تعطي الجهاز الجديد «الحاضر» كاملاً بصفحات keyset، بدل طلب
--  منفصل لكل مريض. النافذة: آخر N شهراً (افتراضي 6) + الديون المفتوحة
--  مهما كان عمرها + المواعيد القادمة + الكيانات المرجعية كاملة.
--
--  ## ما تُرجعه (اتحاد بلا تكرار، مرتب entity, id)
--  1. الكيانات المرجعية كاملة (ليست سجلاً سريرياً/مالياً مؤرخاً).
--  2. المرضى النشطون (منطق list_active_patients نفسه).
--  3. السجلات المؤرخة داخل النافذة (records/prosthetics/xrays/expenses).
--  4. المواعيد: من قبل 30 يوماً فصاعداً (الماضي القريب + القادمة).
--  5. الديون المفتوحة مهما كان عمرها + آباؤها (المريض + السجل/التركيبة).
--  6. التاريخ القديم للمرضى النشطين لا يُرجَع (يُجلب عند فتح الملف - ق3).
--  7. تُستبعد الصفوف المحذوفة (_deleted = true).
--
--  ## الأمان
--  INVOKER + فلتر user_id = auth.uid() (نفس نمط 0101).
--  revoke من anon، grant لـ authenticated.
--
--  ## التراجع
--  drop function public.pull_hot_window(...) يعيد الحال تماماً.
-- ============================================================================

create or replace function public.pull_hot_window(
  p_months integer default 6,
  p_after_entity text default null,
  p_after_id text default null,
  p_limit integer default 500
)
returns setof public.sync_rows
language sql
stable
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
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
      from public.sync_rows s, cut
     where s.user_id = auth.uid()
       and s.entity = 'patients'
       and s._deleted = false
       and (
         exists (
           select 1 from public.sync_rows r, cut c2
            where r.user_id = auth.uid()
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
      from public.sync_rows s
     where s.user_id = auth.uid()
       and s.entity in ('settings', 'doctors', 'clinics', 'templates', 'prices')
       and s._deleted = false
  ),
  -- السجلات المؤرخة داخل النافذة
  dated_rows as (
    select s.*
      from public.sync_rows s, cut
     where s.user_id = auth.uid()
       and s.entity in ('records', 'prosthetics', 'xrays', 'expenses')
       and s._deleted = false
       and (s.payload->>'date') >= (select cutoff from cut)
  ),
  -- المواعيد: من قبل 30 يوماً فصاعداً
  appointments as (
    select s.*
      from public.sync_rows s, cut
     where s.user_id = auth.uid()
       and s.entity = 'appointments'
       and s._deleted = false
       and (s.payload->>'date') >= (select appt_cutoff from cut)
  ),
  -- الديون المفتوحة مهما كان عمرها
  open_debts as (
    select s.*
      from public.sync_rows s
     where s.user_id = auth.uid()
       and s.entity = 'debts'
       and s._deleted = false
       and coalesce(s.payload->>'status', '') <> 'paid'
  ),
  -- آباء الديون: المرضى والسجلات المرتبطة
  debt_parents as (
    select s.*
      from public.sync_rows s
     where s.user_id = auth.uid()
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
$function$;

-- دالة العلامة المائية: آخر txid آمن للالتزام
create or replace function public.hot_window_watermark()
returns bigint
language sql
stable
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
  select coalesce(max(txid), 0)
    from public.sync_rows
   where user_id = auth.uid()
$function$;

-- الأمان
revoke execute on function public.pull_hot_window(integer, text, text, integer) from anon;
revoke execute on function public.pull_hot_window(integer, text, text, integer) from public;
grant execute on function public.pull_hot_window(integer, text, text, integer) to authenticated;
revoke execute on function public.hot_window_watermark() from anon;
revoke execute on function public.hot_window_watermark() from public;
grant execute on function public.hot_window_watermark() to authenticated;

-- إعادة تحميل المخطط
NOTIFY pgrst, 'reload schema';

-- ============================================================================
-- الشاهد الخادمي (إلزامي ولا يترك أثراً)
-- ============================================================================
DO $$
DECLARE
  v_test_user uuid := '00000000-0000-0000-0000-000000000001';
  v_other_user uuid := '00000000-0000-0000-0000-000000000002';
  v_count integer;
  v_first_entity text;
  v_first_id text;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_test_user::text)::text, true);

  -- تنظيف أي بقايا اختبار سابقة
  DELETE FROM public.sync_rows WHERE user_id IN (v_test_user, v_other_user);

  -- 1) دين مفتوح عمره 3 سنوات + مريضه
  INSERT INTO public.sync_rows (user_id, entity, id, payload, _deleted)
  VALUES
    (v_test_user, 'patients', 'pat-old-debt',
     '{"name": "مريض دين قديم"}'::jsonb, false),
    (v_test_user, 'debts', 'debt-3y',
     '{"patient_id": "pat-old-debt", "status": "open", "amount": 50000, "date": "2023-01-15"}'::jsonb, false);

  -- 2) سجل عمره 7 أشهر (خارج النافذة الافتراضية 6 أشهر)
  INSERT INTO public.sync_rows (user_id, entity, id, payload, _deleted)
  VALUES
    (v_test_user, 'records', 'rec-7m',
     '{"date": "2025-03-15", "patient_id": "pat-other"}'::jsonb, false);

  -- 3) صفوف مستخدم آخر (يجب ألا تُرجَع أبداً)
  INSERT INTO public.sync_rows (user_id, entity, id, payload, _deleted)
  VALUES
    (v_other_user, 'records', 'rec-other',
     '{"date": "2026-10-01"}'::jsonb, false);

  -- 4) سجل حديث داخل النافذة
  INSERT INTO public.sync_rows (user_id, entity, id, payload, _deleted)
  VALUES
    (v_test_user, 'records', 'rec-new',
     '{"date": "2026-10-10", "patient_id": "pat-new"}'::jsonb, false),
    (v_test_user, 'patients', 'pat-new',
     '{"name": "مريض جديد"}'::jsonb, false);

  -- التحقق 1: الدين المفتوح القديم يُرجَع مع مريضه
  SELECT count(*) INTO v_count
    FROM public.pull_hot_window(6, null, null, 500)
   WHERE id IN ('debt-3y', 'pat-old-debt');
  IF v_count != 2 THEN
    RAISE EXCEPTION 'FAIL: الدين المفتوح القديم أو مريضه لم يُرجَع (وجد %)', v_count;
  END IF;

  -- التحقق 2: السجل الذي عمره 7 أشهر لا يُرجَع
  SELECT count(*) INTO v_count
    FROM public.pull_hot_window(6, null, null, 500)
   WHERE id = 'rec-7m';
  IF v_count != 0 THEN
    RAISE EXCEPTION 'FAIL: سجل عمره 7 أشهر أُرجع وهو خارج النافذة';
  END IF;

  -- التحقق 3: صفوف المستخدم الآخر لا تُرجَع
  SELECT count(*) INTO v_count
    FROM public.pull_hot_window(6, null, null, 500)
   WHERE id = 'rec-other';
  IF v_count != 0 THEN
    RAISE EXCEPTION 'FAIL: عزل المستخدمين مكسور — أُرجعت صفوف مستخدم آخر';
  END IF;

  -- التحقق 4: keyset pagination — الصفحة الثانية تبدأ بعد الأولى بلا تكرار
  SELECT entity, id INTO v_first_entity, v_first_id
    FROM public.pull_hot_window(6, null, null, 1)
   LIMIT 1;

  SELECT count(*) INTO v_count
    FROM public.pull_hot_window(6, v_first_entity, v_first_id, 500)
   WHERE (entity, id) = (v_first_entity, v_first_id);
  IF v_count != 0 THEN
    RAISE EXCEPTION 'FAIL: keyset pagination تُعيد صفاً مكرراً';
  END IF;

  -- تنظيف: حذف كل صفوف الاختبار (لا يترك أثراً)
  DELETE FROM public.sync_rows WHERE user_id IN (v_test_user, v_other_user);

  RAISE EXCEPTION 'WITNESS_OK';
END $$;
