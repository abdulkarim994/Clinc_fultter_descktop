-- ============================================================================
-- 0073 — م195: «الكود هو مصدر الحقيقة» + خروجٌ قسريٌّ بلا دالة حافة
-- ============================================================================
--
--  ثلاثة أعطالٍ مقيسة على حساب المالك (dam3t7zn995) — لا مفترضة:
--
--   ١) **الأكواد لا تُفعَّل إطلاقاً — عطلٌ أدخلته 0069 (م192/ج).**
--      أرقامه: used_bytes = 2,208,993 · storage_usage.quota_bytes = 1,048,576
--      (تجاوزٌ فرديٌّ ضبطته اللوحة) · وخطته تعطي storage_mb = 3.
--      حارس التخزين كان يحسب الحصة الجديدة بـ coalesce(v_overq, ...) —
--      **فالتجاوز الفردي القديم يفوز دائماً**، فيصير 2.1م.ب > 1م.ب ويُرفض
--      كل كود: التجديد، والترقية، وحتى خطةٌ بعشرة جيجا. أي أن الحارس كان
--      يمنع **الفعل الذي يحلّ المشكلة نفسها**. (بلاغ المالك: «الأكواد ما
--      عم تتطبق… أي خطة وبختار تجديد ما عم تتطبق».)
--
--   ٢) **قاعدة المالك مخترقة:** «الأصل دائماً لازم الكود هو يلي يحدد كل شي»
--      — وتجاوزٌ إداريٌّ قديم كان يعيش فوق كودٍ جديد إلى الأبد، فيبدو أن
--      «فقط تعديل الحدود من اللوحة يعمل».
--
--   ٣) **«خروج من كل الأجهزة» يفشل:** دالة الحافة admin-user-op تعيد
--      `invalid JWT: token is malformed` (لقطة المالك) — عطلُ إعدادٍ في
--      Supabase لا كود. وترتيبُ م194 جعل فشلَها يقتل رفعَ الحقبة بعدها.
--
--  القرارات (بموافقة المالك 2026-08-24):
--   • التفعيل **يطهّر** كل تجاوزٍ إداريٍّ سابق ⇒ الحدود تعود من الخطة.
--     تُستثنى extra_storage_mb (خدمةٌ مدفوعة اشتراها، لا حدٌّ عالق).
--   • تجاوزُ المساحة **يُحذِّر ولا يمنع**: الاشتراك يُفعَّل، ورفعُ الصور
--     يبقى مصدوداً بحارس 0058 حتى يحرّر مساحة — «لا حذف تلقائي» محفوظة.
--   • الخروج القسري يصير SQL خالصاً فيعمل بلا دالة الحافة.

-- ── ١) تطهير الحدود: يعيد الحساب إلى ما تقوله الخطة وحدها ────────────────────
-- يُنادى من activate_code وadmin_renew_subscription. يُبقي extra_storage_mb.
create or replace function public.reset_limits_to_plan(p_user uuid)
returns void
language plpgsql
security definer
set search_path to ''
as $$
begin
  -- (أ) التجاوز الفردي للتخزين يُمحى ⇒ storage_quota_bytes يعود لحساب
  --     الخطة (أساس + إضافية). كان بقاؤه يجعل كل كودٍ جديد بلا أثر.
  update public.storage_usage
     set quota_bytes = null
   where user_id = p_user and quota_bytes is not null;

  -- (ب) limits_override: تُنظَّف من حدود الخطة العالقة، وتبقى المفاتيح
  --     التي لا تحدّدها الخطة: extra_storage_mb (مدفوعة) وactive_clinics
  --     (اختيارُ المستخدم — يُعاد حسمه بحدّ الخطة الجديدة في 0071/م194).
  update public.subscriptions
     set limits_override = (coalesce(limits_override, '{}'::jsonb)
                             - 'max_clinics' - 'max_devices' - 'storage_mb'),
         updated_at = now()
   where user_id = p_user;
end;
$$;
revoke all on function public.reset_limits_to_plan(uuid) from public, anon;
grant execute on function public.reset_limits_to_plan(uuid) to authenticated;

-- ── ٢) خروجٌ قسريٌّ بـ SQL خالص (لا يعتمد على دالة الحافة) ──────────────────
-- يرفع الحقبة (فيكتشفها كل جهاز عند أول verify_license) **ويُبطل** كل صفوف
-- الأجهزة (فلا مقعد محتلّ). لا يمسّ أي بيانات حساب.
-- دالةٌ بنفس الاسم موجودة بنوعٍ راجعٍ مختلف (نظامٌ أقدم) — تُسقط أولاً.
drop function if exists public.admin_force_logout(uuid);

