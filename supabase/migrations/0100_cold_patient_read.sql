-- ============================================================================
--  م474 / هجرة 0100 — القراءةُ الباردةُ للمريض: بحثٌ اسميٌّ + ملفٌّ كامل
-- ============================================================================
--
--  ## لماذا لزمتا
--
--  بلاغُ المالك: «سجلاتُ مرضى قديمةٌ جداً لا أحتاجها إلا عند البحث — فلماذا
--  يسحبُ الجهازُ كلَّ السجلاتِ القديمة؟». والبنيةُ تقول الشيءَ نفسَه سلفاً
--  (تعليقُ 0097: الأرشفةُ الباردةُ وطبقاتُ التبريدِ والنظافةُ الأولى تجعل
--  «لا مطابقَ محلياً» ليس دليلَ عدمِ وجود). فالقديمُ يُجلَب **عند الطلب**:
--
--   ① `search_patients_by_name` — مريضٌ قديمٌ بالاسم حين لا يجدُه المحليُّ.
--   ② `fetch_patient_history` — ملفُّه الكاملُ (سجلات/تركيبات/ديون/مواعيد/
--      أشعة/دور) عند فتحِ الملفّ، فيُعرَض بلا انتظارِ سحبِ التاريخِ كلِّه.
--
--  ## النمطُ قائمٌ سلفاً — نسختان حرفيّتان من 0097 لا اختراع
--
--   * **INVOKER لا DEFINER** ⇒ بصلاحيّةِ المنادي، وRLS على `sync_rows`
--     مفعَّلٌ ⇒ لا تجاوزَ عزلٍ ممكن.
--   * `user_id = auth.uid()` **صريحٌ زائداً على RLS** — حزامٌ وحمّالة.
--   * سقفٌ صريحٌ في كلٍّ منهما ⇒ لا استعلامٍ يصير مسحاً للحساب.
--   * الشواهدُ مشمولةٌ (`_deleted` بأيِّ قيمة): الدمجُ على العميلِ يطبّق
--     الحذفَ، واستبعادُها هنا يُحيي ميتاً على جهازٍ لم يرَ الحذفَ بعدُ.
--
--  ## ما لا تفعلانه — صريحاً
--
--   * لا DDL على البيانات · لا مساسَ بأيِّ مسارِ كتابة · **لا مساسَ بقرش**.
--   * البحثُ الاسميُّ على `patients` فقط (لا يفتح ملفاتٍ ماليةً مباشرةً)؛
--     والملفُّ يعود بصفوفِ المريضِ المطلوبِ وحدَه (مفتاحُه أو اسمُه المطبَّع).
--   * حارسُ الفراغ: استعلامٌ فارغٌ يعيد صفرَ صفوفٍ (لا `%%` تطابق الكلَّ).
--   * تنظيفُ محارفِ `LIKE` (`\ % _`) داخلَ الدالّةِ — فلا حقنَ نمطٍ من عميلٍ.
--
--  والتراجعُ صفرُ الأثر: `drop function` يعيد الحالَ، والعميلُ يعمل بلا
--  الدالّتين (يفشل بهدوءٍ إلى «محليٌّ فقط» والخلفيةُ تكمل كالمعتاد).

-- ── ① البحثُ الاسميُّ ────────────────────────────────────────────────────
create or replace function public.search_patients_by_name(p_q text)
returns setof public.sync_rows
language sql
stable
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
  with q as (
    select nullif(trim(coalesce(p_q, '')), '') as needle
  )
  select s.* from public.sync_rows s, q
   where q.needle is not null
     and s.user_id = auth.uid()
     and s.entity = 'patients'
     and s._deleted = false
     and s.payload->>'name' ilike '%' ||
         replace(replace(replace(q.needle, '\', '\\'), '%', '\%'), '_', '\_') ||
         '%' escape '\'
   order by s.txid desc
   limit 50
$function$;

comment on function public.search_patients_by_name(text) is
  'م474 — بحثُ مريضٍ بالاسمِ (يحتوي، منظَّفُ المحارف) عند الغيابِ المحلي. '
  'INVOKER فوق sync_rows بفلتر auth.uid()، على نمط search_patients_by_file_code '
  'حرفياً. قراءةٌ فقط.';

revoke all on function public.search_patients_by_name(text) from public;
revoke all on function public.search_patients_by_name(text) from anon;
grant execute on function public.search_patients_by_name(text) to authenticated;

-- ── ② ملفُّ المريضِ الكاملُ ──────────────────────────────────────────────
--
--  الربطُ اسميٌّ افتراضياً (مفتاحُ المريض `TRIM(name)` حين الهويةُ الهاتفيةُ
--  مطفأة) وهوياتيٌّ (`p:هاتف:اسم` / `n:اسم`) حين مفعّلة — والعميلُ يرسل
--  الاثنين معاً (المفتاحُ والاسمُ المطبَّع) فتغطّي الدالّةُ الوضعين بلا
--  معرفةٍ بوضعِ العميل. `nullif` يحوّل الفارغَ إلى NULL فيُقصي فرعَه
--  (مقارنةُ NULL ليست صادقةً أبداً) فلا يطابق فارغٌ فارغاً.
create or replace function public.fetch_patient_history(p_key text, p_name text)
returns setof public.sync_rows
language sql
stable
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
  with k as (
    select nullif(trim(coalesce(p_key, '')), '') as key,
           nullif(trim(coalesce(p_name, '')), '') as nm
  )
  select s.* from public.sync_rows s, k
   where (k.key is not null or k.nm is not null)
     and s.user_id = auth.uid()
     and s.entity in ('patients', 'records', 'prosthetics', 'debts',
                      'appointments', 'xrays', 'queue_patients')
     and ((s.entity = 'patients'
           and (s.id = k.key or nullif(trim(s.payload->>'name'), '') = k.nm))
          or (s.entity <> 'patients'
           and (nullif(trim(s.payload->>'patient_id'), '') = k.key
                or nullif(trim(s.payload->>'patient_name'), '') = k.nm)))
   order by s.txid desc
   limit 2000
$function$;

comment on function public.fetch_patient_history(text, text) is
  'م474 — ملفُّ مريضٍ كاملٌ (مفتاحٌ أو اسمٌ مطبَّع) عند فتحِ الملفّ بلا سحبِ '
  'التاريخ. INVOKER فوق sync_rows بفلتر auth.uid(). قراءةٌ فقط.';

revoke all on function public.fetch_patient_history(text, text) from public;
revoke all on function public.fetch_patient_history(text, text) from anon;
grant execute on function public.fetch_patient_history(text, text) to authenticated;
