-- ============================================================================
--  0110 — البحث الموحّد للمرضى (search_patients_v2) — مسودّة، **لم تُطبَّق**
-- ============================================================================
--
--  قرار المالك (2026-10-22): قائمةُ نتائجٍ **واحدة**، الاسمُ يُطابَق في أيِّ
--  موضع، مرتّبةً: تامّ > بادئة (الاسم أو أيُّ كلمة) > احتواء > «مشابه» محدود.
--  20 نتيجةً ثم «عرض المزيد» 20 بلا تكرار، keyset ثابتٌ بكسرِ تعادلٍ بالمعرّف.
--
--  ## العقد
--    search_patients_v2(p_q, p_after_bucket, p_after_key, p_after_id, p_limit)
--      ⇒ table(id, name, file_code, clinic_id, bucket, sort_key)
--    • صفوفٌ **نحيفةٌ** للعرض فقط (اسم/رقم ملف/عيادة) — لا ملفَّ كاملاً ولا
--      حمولة. فتحُ الملف يمرّ لاحقاً على fetch_patient_history كما هو.
--    • bucket: 0 تامّ (الاسم المطبَّع = الاستعلام · أو أرقامُ الهاتف تامّة ·
--      أو upper(trim(file_code)) تامّ) · 1 بادئةُ الاسم أو أيِّ كلمةٍ فيه (أو
--      بادئةُ رقم الملف) · 2 احتواءٌ (أو احتواءُ أرقام الهاتف لاستعلامٍ رقميٍّ
--      ≥ 3 أرقام) · 3 تشابهُ trigram ≥ 0.3 **مستبعَداً منه ما سبق**، بسقف 200.
--    • الترتيب (bucket, sort_key, id) بترتيب "C" الثنائي — وهو نفسُه في مقارنة
--      keyset: (bucket, sort_key, id) > (p_after_bucket, p_after_key, p_after_id).
--      ترتيبٌ ثنائيٌّ صريحٌ ⇒ لا اعتمادَ على collation القاعدة، ويطابق
--      `String.compareTo` في توأم الاختبار (FakeSyncServer).
--    • الحدُّ مقصوصٌ 1..50؛ العميلُ يطلب 21 ليعرف «هل بقي المزيد».
--    • استعلامٌ أقصرُ من حرفين (بعد القصّ) ⇒ صفر صفوف.
--
--  ## الأمان (نمط 0097/0100 حرفياً)
--    SECURITY INVOKER + RLS + فلترٌ صريح user_id = auth.uid() (حزامٌ وحمّالة)
--    · search_path مثبَّت · محارفُ LIKE (\ % _) مُهرَّبة داخل الدالة · قراءةٌ
--    فقط · revoke من public/anon · grant لـ authenticated وحدَه.
--
--  ## norm_name / norm_phone
--    موجودتان على الخادم الحيّ (norm_name من 0107 الفرعية، norm_phone بنسخة م417
--    ذات translate). تُعرَّفان هنا **فقط إن غابتا** (قاعدةٌ جديدة) كي يكون الملفُّ
--    مكتفياً بذاته — ولا تُستبدلان أبداً: الدالتان IMMUTABLE ومفهرستان (trigram
--    و idx_sync_rows_patient_phone)، واستبدالُ جسمٍ مفهرسٍ بجسمٍ مختلفٍ ولو
--    بحرفٍ يُفسد الفهارس صامتاً. ⇒ قبل التطبيق: قارن pg_get_functiondef الحيّة
--    بالنصّ أدناه (قراءة فقط).
--
--  ## التوأم في Dart
--    lib/core/search/normalize.dart (normalizeSearchName = norm_name حرفاً بحرف)
--    و FakeSyncServer.searchPatientsV2 (نفسُ الدلاء والترتيب والـkeyset).
--    test/p1_search_normalize_parity_test.dart يقرأ سلسلةَ REPLACE من **هذا
--    الملف** ويطبّقها في Dart ويقارنها بالمطبِّع — فأيُّ افتراقٍ يُسقط الاختبار.
-- ============================================================================

create extension if not exists pg_trgm with schema extensions;

-- ── norm_name: تُنشأ إن غابت فقط (النصُّ مطابقٌ لـ 0107 حرفياً) ─────────────
do $do$
begin
  if to_regprocedure('public.norm_name(text)') is null then
    execute $fn$
