-- ============================================================================
--  م475 / هجرة 0101 — المرضى النشطون بصفحات (قراءةٌ فقط)
-- ============================================================================
--
--  ## الغرض
--  أول تسجيل دخول لجهاز يسحب تاريخ الحساب كله (90 ألف سجل على الإنتاج،
--  و90 مريضاً فقط). المطلوب: تحميل المرضى **النشطين** أولاً — أي من له
--  زيارة (سجل/تركيبة) بتاريخ ≥ الآن − N شهراً — مع سجلاته الحديثة فقط.
--
--  ## تعريف النشاط (المعتمد في الكود، لا updated_at)
--  `last_visit` للمريض = أكبر `date` من سجلات/تركيبات المريض
--  (`cacheFromRecords`). فالمريض نشطٌ ⇔ يوجد له صفّ records/prosthetics
--  بـ`payload->>'date' >= cutoff`. المعرّف المرتبط: `payload->>'patient_id'`
--  (أو اسم المريض `patient_name` للسجلات القديمة بلا patient_id).
--
--  ## لماذا دالة خادمية لا استعلام عميل
--  الفلترة على الخادم تُخفّض النقل من عشرات الآلاف إلى عدد النشطين. وتُقسَّم
--  بصفحات بمفتاح keyset ثابت (`id`) فلا تُعاد صفحةٌ كاملةٌ من جديد.
--
--  ## ما لا تفعله
--   * لا DDL على البيانات ولا فهرس جديد (انظر الملاحظة أدناه).
--   * لا تمسّ pull_changes ولا المؤشر ولا أيَّ مسار كتابة ولا قرشاً.
--   * INVOKER + auth.uid() + RLS = عزلٌ كما 0097 حرفياً.
--
--  ## الكلفة وفهرس التاريخ
--  الاستعلام يبدأ بفهرس `(user_id, entity, patient_id)` ثم يرشّح التاريخ.
--  لم يُضَف فهرسٌ على `payload->>'date'` لأن m69 أسقطه لعدم نفعه، ولا
--  يُعاد إضافته قبل قياسٍ على حسابٍ كبير (يُكلّف كتابةً على كل إدراج).
--
--  ## التراجع: `drop function` يعيد الحال تماماً.
-- ============================================================================

create or replace function public.list_active_patients(
  p_months integer default 6,
  p_after_id text default null,
  p_limit integer default 200
)
returns setof public.sync_rows
language sql
stable
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
  with cfg as (
    select
      least(greatest(coalesce(p_months, 6), 1), 36) as months,
      least(greatest(coalesce(p_limit, 200), 1), 500) as lim
  ),
  cut as (
    select to_char(current_date - make_interval(months => (select months from cfg)),
                   'YYYY-MM-DD') as cutoff,
           (select lim from cfg) as lim
  ),
  -- المفاتيح النشطة: patient_id من سجلات/تركيبات حديثة، والاسم احتياطاً.
  active_keys as (
    select distinct nullif(trim(s.payload->>'patient_id'), '') as key,
                    nullif(trim(s.payload->>'patient_name'), '') as nm
      from public.sync_rows s, cut
     where s.user_id = auth.uid()
       and s.entity in ('records', 'prosthetics')
       and s._deleted = false
       and (s.payload->>'date') >= cut.cutoff
  )
  select p.* from public.sync_rows p
   where p.user_id = auth.uid()
     and p.entity = 'patients'
     and p._deleted = false
     and (p_after_id is null or p.id > p_after_id)
     and (
       p.id in (select key from active_keys where key is not null)
       or nullif(trim(p.payload->>'name'), '') in
          (select nm from active_keys where nm is not null)
     )
   order by p.id
   limit (select lim from cut);
$function$;

comment on function public.list_active_patients(integer, text, integer) is
  'م475 — المرضى النشطون (زيارة سجل/تركيبة ≥ الآن−N شهر) بصفحات keyset على id. '
  'INVOKER فوق sync_rows بفلتر auth.uid(). قراءةٌ فقط.';

revoke all on function public.list_active_patients(integer, text, integer) from public;
revoke all on function public.list_active_patients(integer, text, integer) from anon;
grant execute on function public.list_active_patients(integer, text, integer) to authenticated;
