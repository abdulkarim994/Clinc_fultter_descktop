-- ############################################################################
-- ##   ⛔  STAGING ONLY — NEVER RUN ON PRODUCTION  ⛔                        ##
-- ##   EXPLAIN (ANALYZE) ينفّذ الاستعلام فعلاً — على الإنتاج ممنوع.          ##
-- ############################################################################
--
--  م-P9 — قياسُ فهارس 0114 ودالّة 0115 على STAGING بعد seed_synthetic.sql.
--  لم يُنفَّذ على أيّ قاعدة.
--
--  ## الطريقة
--    1) شغّل seed_synthetic.sql بمقياس 100k.
--    2) شغّل هذا الملف ⇒ «قبل» (احفظ المخرَج: before_100k.txt).
--    3) طبّق 0114 ثم 0115 على STAGING ⇒ شغّله ثانيةً ⇒ «بعد».
--    4) كرّر عند 1M و10M (seed يكمل الفرق؛ أسقط 0114 لقياس «قبل» إن لزم).
--
--    psql "$STAGING_DB_URL" -v ON_ERROR_STOP=1 \
--      -c "set dentshine.perf_target = 'STAGING-I-UNDERSTAND'" \
--      -f tool/perf/bench_queries.sql > bench_<phase>_<scale>.txt
--
--  ## الانتحال: كلُّ قياسٍ داخل معاملةٍ بدور authenticated وJWT المستخدم
--  الوهمي ⇒ RLS مُطبَّقة وauth.uid() = المستأجر الرئيسي — كما يرى PostgREST.
--
--  ## الخطط العامة: الدوال تُخطَّط بمعاملات (لا ثوابت). لذلك يُقاس كلُّ
--  استعلامٍ حرجٍ أيضاً كـ PREPARE مع plan_cache_mode = force_generic_plan.
--
--  معايير القبول المقترحة (عند 1M صفّ للمستأجر):
--    B1/B2 fetch_entity_month  < 50 ms وبلا Seq Scan ولا Sort
--    B3    fetch_entity_range  صفحةٌ < 20 ms (Index Scan، يتوقّف عند LIMIT)
--    B5a/b بحث مطابق/بادئة     < 10 ms
--    B9    كلفةُ الكتابة: زيادة زمن إدراج 10k صفّ < 25%
-- ############################################################################

\set ON_ERROR_STOP on
\timing on

do $guard$
begin
  if coalesce(current_setting('dentshine.perf_target', true), '') <> 'STAGING-I-UNDERSTAND'
     or to_regclass('public._perf_staging_sentinel') is null then
    raise exception 'REFUSED: staging only (see header)';
  end if;
end
$guard$;

\set fake_uid 'f0000000-0000-4000-8000-000000000001'

-- ── الحالة: الفهارس الموجودة وأحجامها ───────────────────────────────────────
select indexrelid::regclass as idx, pg_get_indexdef(indexrelid) as def
  from pg_index where indrelid = 'public.sync_rows'::regclass order by 1;

select regexp_replace(s.indexrelname, '^sync_rows_p\d+_', 'p*_') as idx,
       pg_size_pretty(sum(pg_relation_size(s.indexrelid))) as size
  from pg_stat_user_indexes s
 where s.relname like 'sync_rows_p%'
 group by 1 order by sum(pg_relation_size(s.indexrelid)) desc;

-- ماكرو الانتحال (يُعاد قبل كلّ كتلة)
-- (psql لا يعيد استبدال المتغيرات داخل ماكرو ⇒ المعرّفُ الوهميُّ مكتوبٌ حرفياً)
\set impersonate 'begin; set local role authenticated; select set_config(''request.jwt.claims'', ''{"sub":"f0000000-0000-4000-8000-000000000001","role":"authenticated"}'', true);'

-- ════════════════════════════════════════════════════════════════════════════
-- B1 — fetch_entity_month('records', '2026-10') — جسمُ الدالة حرفياً
-- ════════════════════════════════════════════════════════════════════════════
:impersonate
-- B1a: الجسمُ القديم (LIKE) — مرجعُ «قبل»
explain (analyze, buffers, settings)
select * from public.sync_rows
 where user_id = auth.uid() and entity = 'records' and _deleted = false
   and (payload->>'date') like '2026-10' || '%'
 order by (payload->>'date') limit least(coalesce(5000, 5000), 20000);
