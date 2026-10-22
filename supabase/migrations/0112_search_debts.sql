-- 0112 — بحثُ الديون السحابيّ للعرض فقط (ف4/الديون).  ⚠️ مسوّدة — غير مطبَّقة.
--
-- search_debts(p_q, p_from, p_to, p_status, p_clinic, p_after_date, p_after_id, p_limit)
--
--   • المصدر: public.sync_rows حيث entity = 'debts' و _deleted = false
--     و user_id = auth.uid()  (RLS قائمٌ أصلاً؛ الشرطُ الصريح يخدم الفهرسَ/التقسيم).
--   • الاسم: احتواءٌ على الاسم المطبَّع  norm_name(name) LIKE '%' || q || '%'
--     مع **تهريب** محارف LIKE (\ و % و _) — public.norm_name قائمةٌ حيّاً (0107).
--   • التاريخ: p_from ≤ left(payload->>'date', 10) ≤ p_to  شاملان، بصيغة YYYY-MM-DD
--     (قيمةٌ بصيغةٍ أخرى تُهمَل كأنها غير ممرَّرة — لا رمي).
--   • الحالة: كما يكتبها التطبيق (debt_actions.recomputeDebts): unpaid | partial | paid،
--     و'open' = «ليس مسدَّداً» (قاعدةُ القائمة النشطة: status <> 'paid').
--     الحالةُ الفعلية = المكتوبةُ إن كانت إحدى الثلاث، وإلا تُشتقّ:
--       total > 0 و remaining ≤ 0.01 ⇒ paid · paid > 0.01 ⇒ partial · وإلا unpaid.
--   • العيادة: coalesce(nullif(btrim(clinic_id), ''), btrim(payload->>'clinic')) = btrim(p_clinic).
--   • الترتيب والـkeyset: **التاريخ تنازلاً ثم المعرّف تصاعداً**؛ الصفحةُ التالية
--     تبدأ بعد الزوج (p_after_date, p_after_id) — يُشترط تمريرُ p_after_id
--     (والتاريخُ الفارغُ '' يمثّل صفّاً بلا تاريخ، وهو آخرُ الترتيب).
--   • الحدّ: يُقصّ إلى 1..50 (الافتراض 20).
--   • الأرقام: public.debt_safe_num — لا ترمي أبداً (صفرٌ لغير الرقمي)، وتقبل
--     الأرقامَ العربيةَ الهنديةَ والفارسيةَ بـ translate()، وفاصلَ الكسر '٫'،
--     وتُسقط فواصلَ الآلاف ('٬' و',').
--   • رقمُ الملف: من صفِّ patients في sync_rows بالمعرّف (payload->>'patient_id')
--     وإلا بالاسم المشذَّب — قد يكون null.
--
-- SECURITY INVOKER · STABLE · search_path مثبَّت · anon/public ممنوعان.
-- لا كتابة، ولا DO-blocks، ولا بيانات اختبار.

create or replace function public.debt_safe_num(p text)
returns numeric
language sql
immutable
security invoker
set search_path = public, pg_temp
as $$
  select case
    when v ~ '^-?[0-9]+(\.[0-9]+)?$' then v::numeric
    else 0::numeric
  end
  from (
    select replace(replace(replace(
             translate(btrim(coalesce(p, '')),
                       '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹٫',
                       '01234567890123456789.'),
             '٬', ''), ',', ''), ' ', '') as v
  ) s
$$;

revoke all on function public.debt_safe_num(text) from public, anon;
grant execute on function public.debt_safe_num(text) to authenticated;

create or replace function public.search_debts(
  p_q          text    default null,
  p_from       text    default null,
  p_to         text    default null,
  p_status     text    default null,
  p_clinic     text    default null,
  p_after_date text    default null,
  p_after_id   text    default null,
  p_limit      integer default 20
)
returns table (
  id           text,
  patient_name text,
  patient_id   text,
  file_code    text,
  clinic_id    text,
  date         text,
  total_amount numeric,
  paid_amount  numeric,
  remaining    numeric,
  status       text,
  type         text
)
language sql
stable
security invoker
set search_path = public, pg_temp
as $$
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
    from public.sync_rows r, args a
    where r.user_id = (select auth.uid())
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
    from public.sync_rows p
    where p.user_id = (select auth.uid())
      and p.entity = 'patients'
      and p._deleted = false
      and (p.id = s.pid
           or btrim(coalesce(p.payload->>'name', '')) = btrim(s.nm))
    order by (p.id = s.pid) desc, p.id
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
$$;

revoke all on function public.search_debts(text, text, text, text, text, text, text, integer)
  from public, anon;
grant execute on function public.search_debts(text, text, text, text, text, text, text, integer)
  to authenticated;
