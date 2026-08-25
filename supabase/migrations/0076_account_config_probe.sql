-- ════════════════════════════════════════════════════════════════════════════
--  م199 — «هل هذا الحساب مهيَّأ؟» سؤالٌ للخادم بدل حكمٍ محليٍّ أعمى
-- ════════════════════════════════════════════════════════════════════════════
--
--  بلاغ المالك: حسابٌ مهيَّأ بالكامل على الهاتف (مركزٌ وعيادات ومعالجات
--  ونسبٌ ومخابر) يُعامَل عند أول دخولٍ من الكمبيوتر **كحسابٍ جديد**، فيطلب
--  إعداداً من الصفر ثم تختلف إعدادات الجهازين.
--
--  الجذر المقيس — وليس في ويندوز: لا فرعَ منصّةٍ في مسار الدخول كله، وويندوز
--  ليس إلا أولَ جهازٍ **ثانٍ** (إعادةُ تنصيبٍ على الأندرويد تُنتجه حرفياً).
--  الحكمُ في `isSetupComplete` **محليٌّ بحت**: علمٌ في `metadata` لا يُزامن،
--  و`app.config` المحلي. وعلى جهازٍ نظيف كلاهما فارغ، فالحكم «جديد» — ثم
--  يُطلب سحبٌ واحدٌ يُبتلع فشله (`catch (_) {}`) بميزانية 20 ثانية لدورةٍ
--  كاملة بينما صفحةُ RPC واحدة مسموحٌ لها 30. فأيُّ تعثّرٍ ⇒ معالجُ إعداد.
--
--  والحكم الصحيح لا يمكن أن يكون محلياً: «لا أعرف» ليست «جديد». فهذه الدالة
--  تسأل الخادم سؤالاً واحداً رخيصاً قبل إظهار المعالج، وتُعيد **نفس** قاعدة
--  العميل حرفاً بحرف كي لا يفترق الحكمان:
--
--      مهيَّأ = اسمُ مركزٍ حقيقي  ∧  عيادةٌ واحدة على الأقل
--               ∧  (لا معالجَ جارٍ — setupStep غائب أو بلغ 3)
--
--  والاسمان `DENTSHINE` و«طب الأسنان الرقمي» مرفوضان كما في
--  `onboarding_service.dart` (defaultCenterName / legacyDefaultCenterName):
--  هما القيمتان الافتراضيتان، فوجودُهما ليس تهيئة.
--
--  ولأن تجميع العيادات دقيقٌ أصلاً (كتلةٌ قديمة ∪ صفوفُ عناصرَ حيّة، مع
--  إسقاطِ ما غطّته شاهدةُ قبر) نعيد استخدام `clinic_names` من م192 بدل
--  إعادة كتابة المنطق — مصدرٌ واحد فلا يفترق التجميعان.
--
--  قراءةٌ فقط: لا تكتب صفاً ولا تلمس بياناً.

create or replace function public.account_config_probe()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_uid     uuid := (select auth.uid());
  v_name    text;
  v_clinics jsonb;
  v_step    text;
  v_rows    int := 0;
  v_ok      boolean;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  -- اسم المركز: صفُّ الورقة المستقل أولاً (مصدرُ الحقيقة بعد v30)، ثم
  -- الكتلة القديمة تراجعاً لحسابٍ لم يُكتب منه شيءٌ بعد الترقية.
  select coalesce(
      (select nullif(btrim(s.payload->'value'->>'v'), '')
         from public.sync_rows s
        where s.user_id = v_uid and s.entity = 'settings'
          and s.id = 'cfg:s:centerName'
          and coalesce(s._deleted, false) = false),
      (select nullif(btrim(s.payload->'value'->>'centerName'), '')
         from public.sync_rows s
        where s.user_id = v_uid and s.entity = 'settings'
          and s.id = 'app.config'
          and coalesce(s._deleted, false) = false))
    into v_name;

  v_clinics := coalesce(public.clinic_names(v_uid), '[]'::jsonb);

  select nullif(btrim(s.payload->'value'->>'v'), '')
    into v_step
    from public.sync_rows s
   where s.user_id = v_uid and s.entity = 'settings'
     and s.id = 'cfg:s:setupStep'
     and coalesce(s._deleted, false) = false;
  if v_step is null then
    -- تراجعٌ للكتلة القديمة (حسابٌ كُتب قبل v30).
    select nullif(btrim(s.payload->'value'->>'setupStep'), '')
      into v_step
      from public.sync_rows s
     where s.user_id = v_uid and s.entity = 'settings'
       and s.id = 'app.config'
       and coalesce(s._deleted, false) = false;
  end if;

  select count(*) into v_rows
    from public.sync_rows s
   where s.user_id = v_uid and s.entity = 'settings'
     and coalesce(s._deleted, false) = false;

  v_ok := v_name is not null
      and v_name <> 'DENTSHINE'
      and v_name <> 'طب الأسنان الرقمي'
      and jsonb_array_length(v_clinics) > 0
      -- معالجٌ انقطع (خطوة 1 أو 2) ⇒ ليس مهيَّأً: يُستأنف لا يُتجاوز.
      and (v_step is null or coalesce((v_step)::numeric, 0) >= 3);

  return jsonb_build_object(
    'configured',    v_ok,
    'center_name',   coalesce(v_name, ''),
    'clinics',       v_clinics,
    'clinic_count',  jsonb_array_length(v_clinics),
    'setup_step',    v_step,
    -- عددُ صفوف الإعدادات: تشخيصٌ يميّز «حسابٌ فارغ تماماً» من «حسابٌ فيه
    -- إعداداتٌ لكن معالجه لم يُختم» — الأول جديدٌ حقاً والثاني يُستأنف.
    'settings_rows', v_rows,
    'server_time',   to_char(now() at time zone 'utc',
                             'YYYY-MM-DD"T"HH24:MI:SS"Z"')
  );
exception
  when invalid_text_representation then
    -- setupStep بقيمةٍ غير رقمية (بيانٌ تالف): نعامله كغائب لا كمانعٍ للدخول.
    return jsonb_build_object(
      'configured',   v_name is not null
                        and v_name <> 'DENTSHINE'
                        and v_name <> 'طب الأسنان الرقمي'
                        and jsonb_array_length(v_clinics) > 0,
      'center_name',  coalesce(v_name, ''),
      'clinics',      v_clinics,
      'clinic_count', jsonb_array_length(v_clinics),
      'setup_step',   null,
      'settings_rows', v_rows
    );
end;
$$;
revoke all on function public.account_config_probe() from public, anon;
grant execute on function public.account_config_probe() to authenticated;
