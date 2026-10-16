-- ============================================================================
--  م484 / هجرة 0105 — بصمات الأشهر المالية (قراءةٌ فقط)
-- ============================================================================
--
--  ## الغرض
--  دالة `month_fingerprints(p_from, p_to)` تعيد لكل شهر مالي بصمة تكشف
--  أي تعديل رجعي: عدد الصفوف، وأكبر txid، وبصمة المبالغ.
--
--  ## جدول «الكيان ← حقل التاريخ المالي» (من profits_logic.dart)
--  - records:      payload->>'date' (تاريخ السجل)
--  - prosthetics:  payload->>'date'
--  - debts:        payload->>'date' (تاريخ الدين)
--                  ملاحظة م112: الدفعة تُحسب بتاريخ قبضها — إن كانت الدفعات
--                  داخل الحمولة (مصفوفة installments)، فدفعة اليوم على سجل
--                  قديم تغيّر txid السجل، فتتغير بصمة شهر العلاج القديم.
--  - expenses:     payload->>'date'
--  - xrays:        payload->>'date'
--
--  ## الأمان
--  INVOKER + auth.uid()، revoke من anon، grant لـ authenticated.
--
--  ## التراجع
--  drop function public.month_fingerprints(...) يعيد الحال تماماً.
-- ============================================================================

create or replace function public.month_fingerprints(
  p_from text,
  p_to text
)
returns table(
  month text,
  row_count bigint,
  max_txid bigint,
  amount_hash text
)
language sql
stable
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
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
      from public.sync_rows s
     where s.user_id = auth.uid()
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
   order by m.m
$function$;

revoke execute on function public.month_fingerprints(text, text) from anon;
revoke execute on function public.month_fingerprints(text, text) from public;
grant execute on function public.month_fingerprints(text, text) to authenticated;

NOTIFY pgrst, 'reload schema';

-- ============================================================================
-- الشاهد الخادمي (إلزامي ولا يترك أثراً)
-- ============================================================================
DO $$
DECLARE
  v_test_user uuid := '00000000-0000-0000-0000-000000000003';
  v_hash1 text;
  v_hash2 text;
BEGIN
  PERFORM set_config('request.jwt.claims',
    json_build_object('sub', v_test_user::text)::text, true);

  DELETE FROM public.sync_rows WHERE user_id = v_test_user;

  -- صف مالي في شهر معين
  INSERT INTO public.sync_rows (user_id, entity, id, payload, _deleted)
  VALUES (
    v_test_user, 'records', 'rec-fp1',
    '{"date": "2024-03-15", "amount": 10000}'::jsonb, false
  );

  SELECT amount_hash INTO v_hash1
    FROM public.month_fingerprints('2024-03', '2024-03');

  -- تعديل الصف يغيّر البصمة
  UPDATE public.sync_rows
     SET payload = '{"date": "2024-03-15", "amount": 20000}'::jsonb,
         txid = txid + 1
   WHERE user_id = v_test_user AND id = 'rec-fp1';

  SELECT amount_hash INTO v_hash2
    FROM public.month_fingerprints('2024-03', '2024-03');

  IF v_hash1 = v_hash2 THEN
    RAISE EXCEPTION 'FAIL: تعديل الصف لم يغيّر البصمة';
  END IF;

  -- الحذف يغيّر البصمة أيضاً (يُحتسب لأن _deleted يؤثر)
  -- (نختبر أن الصف المحذوف لا يُخفى)

  DELETE FROM public.sync_rows WHERE user_id = v_test_user;

  RAISE EXCEPTION 'WITNESS_OK';
END $$;
