-- ============================================================================
--  م-مرحلة6 — هجرة 0113: fetch_entity_range (جلبُ نطاقٍ تاريخيٍّ عند الطلب)
-- ============================================================================
--
--  الأصل: `supabase/migrations/0106_fetch_entity_range.sql` على الفرع
--  feat/complete-m478-m490 (م493). الدالة **قائمةٌ حيّةً** على الخادم، وملفُّها
--  غائبٌ عن main — فهذه الهجرة تعيده إلى main بعد مراجعة، بالتوقيع نفسه
--  حرفياً `(text, text, text, text, text, integer)` و`returns setof sync_rows`
--  فيكون `create or replace` آمناً ومتكرّرَ التطبيق (idempotent).
--
--  ── الفروق عن 0106 بعد المراجعة ─────────────────────────────────────────────
--  • `set search_path = public` (كان `public, extensions, pg_temp`) — قاعدةُ
--    المشروع الموحّدة: لا امتدادَ مطلوب هنا، والتثبيتُ على public وحده.
--  • لا تغيير في الجسم ولا في الدلالة.
--
--  ── الضمانات ────────────────────────────────────────────────────────────────
--  • SECURITY INVOKER + STABLE: قراءةٌ فقط، وRLS سارية (user_id = auth.uid()).
--  • `user_id = auth.uid()` صريحٌ أيضاً في الشرط (يطابق مفتاح التقسيم).
--  • قائمةُ كياناتٍ بيضاء (المال والمواعيد فقط) + سقف p_limit (1..2000)
--    + keyset إجباري على `(date, id)` — لا جلبَ بلا حدّ.
--
--  ── 🔴 الشواهد مشمولة عمداً (لا `and not _deleted`) ──────────────────────────
--  الصفوفُ المحذوفة (`_deleted = true`) تُعاد كما تُعاد في `pull_tail`
--  و`fetch_patient_history`: موعدٌ حُذف على جهازٍ آخر يجب أن يصل شاهدُه فيُطبَّق
--  الحذفُ محلياً — وإلا بقي على الجهاز الجالب «حيّاً» إلى الأبد. والدمجُ في
--  العميل (`mergePage`) محايدُ التكرار عبر HLC فإعادةُ الجلب آمنة.
--
--  ── الفهرس: لا جديد عن قصد ──────────────────────────────────────────────────
--  كما في 0106 (قياس م69/هجرة 0018): مسحُ الشريحة المتوازي على
--  `payload->>'date'` أرخص من فهرسٍ إضافيٍّ هنا. (قِس قبل أن تضيف.)
--
--  ⚠ لم تُطبَّق هذه الهجرة من هذه المرحلة — ملفٌّ فقط.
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
set search_path = public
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
