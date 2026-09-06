-- م374 — نافذةُ إتمامِ ما بدأ بعد انتهاء الاشتراك
--
-- قرارُ المالك: بعد الانتهاء يصير التطبيقُ بوضع القراءة، **وثلاثةُ
-- استثناءات** أُقرّت: رفعُ ما أُدخل قبل الانتهاء · تعليمُ موعدٍ محجوزٍ
-- سلفاً «حضر» · (ومؤجّلاً) دفعاتُ الديون. والجامعُ بينها مبدأٌ واحد:
--
--        «إتمامُ ما بدأ قبل الانتهاء — لا بدءُ جديد»
--
-- 🔴 ولماذا محفّزٌ ثانٍ لا شرطٌ في القائم؟ لأنّ `trg_sync_rows_license_gate`
-- **على مستوى الجملة لا الصفّ** (مقيس: `tgtype & 1 = 0`) ⇒ **لا يرى
-- الصفوفَ إطلاقاً**، وقاعدةُ الاستثناء صفّيةٌ بطبعها.
--
-- والتقسيمُ بينهما يحفظ الأداء: الجمليُّ يحسم **مرّةً واحدةً** ويكتب
-- الحكمَ في متغيّرٍ محلّيٍ للمعاملة؛ والصفّيُّ يقرأ ذلك المتغيّرَ (قراءةٌ
-- رخيصةٌ جداً) ويعود فوراً للمشترك السليم ⇒ **صفرُ كلفةٍ على من يدفع**.
--
-- و(أ) «الصفُّ موجودٌ على الخادم» **حقيقةٌ خادميةٌ لا يملك العميلُ
-- تلفيقَها** — بخلاف (ب) `_hlc` الذي يصنعُه الجهازُ فيمكن تقديمُه.
-- ولذلك **النافذةُ الزمنيةُ شرطٌ لازمٌ معهما**: بعدها لا شيء.

-- ١) الحارسُ الجمليُّ: يحسم وينشر الحكمَ للمحفّز الصفّيّ.
create or replace function app_private.assert_write_licensed()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_claims text := current_setting('request.jwt.claims', true);
  v_uid    uuid;
  v_grace  int;
  v_exp    timestamptz;
begin
  -- م374 — الحكمُ يُكتب في **كلِّ** مسارٍ (ولو المعفى) كي لا تتسرّب قيمةٌ
  -- قديمةٌ من جملةٍ سابقةٍ في المعاملة نفسِها.
  perform set_config('app_private.write_gate', 'ok', true);

  if v_claims is null or v_claims = '' then
    return null;                                  -- اتصالٌ مباشرٌ بالقاعدة
  end if;
  if coalesce((v_claims::jsonb ->> 'role') = 'service_role', false) then
    return null;                                  -- دورُ الخدمة
  end if;
  v_uid := (select auth.uid());
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if public.is_admin() then
    return null;                                  -- مسؤولٌ موثّق
  end if;
  if public.license_allows_sync(v_uid) then
    return null;                                  -- اشتراكٌ سارٍ
  end if;

  -- م374 — منتهٍ: هل نحن داخل **نافذة الإتمام**؟
  -- طولُها من `app_private.config` مفتاح `gate` ⇒ `grace_write_days`
  -- (الغائبُ = 7؛ والصفرُ = **إطفاءُ طوارئ** يعيد السلوكَ القديم بلا DDL).
  v_grace := coalesce(
    (select (value ->> 'grace_write_days')::int
       from app_private.config where key = 'gate'), 7);
  if v_grace > 0 then
    select max(s.expires_at) into v_exp
      from public.subscriptions s where s.user_id = v_uid;
    if v_exp is not null
       and now() <= v_exp + make_interval(days => v_grace) then
      perform set_config('app_private.write_gate', 'grace', true);
      return null;                                -- المحفّزُ الصفّيُّ يحسم لكلِّ صفّ
    end if;
  end if;

  -- «حجبٌ بلا مخرجٍ ممنوع»: الرسالةُ تقول ما العمل، والقراءةُ **غيرُ
  --  ممنوعة** (تصديرُ بيانات المالك بعد الانتهاء باقٍ كما هو).
  raise exception 'subscription inactive: renew to sync (read/export remain available)'
    using errcode = '42501';
end;
$function$;

-- ٢) الحارسُ الصفّيُّ: لا يعمل إلا داخل النافذة.
create or replace function app_private.assert_row_writable_in_grace()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_exp timestamptz;
  v_ms  bigint;
begin
  -- 🔴 المسارُ العاديُّ (مشترِكٌ سليمٌ أو خدمةٌ أو مسؤول): خروجٌ فوريٌّ
  -- بقراءةِ متغيّرٍ واحدة. والغيابُ يُعامَل معاملةَ `ok` لأنّ الحارسَ
  -- الجمليَّ يسبقُه حتماً ويكتبُه أبداً — فلا تغييرَ سلوكٍ لمن لا يمرُّ به.
  if coalesce(current_setting('app_private.write_gate', true), 'ok') <> 'grace' then
    if TG_OP = 'DELETE' then return OLD; end if;
    return NEW;
  end if;

  -- داخل النافذة: الحذفُ ليس إتماماً لعملٍ بدأ ⇒ يبقى ممنوعاً كما كان.
  if TG_OP = 'DELETE' then
    raise exception 'subscription inactive: renew to sync (read/export remain available)'
      using errcode = '42501';
  end if;

  -- (أ) تعديلُ صفٍّ **موجودٍ على الخادم سلفاً** ⇒ إتمامٌ مسموح.
  --     (يغطّي «حضر» وأيَّ تعديلٍ لموعدٍ أو سجلٍّ قديم. والفحصُ
  --     بالوجود لا بـ`TG_OP` لأنّ المزامنةَ تصل بـupsert: المحفّزُ يراها
  --     INSERT ولو كان الصفُّ موجوداً.)
  if exists (select 1 from public.sync_rows s
              where s.user_id = NEW.user_id
                and s.entity  = NEW.entity
                and s.id      = NEW.id) then
    return NEW;
  end if;

  -- (ب) صفٌّ جديدٌ لكنّ **طابعَه قبل الانتهاء** ⇒ تفريغُ عملٍ أوفلاين.
  select max(s.expires_at) into v_exp
    from public.subscriptions s where s.user_id = NEW.user_id;
  v_ms := nullif(split_part(coalesce(NEW._hlc, ''), ':', 1), '')::bigint;
  if v_exp is not null and v_ms is not null
     and v_ms <= (extract(epoch from v_exp) * 1000)::bigint then
    return NEW;
  end if;

  raise exception 'subscription inactive: renew to sync (read/export remain available)'
    using errcode = '42501';
end;
$function$;

drop trigger if exists trg_sync_rows_grace_row on public.sync_rows;
-- الترتيبُ أبجديّ: `grace_row` تسبق `seq` ⇒ الحسمُ قبل ختم server_seq.
create trigger trg_sync_rows_grace_row
  before insert or update or delete on public.sync_rows
  for each row execute function app_private.assert_row_writable_in_grace();

-- ٣) طولُ النافذة ظاهرٌ وقابلٌ للضبط بلا DDL (والصفرُ إطفاءُ طوارئ).
update app_private.config
   set value = value || jsonb_build_object('grace_write_days', 7)
 where key = 'gate';
