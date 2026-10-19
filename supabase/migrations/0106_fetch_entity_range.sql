-- ============================================================================
--  م493 (خطة الظهور الفوري) — هجرة 0106: الجلب بنطاق تاريخي
-- ============================================================================
--
--  الفجوة: كل قنوات الجلب القائمة إمّا بالشهر (`fetch_entity_month`) أو
--  بالذيل/المريض. كشفُ الحساب ومدى الخزينة والسدادات تحتاج **نطاقاً**
--  [from..to] لأيّ كيانٍ مُدرَجٍ زمنياً — فيُجلب ما أُخلي من الجهاز عند
--  الطلب بلا انتظار سحب التاريخ كلّه.
--
--  ── التوقيع والضمانات (نمط 0099/0100/0102) ─────────────────────────────────
--  • SECURITY INVOKER + STABLE: لا كتابة، ولا تجاوز RLS.
--  • `user_id = auth.uid()` صريحٌ — لا يرى المستخدم غير صفوفه أبداً.
--  • قائمة كيانات بيضاء (مسارات المال والمواعيد فقط) + سقف p_limit (1..2000)
--    + keyset إجباري على `(date, id)` — لا جلب بلا حدٍّ ولا قلبَ صفحات.
--  • الشواهدُ (`_deleted = true`) **مشمولة** كـ`pull_tail` حرفياً: الحذفُ
--    الحديثُ يُطبَّق ولا يُحيي ميتاً — والدمجُ محايدُ التكرار فيُعاد الجلب آمناً.
--
--  ── الفهرس: لا جديد عن قصد ────────────────────────────────────────────────
--  قياسُ م69 (هجرة 0018) على هذا الجدول نفسه: الانتقائية الضعيفة على
--  `payload->>'date'` تجعل مسحَ الشريحة المتوازي **أرخص** من فهرسٍ أختامي
--  (65ms مقابل 1664KB تضخيم كتابة على أكثر كيانين حجماً). فالنطاقُ هنا
--  يعتمد المسارَ نفسه المُقاس — لا فهرسَ جديد. (قِس قبل أن تضيف.)
--
--  ── الخادم المزيّف ─────────────────────────────────────────────────────────
--  نظيرُها في `lib/data/sync/fake_server.dart` بنفس الدلالة حرفياً —
--  يُثبت اختبار `test/m493_range_fetch_test.dart` تطابقَ السلوكين.
-- ============================================================================

create or replace function public.fetch_entity_range(
  p_entity text,
  p_from text,
  p_to text,
  p_after_date text default null,
  p_after_id text default null,
  p_limit integer default 1000
)
returns setof public.sync_rows
language sql
stable
security invoker
set search_path = public, extensions, pg_temp
as $$
  select *
  from public.sync_rows
  where user_id = auth.uid()
    and entity = p_entity
    and p_entity in ('records', 'prosthetics', 'expenses', 'debts', 'appointments')
    and coalesce(payload->>'date', '') <> ''
    and (payload->>'date') >= coalesce(p_from, '')
    and (payload->>'date') <= coalesce(p_to, '9999-12-31')
    and (
      p_after_date is null
      or (payload->>'date', id) > (p_after_date, coalesce(p_after_id, ''))
    )
  order by (payload->>'date'), id
  limit greatest(1, least(coalesce(p_limit, 1000), 2000));
$$;

revoke all on function public.fetch_entity_range(text, text, text, text, text, integer)
  from public, anon;
grant execute on function public.fetch_entity_range(text, text, text, text, text, integer)
  to authenticated;