create function public.norm_name(p text) returns text
language sql
immutable
set search_path = public, extensions, pg_temp
as $body$
  select REPLACE(LOWER(TRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(coalesce(p, ''),'ً',''),'ٌ',''),'ٍ',''),'َ',''),'ُ',''),'ِ',''),'ّ',''),'ْ',''),'ٓ',''),'ٔ',''),'ٕ',''),'ٖ',''),'ٗ',''),'٘',''),'ٙ',''),'ٚ',''),'ٛ',''),'ٜ',''),'ٝ',''),'ٞ',''),'ٟ',''),'ٰ',''),'أ','ا'),'إ','ا'),'آ','ا'),'ٱ','ا'),'ة','ه'),'ى','ي'),'ئ','ي'),'ؤ','و'))),'ـ','')
$body$
$fn$;
  end if;
end
$do$;

-- ── norm_phone: تُنشأ إن غابت فقط (نسخة م417 الحيّة: translate ثم \D ...) ──
do $do$
begin
  if to_regprocedure('public.norm_phone(text)') is null then
    execute $fn$
create function public.norm_phone(p text) returns text
language sql
immutable
set search_path to 'public', 'extensions', 'pg_temp'
as $body$
  select ltrim(
           regexp_replace(regexp_replace(regexp_replace(
             translate(coalesce(p, ''),
               '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹',
               '01234567890123456789'),
             '\D','','g'), '^00',''), '^218',''),
         '0')
$body$
$fn$;
  end if;
end
$do$;

-- ── فهارس trigram (موجودةٌ حيّاً منذ 0107 — «if not exists» فلا أثر هناك) ──
--  ⚠️ على قاعدةٍ تفتقدها: البناءُ غيرُ متزامن (CONCURRENTLY غيرُ متاحٍ داخل
--  معاملة الهجرة) — يُطبَّق في نافذة صيانة.
create index if not exists idx_sync_rows_pat_name_trgm
  on public.sync_rows
  using gin (public.norm_name(payload->>'name') extensions.gin_trgm_ops)
  where entity = 'patients';

create index if not exists idx_sync_rows_pat_phone_trgm
  on public.sync_rows
  using gin (public.norm_phone(payload->>'phone') extensions.gin_trgm_ops)
  where entity = 'patients';