create or replace function public.admin_force_logout(p_user uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_actor  uuid := (select auth.uid());
  v_email  text := public._admin_guard();
  v_target text;
  v_epoch  bigint;
  v_devs   int;
begin
  update public.subscriptions
     set session_epoch = coalesce(session_epoch, 0) + 1,
         updated_at = now()
   where user_id = p_user
  returning session_epoch into v_epoch;

  if v_epoch is null then
    insert into public.subscriptions (user_id, status, session_epoch, updated_at)
    values (p_user, 'none', 1, now())
    on conflict (user_id) do update
      set session_epoch = coalesce(public.subscriptions.session_epoch, 0) + 1,
          updated_at = now()
    returning session_epoch into v_epoch;
  end if;

  update public.devices set revoked = true
   where user_id = p_user and revoked = false;
  get diagnostics v_devs = row_count;

  select email into v_target from auth.users where id = p_user;
  insert into public.admin_audit
    (actor, actor_email, action, target_user, target_email, detail)
  values (v_actor, v_email, 'force_logout', p_user, v_target,
          jsonb_build_object('new_epoch', v_epoch, 'devices_revoked', v_devs));

  return jsonb_build_object('epoch', v_epoch, 'devices_revoked', v_devs);
end;
$$;
revoke all on function public.admin_force_logout(uuid) from public, anon;
grant execute on function public.admin_force_logout(uuid) to authenticated;

-- ── ٣) activate_code v4 — الكود يحدّد كل شيء، والمساحة تحذيرٌ لا مانع ───────
CREATE OR REPLACE FUNCTION public.activate_code(p_code text, p_device jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid     uuid := (select auth.uid());
  v_email   text;
  v_hash    text;
  c         public.activation_codes%rowtype;
  v_window  timestamptz := date_trunc('hour', now());
  v_attempts int;
  v_starts  timestamptz;
  v_expires timestamptz;
  v_device_id text := nullif(p_device->>'device_id', '');
  -- م195 — تحذير المساحة (لا منع)
  v_plan    public.plans%rowtype;
  v_newf    jsonb;
  v_extra   bigint;
  v_newq    bigint;
  v_used    bigint;
  v_over    boolean := false;
  v_payload jsonb;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  insert into app_private.rate_limit (key, window_start, count)
  values ('activate:' || v_uid::text, v_window, 1)
  on conflict (key, window_start) do update set
    count = app_private.rate_limit.count + 1
  returning count into v_attempts;

  if v_attempts > 8 then
    raise exception 'rate limited: too many activation attempts, try later'
      using errcode = 'P0001';
  end if;

  v_hash := encode(extensions.digest(coalesce(p_code, ''), 'sha256'), 'hex');

  select * into c from public.activation_codes
   where code_hash = v_hash
   for update;

  if c.id is null then
    raise exception 'invalid activation code' using errcode = 'P0001';
  end if;
  if c.status <> 'unused' then
    raise exception 'activation code already used or revoked' using errcode = 'P0001';
  end if;

  select email into v_email from auth.users where id = v_uid;

  v_starts  := coalesce(c.starts_at, now());
  if c.expires_at is not null then
    v_expires := c.expires_at;
  elsif c.duration_days is not null then
    v_expires := v_starts + make_interval(days => c.duration_days);
  else
    v_expires := null;
  end if;

  update public.activation_codes
     set status        = 'used',
         bound_user_id  = v_uid,
         bound_email    = v_email,
         used_at        = now(),
         updated_at     = now()
   where id = c.id;

  insert into public.subscriptions
    (user_id, plan_id, status, starts_at, expires_at, features, trial, activated_code_id, updated_at)
  values
    (v_uid, c.plan_id, 'active', v_starts, v_expires, coalesce(c.features, '{}'::jsonb), false, c.id, now())
  on conflict (user_id) do update set
    plan_id           = excluded.plan_id,
    status            = 'active',
    starts_at         = excluded.starts_at,
    expires_at        = excluded.expires_at,
    features          = excluded.features,
    trial             = false,
    activated_code_id = excluded.activated_code_id,
    updated_at        = now();

  -- ★ م195 — **الكود يحدّد كل شيء**: يُطهَّر كل تجاوزٍ إداريٍّ سابق فتعود
  --   الحدود من الخطة الجديدة. هذه هي النقطة التي كان غيابها يجعل التفعيل
  --   «بلا أثر» ويُبقي حدوداً قديمة عالقة.
  perform public.reset_limits_to_plan(v_uid);

  -- ★ م195 — المساحة: **تحذيرٌ لا مانع** (قرار المالك). يُقاس ضد حصة الخطة
  --   الجديدة وحدها (أساس + الإضافية الناجية) — لا ضد التجاوز الذي طُهِّر.
  select * into v_plan from public.plans where id = c.plan_id;
  v_newf := coalesce(v_plan.features, '{}'::jsonb) || coalesce(c.features, '{}'::jsonb);
  select nullif(limits_override->>'extra_storage_mb','')::bigint into v_extra
    from public.subscriptions where user_id = v_uid;
  v_newq := (coalesce(nullif(v_newf->>'storage_mb', '')::bigint, 200)
             + coalesce(v_extra, 0)) * 1048576;
  select coalesce(used_bytes, 0) into v_used
    from public.storage_usage where user_id = v_uid;
  v_used := coalesce(v_used, 0);
  v_over := v_used > v_newq;

  if v_device_id is not null then
    insert into public.devices (user_id, device_id, platform, model, app_version, first_seen, last_seen)
    values (v_uid, v_device_id,
            nullif(p_device->>'platform',''),
            nullif(p_device->>'model',''),
            nullif(p_device->>'app_version',''),
            now(), now())
    on conflict (user_id, device_id) do update set
      platform    = coalesce(excluded.platform,    public.devices.platform),
      model       = coalesce(excluded.model,       public.devices.model),
      app_version = coalesce(excluded.app_version, public.devices.app_version),
      last_seen   = now();
  end if;

  insert into public.admin_audit (actor, actor_email, action, target_user, target_email, detail)
  values (v_uid, v_email, 'code_activated', v_uid, v_email,
          jsonb_build_object('code_prefix', c.code_prefix, 'plan_id', c.plan_id,
                             'code_id', c.id, 'storage_over', v_over,
                             'used', v_used, 'new_quota', v_newq));

  -- الحمولة القياسية + تحذير المساحة إن وُجد (يعرضه التطبيق نافذةَ خيارين
  -- **بعد** نجاح التفعيل؛ ورفعُ الصور يبقى مصدوداً بحارس 0058 حتى التحرير).
  v_payload := public.verify_license(p_device);
  if v_over then
    v_payload := v_payload || jsonb_build_object(
      'storage_over_after', jsonb_build_object(
        'used', v_used, 'quota', v_newq, 'over', v_used - v_newq));
  end if;
  return v_payload;
end;
$function$;
revoke all on function public.activate_code(text, jsonb) from public, anon;
grant execute on function public.activate_code(text, jsonb) to authenticated;

-- ── ٤) admin_renew_subscription — يطهّر الحدود كذلك (نفس القاعدة) ───────────
-- نغلّف القائمة بلا إعادة كتابتها: نستدعي الأصل ثم نطهّر. (اسمٌ داخليّ
-- مؤقّت غير ممكن هنا، فنكتب الغلاف بمنطقٍ صريح مطابقٍ لعقدها.)
do $$
declare v_def text;
begin
  select pg_get_functiondef(p.oid) into v_def
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'admin_renew_subscription';
  if v_def is null then
    raise notice 'admin_renew_subscription غائبة — تخطٍّ';
  end if;
end $$;

create or replace function public.admin_renew_and_reset(
  p_user uuid, p_days integer, p_plan text, p_from_now boolean)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_res jsonb;
begin
  perform public._admin_guard();
  -- التجديد الأصلي (لا نغيّر عقده ولا سلوكه).
  v_res := public.admin_renew_subscription(p_user, p_days, p_plan, p_from_now);
  -- ★ م195 — ثم تطهير الحدود: التجديد/تغيير الخطة من اللوحة يعيد الحدود
  --   من الخطة كما يفعل الكود — فلا يبقى حدٌّ إداريٌّ عالق.
  perform public.reset_limits_to_plan(p_user);
  return coalesce(v_res, '{}'::jsonb)
         || jsonb_build_object('limits_reset', true);
end;
$$;
revoke all on function public.admin_renew_and_reset(uuid, integer, text, boolean)
  from public, anon;
grant execute on function public.admin_renew_and_reset(uuid, integer, text, boolean)
  to authenticated;
