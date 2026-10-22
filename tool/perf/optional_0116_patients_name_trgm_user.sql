-- ============================================================================
--  م-P9 — مرشّحُ هجرة 0116 (مؤجَّل عمداً — ليس في supabase/migrations/)
-- ============================================================================
--
--  ⚠ لم يُطبَّق، ولا يُنقل إلى supabase/migrations/0116_*.sql إلا إذا تحقّق
--    الشرطان أدناه بالقياس على STAGING (bench_queries.sql، B5c). وُضع هنا لا
--    في مجلد الهجرات كي لا يطبّقه `supabase db push` سهواً.
--
--  ## ما هو
--  GIN مركّب (user_id, norm_name(name) gin_trgm_ops) عبر btree_gin، للدلو 2
--  («يحتوي») و3 («مشابه») في search_patients_v2.
--
--  ## لماذا ليس الآن
--  * فهارسُ trigram الثلاثة الحالية (بلا user_id) **0 مسحاً** في
--    pg_stat_user_indexes على الإنتاج — لم يثبت بعدُ أنّ الدلو 2 عنق زجاجة.
--  * التقسيمُ hash(user_id) إلى 64 يعزل المستأجرين جزئياً: الفهرسُ الحاليّ
--    محليٌّ لكلّ شريحة، فلا يخلط إلا مستأجري الشريحة نفسها (اليوم: شريحةٌ
--    واحدة تحمل 99% من الصفوف لمستأجرٍ واحد ⇒ user_id لا يضيف انتقائية).
--  * GIN متعدد الأعمدة يقرأ شجرةَ ترحيلِ user_id كاملةً (كلَّ مرضى
--    المستأجر) ثم يتقاطع — مكسبُه فقط حين تتشارك الشريحةَ مستأجرون كثيرون.
--  * كلفةُ كتابةٍ أعلى من btree (fastupdate/pending list) على كلّ upsert مريض.
--
--  ## شرطا الترقية إلى هجرة
--   1) B5c عند 1M مريضٍ موزّعين على ≥ 500 مستأجر: > 100 ms p95، و
--   2) EXPLAIN يُظهر «Rows Removed by Index Recheck/Filter» من مستأجرين
--      آخرين يفوق 10× الصفوف المعادة.
--  عندها: طبّق هذا، ثم أسقط idx_sync_rows_pat_name_trgm القديم (يصبح مكرَّراً)
--  في الهجرة نفسها.
--
--  ## الثمن المتوقَّع
--  ~ 1.5–3× حجم GIN الحاليّ للاسم (يُضاف مفتاحُ uuid لكلّ صفّ). اليوم: 1 MB
--  (64 شريحة × 16 KB فارغة تقريباً)؛ عند 1M مريض ≈ 60–120 MB.
--
--  ## التراجع
--    drop index if exists public.idx_sync_rows_pat_user_name_trgm;
--    -- btree_gin يُترك (لا يضرّ) أو: drop extension if exists btree_gin;
-- ============================================================================

create extension if not exists btree_gin with schema extensions;

set lock_timeout = '10s';

create index if not exists idx_sync_rows_pat_user_name_trgm
  on public.sync_rows
  using gin (user_id, public.norm_name(payload ->> 'name') extensions.gin_trgm_ops)
  where entity = 'patients' and not _deleted;

reset lock_timeout;

-- (عند الترقية فقط، في الهجرة نفسها:)
-- drop index if exists public.idx_sync_rows_pat_name_trgm;