-- B1b: الجسمُ الجديد (نطاق + إعادة فحص LIKE)
explain (analyze, buffers, settings)
select s.* from public.sync_rows s
 where s.user_id = auth.uid() and s.entity = 'records' and s._deleted = false
   and (s.payload->>'date') >= '2026-10' and (s.payload->>'date') < '2026-11'
   and (s.payload->>'date') like '2026-10' || '%'
 order by (s.payload->>'date'), s.id limit 5000;
-- B1c: خطةٌ عامة (كما داخل plpgsql بعد 5 نداءات)
set local plan_cache_mode = force_generic_plan;
prepare b1(text, text, text, int) as
  select s.* from public.sync_rows s
   where s.user_id = auth.uid() and s.entity = $1 and s._deleted = false
     and (s.payload->>'date') >= $2 and (s.payload->>'date') < $3
     and (s.payload->>'date') like $2 || '%'
   order by (s.payload->>'date'), s.id limit $4;
explain (analyze, buffers) execute b1('records', '2026-10', '2026-11', 5000);
deallocate b1;
-- B1d: الدالةُ نفسها (الزمن الكلّي)
explain (analyze, buffers) select * from public.fetch_entity_month('records', '2026-10', 5000);
-- B1e: تطابقُ الدلالة — يجب أن يكون الفرقُ صفراً في الاتجاهين
select count(*) as legacy_minus_new from (
  select id from public.sync_rows where user_id = auth.uid() and entity = 'records'
     and _deleted = false and (payload->>'date') like '2026-10%'
  except
  select id from public.fetch_entity_month('records', '2026-10', 20000)) x;
rollback;

-- ════════════════════════════════════════════════════════════════════════════
-- B2 — fetch_entity_month('appointments', ...) — 80% شواهد داخل النطاق
-- ════════════════════════════════════════════════════════════════════════════
:impersonate
explain (analyze, buffers)
select * from public.fetch_entity_month('appointments', '2026-10', 5000);
explain (analyze, buffers)
select s.* from public.sync_rows s
 where s.user_id = auth.uid() and s.entity = 'appointments' and s._deleted = false
   and (s.payload->>'date') >= '2026-10' and (s.payload->>'date') < '2026-11'
   and (s.payload->>'date') like '2026-10%'
 order by (s.payload->>'date'), s.id limit 5000;
-- راقب «Rows Removed by Filter» = كلفةُ الشواهد. إن تجاوزت الهدف عند 10M
-- فحينها فقط يُدرس فهرسٌ جزئيٌّ ثانٍ NOT _deleted (انظر CHANGES.md).
rollback;

-- ════════════════════════════════════════════════════════════════════════════
-- B3 — fetch_entity_range: صفحةٌ أولى وصفحةٌ وسطى (مفتاح date,id)
-- ════════════════════════════════════════════════════════════════════════════
:impersonate
explain (analyze, buffers)
select * from public.fetch_entity_range('records', '2024-01-01', '2026-12-31', null, null, 1000);
explain (analyze, buffers)
select * from public.fetch_entity_range('records', '2024-01-01', '2026-12-31', '2025-06-15', 'perf-records-500000', 1000);
-- الجسمُ حرفياً بخطةٍ عامة
set local plan_cache_mode = force_generic_plan;
prepare b3(text, text, text, text, text, int) as
  select * from public.sync_rows
   where user_id = auth.uid() and entity = $1
     and $1 in ('records', 'prosthetics', 'expenses', 'debts', 'appointments')
     and coalesce(payload->>'date', '') <> ''
     and (payload->>'date') >= coalesce($2, '')
     and (payload->>'date') <= coalesce($3, '9999-12-31')
     and ($4 is null or (payload->>'date', id) > ($4, coalesce($5, '')))
   order by (payload->>'date'), id
   limit greatest(1, least(coalesce($6, 1000), 2000));
explain (analyze, buffers) execute b3('appointments', '2025-01-01', '2026-12-31', '2025-09-01', 'x', 1000);
deallocate b3;
rollback;

