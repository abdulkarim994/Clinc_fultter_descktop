-- ============================================================================
--  0084 — م256 (خارطةُ الطريق أ-1): سحبُ TRUNCATE من الأدوار العامة
-- ============================================================================
--
--  الثغرةُ — مقيسةٌ على الإنتاج لا مفترضة (2026-08-29):
--  ────────────────────────────────────────────────────
--    select has_table_privilege('anon','public.sync_rows','TRUNCATE')  ⇒  true
--
--  أي أن دورَ `anon` — وهو الدورُ الذي يحمله **المفتاحُ العامُّ المشحونُ داخل
--  حزمة التطبيق نفسِها** — كان يملك صلاحيةَ TRUNCATE على `sync_rows` وفيها
--  22,383 صفاً لكلِّ العيادات. و**TRUNCATE يتجاوز RLS تجاوزاً كاملاً**: أيُّ
--  سياسةِ عزلٍ مهما أُحكمت لا تحمي منه. فمَن استخرج المفتاحَ من ملفِّ APK
--  (وهو نصٌّ ظاهرٌ فيه) كان يستطيع محوَ بيانات المنتج كلِّه بنداءٍ واحد.
--
--  17 جدولاً كان مكشوفاً × دورين = 34 منحة، ومنها:
--    sync_rows · user_data · subscriptions · activation_codes · admins ·
--    profiles · devices · plans · applied_ops · storage_usage · notifications
--
--  الجذرُ — ولماذا السحبُ وحدَه لا يكفي:
--  ─────────────────────────────────────
--  لا منحةَ صريحةً في أيِّ مهاجرة. المصدرُ **الصلاحياتُ الافتراضية** لمخطَّط
--  `public`: `pg_default_acl` تُظهر `anon=arwdDxtm` (والـ`D` هي TRUNCATE)
--  ⇒ **كلُّ جدولٍ يُنشأ مستقبلاً يعود مكشوفاً تلقائياً**. فالإصلاحُ شقّان:
--  سحبٌ من القائم، وتعديلُ الافتراض كي لا يتكرر أبداً.
--
--  ما لا يُمَس عمداً:
--  ─────────────────
--   • `service_role` يحتفظ بكلِّ صلاحياته (المشغّلُ والدوالُّ الإداريةُ تعمل به).
--   • SELECT/INSERT/UPDATE/DELETE للمسجَّلين **تبقى كما هي** — لأن
--     `apply_changes` دالةٌ بصلاحية المُنادي (SECURITY INVOKER) فتعتمد على
--     منح الجداول؛ سحبُها يقطع المزامنةَ فوراً. التغييرُ هنا **جراحيٌّ**:
--     TRUNCATE وحدَه.
--   • EXECUTE على دوالِّ المزامنة لم يُلمس (مُتحقَّقٌ بعد التنفيذ:
--     pull_changes ⇒ authenticated, service_role — كما كان).
--
--  التحققُ بعد التنفيذ (مقيس):
--  ───────────────────────────
--    anon/authenticated على sync_rows        ⇒ false ✅
--    subscriptions · admins · user_data …    ⇒ false ✅
--    service_role على sync_rows              ⇒ true  ✅ (لم يُمَس)
--    SELECT/INSERT للمسجَّلين                 ⇒ true  ✅ (لم يُمَس)
--    عددُ الصفوف قبل وبعد                    ⇒ 22,383 = 22,383 ✅
--
--  ⚠️ بقيّةٌ معروفةٌ لم تُغلق (شفافيةٌ لا تجميل):
--  ثلاثةُ جداولٍ في مخطَّط `storage` (objects · buckets · buckets_analytics)
--  مالكُها `supabase_storage_admin` ولا يملك دورُنا سحبَ منحه
--  («permission denied to set role»). **وأثرُها اليومَ صفر**: مقيسٌ أن
--  `storage.objects` و`storage.buckets` **فارغان تماماً** (0 صف) لأن صورَ
--  الأشعة تُحفظ في Cloudflare R2 لا في تخزين Supabase. فالباقي حقُّ مسحِ
--  جدولٍ فارغٍ غيرِ مستعمَل. ويُغلق من لوحة Supabase أو بترقيةٍ تمنح الدور.
-- ============================================================================

-- ① سحبٌ من كلِّ جدولٍ قائمٍ في المخطَّطين (حلقةٌ كي لا يُنسى جدول)
do $$
declare
  r record;
  n int := 0;
begin
  for r in
    select schemaname, tablename
      from pg_tables
     where schemaname in ('public', 'storage')
  loop
    begin
      execute format(
        'revoke truncate on table %I.%I from anon, authenticated',
        r.schemaname, r.tablename);
      n := n + 1;
    exception when insufficient_privilege then
      -- جدولٌ يملكه دورٌ آخر (مخطَّطُ التخزين) — يُسجَّل ولا يُوقف الهجرة.
      raise notice 'م256: تعذّر السحب على %.% (مالكُه دورٌ آخر)',
        r.schemaname, r.tablename;
    end;
  end loop;
  raise notice 'م256: سُحب TRUNCATE على % جدولاً', n;
end $$;

-- ② الأهمُّ: منعُ تكرار الثغرة على أيِّ جدولٍ جديد
alter default privileges in schema public
  revoke truncate on tables from anon, authenticated;

alter default privileges in schema storage
  revoke truncate on tables from anon, authenticated;

-- ③ حارسٌ يُثبت النتيجة داخل الهجرة نفسِها: تفشل الهجرةُ إن بقي المفتاحُ
--    العامُّ قادراً على محو جدول المزامنة.
do $$
begin
  if has_table_privilege('anon', 'public.sync_rows', 'TRUNCATE')
     or has_table_privilege('authenticated', 'public.sync_rows', 'TRUNCATE')
  then
    raise exception 'م256 فشلت: TRUNCATE على sync_rows ما زال ممنوحاً لدورٍ عام';
  end if;
  if not has_table_privilege('service_role', 'public.sync_rows', 'TRUNCATE') then
    raise exception 'م256 أفرطت: service_role فقد صلاحيتَه — المشغّلُ يحتاجها';
  end if;
  if not has_table_privilege('authenticated', 'public.sync_rows', 'INSERT') then
    raise exception 'م256 أفرطت: المسجَّلون فقدوا الكتابة — المزامنةُ تنكسر';
  end if;
  raise notice 'م256 ✅ محقَّقة: لا محوَ شاملاً لدورٍ عام · المزامنةُ سليمة';
end $$;
