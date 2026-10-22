-- ============================================================================
--  م-P9 — فهرسُ الاسم بترتيب "C" (كان الجزء (2) من 0114) — مؤجَّلٌ عمداً
-- ============================================================================
--
--  ⚠ ليس في supabase/migrations/ ولم يُطبَّق. أُخرج من 0114 في مراجعة wave A:
--    search_patients_v2 (0110) — بقرار المالك «يحتوي في أيّ موضع» — يجمع الدلاء
--    0..2 من مسحٍ واحدٍ بشرط `norm_name(payload->>'name') like '%q%'` ثم يصنّف
--    «تامّ/بادئة» داخل CASE. لا يوجد فيه شرطُ مساواةٍ أو نطاقٍ بـ COLLATE "C"
--    على هذا التعبير، فالمخطِّط لن يستعمل هذا الفهرس أبداً، وbtree لا يخدم
--    «يحتوي» أصلاً. فهرسٌ بلا مستدعٍ = كلفةُ كتابةٍ بلا مكسب (درس 0018).
--
--  ## متى يُعاد
--  فقط إذا أُعيدت كتابةُ search_patients_v2 بفرعٍ فهرسيٍّ للتامّ/البادئة بهذا
--  الشكل الحرفي (وإلا لن يُستعمل):
--      entity = 'patients' and _deleted = false
--      and public.norm_name(payload->>'name') collate "C" =  v_q                -- دلو 0
--      and public.norm_name(payload->>'name') collate "C" >= v_q                -- دلو 1
--      and public.norm_name(payload->>'name') collate "C" <  v_q || chr(1114111)
--  وأثبت EXPLAIN (ANALYZE) على STAGING استعمالَه ومكسباً يفوق كلفة الكتابة.
--  ⚠ أيُّ تغييرٍ لجسم norm_name (IMMUTABLE) يُفسده بصمت ⇒ REINDEX إلزامي.
-- ============================================================================

set lock_timeout = '10s';

create index if not exists idx_sync_rows_pat_nname_c
  on public.sync_rows
  using btree (user_id, (public.norm_name(payload ->> 'name') collate "C"), id)
  where entity = 'patients' and not _deleted;

reset lock_timeout;

-- التراجع:
--   drop index if exists public.idx_sync_rows_pat_nname_c;