-- ── الدالة ─────────────────────────────────────────────────────────────────
create or replace function public.search_patients_v2(
  p_q text,
  p_after_bucket integer default null,
  p_after_key text default null,
  p_after_id text default null,
  p_limit integer default 20
)
returns table(
  id text,
  name text,
  file_code text,
  clinic_id text,
  bucket integer,
  sort_key text
)
language sql
stable
security invoker
set search_path = public, extensions, pg_temp
as $function$
  with q as (
    select
      public.norm_name(p_q)                                 as nq,
      public.norm_phone(p_q)                                as dq,
      upper(btrim(coalesce(p_q, '')))                       as cq,
      char_length(btrim(coalesce(p_q, '')))                 as qlen,
      -- «رقمٌ» = أرقامٌ (لاتينية/عربية/فارسية) وفواصلُ الهاتف فقط.
      (btrim(coalesce(p_q, '')) ~ '^[0-9٠-٩۰-۹ +()./-]+$')  as digits_shape
  ),
  qq as (
    select
      nq, dq, cq, qlen,
      -- تهريبُ محارف LIKE: \ أوّلاً ثم % ثم _ (لا حقنَ نمطٍ من العميل).
      replace(replace(replace(nq, '\', '\\'), '%', '\%'), '_', '\_') as nq_esc,
      replace(replace(replace(dq, '\', '\\'), '%', '\%'), '_', '\_') as dq_esc,
      replace(replace(replace(cq, '\', '\\'), '%', '\%'), '_', '\_') as cq_esc,
      (digits_shape and char_length(dq) >= 3)                         as is_phone
    from q
  ),
  -- الدلاء 0..2: احتواءُ الاسم المطبَّع · احتواءُ أرقام الهاتف (استعلامٌ رقميّ)
  -- · بادئةُ رقم الملف. بلا سقفٍ هنا عمداً: سقفٌ بلا ترتيبٍ يكسر ثباتَ الـkeyset.
  -- (المجموعةُ محصورةٌ بمرضى المستخدم الواحد، والفرزُ top-N بحدّ 21.)
  hits as (
    select
      s.id                                   as h_id,
      s.payload                              as h_payload,
      coalesce(s.clinic_id::text, '')        as h_clinic,
      public.norm_name(s.payload->>'name')   as nn
    from public.sync_rows s, qq
    where s.user_id = auth.uid()
      and s.entity = 'patients'
      and s._deleted = false
      and qq.qlen >= 2
      and (
        (qq.nq <> ''
          and public.norm_name(s.payload->>'name')
              like '%' || qq.nq_esc || '%' escape '\')
        or (qq.is_phone
          and public.norm_phone(s.payload->>'phone')
              like '%' || qq.dq_esc || '%' escape '\')
        or (qq.cq <> ''
          and upper(btrim(coalesce(s.payload->>'file_code', '')))
              like qq.cq_esc || '%' escape '\')
      )
  ),
  -- الدلو 3: «مشابه» — trigram ≥ 0.3، مستبعَداً منه كلُّ ما في الدلاء السابقة،
  -- بسقف 200 مرتّبٍ (تشابهٌ تنازلياً ثم المعرّف) ⇒ مجموعةٌ حتميّة.
  fuzzy as (
    select
      s.id                                   as h_id,
      s.payload                              as h_payload,
      coalesce(s.clinic_id::text, '')        as h_clinic,
      public.norm_name(s.payload->>'name')   as nn
    from public.sync_rows s, qq
    where s.user_id = auth.uid()
      and s.entity = 'patients'
      and s._deleted = false
      and qq.qlen >= 2
      and char_length(qq.nq) >= 3
      and public.norm_name(s.payload->>'name') % qq.nq
      and similarity(public.norm_name(s.payload->>'name'), qq.nq) >= 0.3
      and not exists (select 1 from hits h where h.h_id = s.id)
    order by similarity(public.norm_name(s.payload->>'name'), qq.nq) desc,
             s.id collate "C"
    limit 200
  ),
  ranked as (
    select
      h.h_id, h.h_payload, h.h_clinic, h.nn,
      case
        when (qq.nq <> '' and h.nn = qq.nq)
          or (qq.is_phone
              and public.norm_phone(h.h_payload->>'phone') = qq.dq)
          or (qq.cq <> ''
              and upper(btrim(coalesce(h.h_payload->>'file_code', ''))) = qq.cq)
          then 0
        when (qq.nq <> ''
              and (h.nn like qq.nq_esc || '%' escape '\'
                   or ' ' || h.nn like '% ' || qq.nq_esc || '%' escape '\'))
          or (qq.cq <> ''
              and upper(btrim(coalesce(h.h_payload->>'file_code', '')))
                  like qq.cq_esc || '%' escape '\')
          then 1
        else 2
      end as r_bucket
    from hits h, qq
    union all
    select f.h_id, f.h_payload, f.h_clinic, f.nn, 3 as r_bucket
    from fuzzy f
  )
  select
    r.h_id                                     as id,
    coalesce(r.h_payload->>'name', '')         as name,
    coalesce(r.h_payload->>'file_code', '')    as file_code,
    r.h_clinic                                 as clinic_id,
    r.r_bucket                                 as bucket,
    r.nn                                       as sort_key
  from ranked r
  where p_after_bucket is null
     or (r.r_bucket, r.nn collate "C", r.h_id collate "C")
        > (p_after_bucket, p_after_key collate "C", p_after_id collate "C")
  order by r.r_bucket, r.nn collate "C", r.h_id collate "C"
  limit greatest(1, least(coalesce(p_limit, 20), 50));
$function$;

comment on function public.search_patients_v2(text, integer, text, text, integer) is
  'البحث الموحّد (قرار المالك 2026-10-22): دلاء تامّ/بادئة/احتواء/مشابه، '
  'keyset (bucket, sort_key, id) بترتيب C، صفوفٌ نحيفةٌ للعرض فقط. '
  'INVOKER فوق sync_rows بفلتر auth.uid(). قراءةٌ فقط.';

revoke all on function public.search_patients_v2(text, integer, text, text, integer)
  from public, anon;
grant execute on function public.search_patients_v2(text, integer, text, text, integer)
  to authenticated;

-- ── شاهدُ قراءةٍ للتكافؤ (يُشغَّل يدوياً على المعزول، لا يكتب شيئاً) ─────
--  select x, public.norm_name(x) from (values ('أحمد'),('إحمد'),('آحمد'),
--    ('احمد'),('مصطفى'),('فاطمة'),('محـــمد'),('مُحَمَّد'),('  أحمد  '),
--    ('أحمد  علي'),('Ahmed ALI'),('ـأحمد'),('ـ أحمد')) t(x);
--  select public.norm_phone('٠٩١٢٣٤٥٦٧٨'), public.norm_phone('+218 91-234 5678');
--  ⇒ يجب أن يطابق جدول test/p1_search_normalize_parity_test.dart حرفياً.
