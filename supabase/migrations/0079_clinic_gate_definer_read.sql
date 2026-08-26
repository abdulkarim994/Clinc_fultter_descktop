-- ============================================================================
--  م211 — apply_changes v8: بوابةُ الإنفاذ تُقرأ بدالة SECURITY DEFINER
-- ============================================================================
--
--  بلاغ المالك: «إعادةُ تسمية العيادة لا تتزامن — كل تسمية تنشئ اسماً
--  جديداً — وتسجيلُ الخروج يفشل على المنصّتين».
--
--  الجذر المقيس (مُثِّل تنفيذياً بدور authenticated داخل begin/rollback):
--   apply_changes هي SECURITY INVOKER، وحارسُ العيادات الذي أدخلته 0078
--   يقرأ app_private.config مباشرةً — ودور authenticated لا يملك USAGE
--   على تلك الـschema ⇒ أي دفعةٍ فيها مفتاحُ عيادةٍ جديد لحسابٍ له
--   max_clinics ترمي «42501 permission denied» فتموت الدفعةُ كلُّها —
--   وإعادةُ التسمية (شاهدة+إضافة) دفعةٌ كهذه دائماً. العميل يعيد 8 مرات
--   ثم يحجر الدفعةَ كلَّها (حتى 200 صفٍّ بريء) — وهذا بالضبط ما جاءت
--   0078b لتمنعه.
--
--  ملاحظةُ تسلسل: هذا الملف يوثّق ما طُبّق على الإنتاج مباشرةً يوم
--  2026-08-26 (قاعدة المشروع: الهجرات تُطبَّق مباشرة). والمستودع لا يحمل
--  ملفاً لـ0078b (طُبّقت على الإنتاج فقط) — ولذلك يُرقّع هذا الملفُ النصَّ
--  الحيَّ استبدالاً محكوماً بدل إعادة كتابة الجسم كله، فلا انحرافَ عن
--  0078b أياً كان نصُّها.
--
--  التحقق قبل الاعتماد (داخل rollback، بدور authenticated، حسابٌ حدُّه 1
--  وأسماؤه الحيّة 5): زوجُ التسمية applied:true ×2، وإضافةٌ ثالثة زائدة
--  rejected:clinics_over_limit — الحارسُ باقٍ والدفعةُ تنجو.

create or replace function public.clinics_enforcement_on()
returns boolean
language sql
stable
security definer
set search_path to 'app_private','pg_temp'
as $hf$
  select coalesce((select (value->>'enforce_clinics')::boolean
                     from app_private.config where key='gate'), false)
$hf$;

revoke all on function public.clinics_enforcement_on() from public;
grant execute on function public.clinics_enforcement_on() to authenticated, service_role;

do $mig$
declare
  src text := pg_get_functiondef('public.apply_changes(jsonb)'::regprocedure);
  patched text;
begin
  -- إن كانت الدالة نظيفة سلفاً (إعادةُ تطبيق) فلا شيء يُفعل.
  if position('app_private' in src) = 0 then
    raise notice 'm211: apply_changes already clean - nothing to patch';
    return;
  end if;
  patched := regexp_replace(src,
    'coalesce\(\s*\(select \(value->>''enforce_clinics''\)::boolean\s*from app_private\.config where key = ''gate''\), false\)',
    'public.clinics_enforcement_on()');
  if position('app_private' in patched) > 0 then
    raise exception 'm211: replacement missed target - live text drifted, patch manually';
  end if;
  if position('clinics_enforcement_on' in patched) = 0 then
    raise exception 'm211: patched text lacks helper call';
  end if;
  execute patched;
end
$mig$;