-- ════════════════════════════════════════════════════════════════════════════
-- B4 — list_active_patients / pull_hot_window (date >= cutoff)
-- ════════════════════════════════════════════════════════════════════════════
:impersonate
explain (analyze, buffers)
select distinct nullif(trim(s.payload->>'patient_id'), '') as key,
                nullif(trim(s.payload->>'patient_name'), '') as nm
  from public.sync_rows s
 where s.user_id = auth.uid() and s.entity in ('records', 'prosthetics')
   and s._deleted = false and (s.payload->>'date') >= '2026-04-22';
explain (analyze, buffers) select * from public.list_active_patients(6, null, 200);
explain (analyze, buffers) select * from public.pull_hot_window(6, null, null, 500);
rollback;

-- ════════════════════════════════════════════════════════════════════════════
-- B5 — بحث الاسم (search_patients_v2 الدلاء 0/1/2) — الشكلُ المطلوب للفهرس
-- ════════════════════════════════════════════════════════════════════════════
:impersonate
-- B5a مطابق (دلو 0)
explain (analyze, buffers)
select * from public.sync_rows
 where user_id = auth.uid() and entity = 'patients' and _deleted = false
   and public.norm_name(payload->>'name') collate "C" = public.norm_name('محمد سالم الحلبي')
 order by id limit 21;
-- B5b بادئة (دلو 1) — بخطةٍ عامة كما داخل الدالة
set local plan_cache_mode = force_generic_plan;
prepare b5(text, text) as
  select * from public.sync_rows
   where user_id = auth.uid() and entity = 'patients' and _deleted = false
     and public.norm_name(payload->>'name') collate "C" >= public.norm_name($1)
     and public.norm_name(payload->>'name') collate "C" <  public.norm_name($1) || chr(1114111)
     and ($2 is null or public.norm_name(payload->>'name') collate "C" > $2)
   order by public.norm_name(payload->>'name') collate "C", id
   limit 21;
explain (analyze, buffers) execute b5('محمد', null);
explain (analyze, buffers) execute b5('عبد', null);
deallocate b5;
-- B5c يحتوي (دلو 2) — يخدمه GIN trigram الحاليّ (بلا user_id) فقط
explain (analyze, buffers)
select * from public.sync_rows
 where user_id = auth.uid() and entity = 'patients' and _deleted = false
   and public.norm_name(payload->>'name') like '%' || public.norm_name('الحلب') || '%'
 order by id limit 21;
-- B5d الحيُّ اليوم (search_patients_paged — بادئة افتراضية الترتيب) للمقارنة
explain (analyze, buffers) select * from public.search_patients_paged('محمد', 'name', null, 25);
rollback;

-- ════════════════════════════════════════════════════════════════════════════
-- B6 — fetch_patient_history(key, name) — مرشّحُ مرحلةٍ لاحقة (لا فهرس هنا)
-- ════════════════════════════════════════════════════════════════════════════
:impersonate
explain (analyze, buffers) select * from public.fetch_patient_history('perf-pat-123', 'محمد سالم الحلبي');
rollback;

-- ════════════════════════════════════════════════════════════════════════════
-- B9 — كلفةُ الكتابة (تضخيم الفهارس) — اتصالٌ مباشر بلا انتحال
-- ════════════════════════════════════════════════════════════════════════════
begin;
explain (analyze, buffers, wal)
insert into public.sync_rows (user_id, entity, id, payload, _hlc, _origin)
select :'fake_uid'::uuid, 'records', 'perf-bench-ins-' || g,
       jsonb_build_object('patient_id', 'perf-pat-1', 'patient_name', 'اختبار',
                          'date', to_char(date '2026-10-22' - (g % 365)::int, 'YYYY-MM-DD'),
                          'amount', 100.00, 'payment', 'كاش'),
       (1760000000000 + g)::text || ':0:perf', 'perf-bench'
  from generate_series(1, 10000) g;
rollback;   -- لا أثر باقٍ

-- ════════════════════════════════════════════════════════════════════════════
-- (اختياري) HypoPG على STAGING: خطة «بعد» بلا بناء فعلي
-- ════════════════════════════════════════════════════════════════════════════
-- create extension if not exists hypopg;           -- STAGING فقط
-- select * from hypopg_create_index(
--   'create index on public.sync_rows_p00 (user_id, entity, (payload->>''date''), id) where (payload->>''date'') is not null');
-- (HypoPG يعمل على الشرائح فرادى، لا على الأب المقسَّم.)
-- select hypopg_reset();
