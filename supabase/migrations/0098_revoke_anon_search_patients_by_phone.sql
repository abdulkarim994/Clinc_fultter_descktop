-- ============================================================================
--  P0-أمن / هجرة 0098 — سحبُ تنفيذ `search_patients_by_phone` من `anon`
-- ============================================================================
--
--  ✅ **مطبَّقةٌ على الإنتاج** (2026-10-09 · تحقّقٌ حيّ: `anon=false` ·
--  `authenticated=true` · `service_role=true`). هذا الملفُّ تثبيتٌ للمصدر
--  ليطابق الواقع — لا يُعاد تطبيقه.
--
--  ## لماذا
--
--  نظيرُ 0097 (`search_patients_by_file_code`) بُنيت نظيفةً وسُحب `anon` منها.
--  أمّا نظيرتُها القديمة `search_patients_by_phone` فبقيت **مكشوفةً لـ`anon`**
--  سنوات (مقيسٌ 2026-10-07 ثم 2026-10-08). وهذا **نظافةُ منحٍ لا إغلاقُ ثغرةٍ
--  مستغَلّة**: الدالّةُ `INVOKER` وتفلتر بـ`auth.uid()`، وهي `null` لدور `anon`
--  ⇒ **صفرُ صفوفٍ على أيِّ حال**. لكنّ تقليلَ السطح مبدأٌ صحيح، ويُزيل تبايناً
--  محرجاً بين دالّتين متطابقتين في الشكل.
--
--  ## ما تفعله — صفرُ DDL على البيانات
--
--   * لا جدولَ · لا عمودَ · لا فهرس. لا تمسّ مسارَ كتابة.
--   * `revoke` من `public` (الدورُ الزائف) **و** من `anon` (المنحةُ الصريحةُ التي
--     تضعها صلاحياتُ Supabase الافتراضية — الدرسُ نفسُه الموثَّقُ في 0097).
--   * إعادةُ `grant` لـ`authenticated` (كانت وما زالت — تصريحٌ وقائيّ).
--
--  ## الأثرُ والتراجع
--
--  أثرُ المستخدم **صفر**: التطبيقُ ينادي الدالّةَ بعد الدخول بدور
--  `authenticated`. والتراجعُ بإعادةِ المنح:
--      grant execute on function public.search_patients_by_phone(text) to anon;
--
--  ## ملاحظةٌ للسياق (خارج نطاق هذه الهجرة)
--
--  بقيّةُ دوالّ `public` المكشوفة لـ`anon` فُحصت (2026-10-09): الثلاثُ `DEFINER`
--  (`admin_user_row` · `clinics_enforcement_on` · `sync_profile_from_auth`)
--  غيرُ مستغلَّة (`_admin_guard` يرفع · علمُ إعدادٍ فقط · دالّةُ مُشغِّلٍ لا
--  تُنادى عبر RPC)، والنظائرُ `search_*_by_name` و`search_debts_by_name`
--  `INVOKER` تحميها RLS. فلم يُوسَّع نطاقُ هذه الهجرة.
-- ============================================================================

revoke all on function public.search_patients_by_phone(text) from public;
revoke all on function public.search_patients_by_phone(text) from anon;
grant execute on function public.search_patients_by_phone(text) to authenticated;

comment on function public.search_patients_by_phone(text) is
  'بحثُ مريضٍ بالهاتف. INVOKER فوق sync_rows بفلتر auth.uid(). التنفيذُ محصورٌ '
  'بauthenticated (سُحب من anon في 0098 — نظافةُ منحٍ، صفرُ تغييرٍ سلوكيّ).';
