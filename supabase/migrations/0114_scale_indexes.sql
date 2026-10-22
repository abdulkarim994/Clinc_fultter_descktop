-- ============================================================================
--  م-P9 / هجرة 0114 — فهارسُ التوسّع على sync_rows (مسودة — غير مطبَّقة)
-- ============================================================================
--
--  ⚠ مسودةٌ لم تُطبَّق على أيّ قاعدة. تُراجَع ثم تُقاس على staging
--    (tool/perf/bench_queries.sql) قبل الإنتاج.
--
--  ## القاعدة: لا فهرسَ بلا استعلامٍ مسمّى يخدمه
--
--  الدرسُ من 0018: أُسقط فهرسُ (user_id, date) لأنّ مستدعيه كانا «صفر نداءٍ
--  من عميل». اليومَ الحالُ تغيّر — pg_stat_statements على الإنتاج (2026-10-22):
--
--      fetch_entity_month   160 نداءً   متوسط 1091 ms   أقصى 7782 ms
--      fetch_entity_range    53 نداءً   متوسط  623 ms   أقصى 6813 ms
--      pull_hot_window       51 نداءً   متوسط 1445 ms   أقصى 7149 ms
--      list_active_patients  12 نداءً   متوسط 3023 ms   أقصى 7763 ms
--
--  والعميلُ على main ينادي fetch_entity_month من recent_bootstrap
--  وtier_lifecycle وspace_maintenance (الهاتف وسطح المكتب معاً — المسار مشترك).
--
--  ## (1) idx_sync_rows_user_entity_date
--        (user_id, entity, (payload->>'date'), id)  WHERE (payload->>'date') IS NOT NULL
--
--  يخدم (بالاسم):
--    • fetch_entity_range  — شرطُ نطاقٍ + ORDER BY (date, id) + مفتاحُ صفحة
--      (date,id) > (..) ⇒ مسحُ فهرسٍ مرتّبٌ بلا Sort، ويتوقّف عند LIMIT.
--      **يشمل الشواهد** (_deleted) عمداً لأنّ الدالة تعيدها (كي يحذف العميل
--      نسخته)؛ ولذلك الفهرسُ **بلا** شرط NOT _deleted.
--    • fetch_entity_month  — بعد إعادة كتابتها نطاقاً في 0115.
--    • list_active_patients (active_keys) و pull_hot_window (dated_rows,
--      appointments, active_patients) — كلّها `date >= cutoff` مع entity
--      ثابت أو IN(...) ⇒ Index Cond على العمود الثالث.
--
--  لماذا الترتيبُ الافتراضي (en_US) لا COLLATE "C"؟
--    كلُّ المستدعين أعلاه يقارنون بالترتيب الافتراضي (>= و<=). فهرسٌ "C" لا
--    يستعمله المخطِّط لمقارنةٍ افتراضية الترتيب ⇒ كان سيخدم دالةً واحدة فقط
--    ويحتاج فهرساً ثانياً لـfetch_entity_range. والبيانات الحيّة مقيسة:
--    100% من قيم date بصيغة ^YYYY-MM-DD$ (records/appointments/debts/
--    prosthetics/expenses/queue_patients) ⇒ ترتيبُ en_US وC متطابقان لها.
--    الوحيدُ الذي يحتاج "C" هو LIKE — ولذلك تُعاد كتابة fetch_entity_month
--    نطاقاً (0115) بدل بناء فهرسٍ "C" له.
--
--  لماذا بلا شرط NOT _deleted؟
--    fetch_entity_range تحتاج الشواهد. فهرسٌ جزئيٌّ NOT _deleted لا تستعمله.
--    ثمنُ الشواهد على fetch_entity_month (80% من المواعيد محذوفة): زياراتُ
--    كومةٍ زائدة داخل نطاق شهرٍ واحد فقط — لا مسحَ كامل. وpurge_expired
--    يُنقص الشواهد مع الزمن. فهرسٌ ثانٍ جزئيٌّ للشهر = ضعفُ كلفة الكتابة
--    مقابل مكسبٍ صغير ⇒ مرفوض حتى يُقاس العكس.
--
--  لماذا WHERE (payload->>'date') IS NOT NULL؟
--    يُخرج patients/settings/xrays (بلا تاريخ) من الفهرس. والمخطِّط **يثبت**
--    هذا الشرط من أيِّ مقارنةٍ صارمة (>=, <, <=) على التعبير نفسه حتى مع
--    معاملاتٍ غير معروفة وقت التخطيط (خطط عامة في دوال SQL/plpgsql) — بخلاف
--    شرط `entity IN (...)` الذي لا يُثبت من `entity = p_entity`.
--
--  ## (2) idx_sync_rows_pat_nname_c — 🔴 أُخرج من هذه الهجرة (مراجعة wave A)
--
--  كان مقترحاً لـ search_patients_v2 (الدلوان 0 و1 بـ norm_name(...) COLLATE "C"
--  = / >= / <). لكنّ 0110 (قرار المالك: «يحتوي» في أيّ موضع) يحسب الدلاء كلَّها
--  من مسحٍ واحدٍ بشرط `norm_name(...) like '%q%'`، ثم يصنّف تامّ/بادئة داخل
--  CASE — فلا شرطَ "C" مساواةٍ/نطاقٍ يستعمل هذا الفهرس أبداً، ولا يستطيع btree
--  خدمةَ «يحتوي» أصلاً. فهرسٌ بلا مستدعٍ = كلفةُ كتابةٍ بلا مكسب (درس 0018).
--  ⇒ نُقل كما هو إلى tool/perf/optional_0114b_patients_nname_c.sql (مؤجَّل)، ويُعاد
--  فقط إن أُعيدت كتابةُ 0110 بفرعٍ فهرسيٍّ للتامّ/البادئة وأثبت EXPLAIN استعماله.
--  ⚠ أيُّ تغييرٍ لجسم norm_name (IMMUTABLE) يُفسد فهارسَ trigram القائمة بصمت
--    ⇒ REINDEX إلزاميٌّ في الهجرة نفسها التي تغيّرها.
--
--  ## مرفوضٌ صراحةً (لا استعلامَ مسمّى يخدمه اليوم)
--    • debts (user_id, status, date, id): لا دالةَ ولا عميلَ يرشّح status = X.
--      pull_hot_window تستعمل status <> 'paid' — لا يخدمها btree؛ وPK
--      (user_id, entity, id) يحصر ديون المستخدم أصلاً.
--    • expenses (user_id, category, date): لا مستدعٍ خادميّ (الفرز محليّ).
--    • prosthetics (user_id, labName, date): لا مستدعٍ خادميّ (الفرز محليّ).
--    تُضاف يوم تظهر دالةٌ تحتاجها — مع EXPLAIN قبل/بعد (درس 0018).
--
--  ## القفل (اقرأ قبل التطبيق)
--    CREATE INDEX على جدولٍ مقسَّم **لا يقبل CONCURRENTLY**. يأخذ قفل SHARE على
--    الأب وكلّ الشرائح الـ64 حتى نهاية المعاملة ⇒ تُحجب الكتابات (apply_changes)
--    طوال البناء؛ القراءاتُ (pull_changes, fetch_*) تستمرّ.
--    الإنتاجُ اليوم: أكبر شريحة 88 MB ⇒ ثوانٍ. عند 1M+ صفّ استعمل إجراءَ
--    CONCURRENTLY لكلّ شريحة (CHANGES.md) أولاً؛ حينها تُصبح هذه الهجرةُ
--    **إلحاقاً فورياً** للفهارس الموجودة (Postgres يُلحق فهرسَ الشريحة المطابق
--    بدل بنائه).
--    lock_timeout يمنع الاصطفاف خلف معاملةٍ طويلة (يفشل بدل أن يحجب الجميع).
--
--  ## التراجع
--    drop index if exists public.idx_sync_rows_user_entity_date;
--  (إسقاطُ فهرس الأب يُسقط فهارسَ الشرائح الملحقة معه.)
-- ============================================================================

set lock_timeout = '10s';

-- (1) نطاقُ التاريخ لكلّ كيان — يشمل الشواهد.
create index if not exists idx_sync_rows_user_entity_date
  on public.sync_rows
  using btree (user_id, entity, (payload ->> 'date'), id)
  where (payload ->> 'date') is not null;

reset lock_timeout;

-- إحصاءاتُ التعبير الجديد (payload->>'date') — بدونها يقدّر
-- المخطِّط انتقائيةَ النطاق افتراضياً. ANALYZE لا يحجب الكتابة.
analyze public.sync_rows;

comment on index public.idx_sync_rows_user_entity_date is
  'P9/0114 — fetch_entity_range (incl. tombstones), fetch_entity_month (0115 range), '
  'list_active_patients/pull_hot_window date>=cutoff. Default collation on purpose.';
