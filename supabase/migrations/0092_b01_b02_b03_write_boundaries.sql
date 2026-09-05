-- ============================================================================
--  0092 — B-01 + B-02 + B-03: حدودُ الكتابة على الخادم (الثلاثةُ المثبتةُ عملياً)
-- ============================================================================
--
--  المصدر: ملفُّ تسليم المالك الأمنيّ (2026-09-05) — B-01 وB-02 وB-03، وكلُّها
--  «مثبتةٌ عملياً عبر HTTP» في التقرير. الإذن: «الصلاحيةُ لكافة التعديلات».
--
--  ## القياسُ الذي حكم التصميم (ولولاه لتعطّل التطبيق)
--  ① التطبيقُ **لا يلمس أيَّ جدولٍ مباشرة**: كلُّ اتصاله عبر `/rest/v1/rpc`
--     بتسعةَ عشرَ اسماً — وليس فيها `record_storage_delta` ولا أيُّ جدول.
--  ② كُتّابُ `devices` **كلُّهم DEFINER** (activate_code · verify_license ·
--     admin_force_logout · admin_reset_devices · admin_revoke_device) ⇒ سحبُ
--     DML من العميل لا يعطّل مساراً شرعياً.
--  ③ كاتبُ `sync_rows` الأساسيّ `apply_changes` **INVOKER** ⇒ سحبُ DML منه
--     يعطّل المزامنةَ كلَّها (تحذيرُ التقرير حرفياً) ⇒ البوابةُ محفّزٌ لا سحب.
--  ④ **أقسامُ sync_rows الأربعةُ والستون: صفرُ منحٍ للعميل** ⇒ لا مدخلَ
--     مباشرٌ إلى قسمٍ يتخطّى محفّزَ الجدول الأب.
--  ⑤ `user_data`: **لا دالّةَ تكتبه إطلاقاً** ⇒ منحُ DML للعميل سطحٌ بلا وظيفة.
--
--  ## التراجع
--    drop trigger trg_sync_rows_license_gate on public.sync_rows;
--    drop trigger trg_applied_ops_license_gate on public.applied_ops;
--    drop function app_private.assert_write_licensed();
--    grant insert, update, delete on public.devices to authenticated;   -- ...إلخ
--    grant execute on function public.record_storage_delta(bigint,integer) to authenticated;
--  وإعادةُ activate_code من نسخة ما قبل الهجرة (live_defs/activate_code_0.sql).

begin;

-- ══ B-01 — بوابةُ الاشتراك تُفرض على **كلِّ** مداخل الكتابة ═══════════════
--
--  كان `apply_changes` يرفض المزامنةَ لمشتركٍ منتهٍ، لكنّ الإدراجَ المباشرَ
--  في `sync_rows` ينجح بـ201 (مثبتٌ في التقرير) لأنّ RLS تعزل المالكَ ولا
--  تعرف الاشتراك، والمحفّزُ الموجودُ يضبط `server_seq` ولا يفرض ترخيصاً.
--
--  الحلُّ محفّزٌ **على مستوى العبارة** (لا الصفّ): فحصُ تفويضٍ واحدٌ لكلِّ
--  عبارةٍ لا يعتمد على محتوى الصفوف — فلا ثمنَ على دفعات المزامنة الكبيرة.
create or replace function app_private.assert_write_licensed()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_claims text := current_setting('request.jwt.claims', true);
  v_uid    uuid;
begin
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
    return null;                                  -- مسؤولٌ موثَّق
  end if;
  if not public.license_allows_sync(v_uid) then
    -- «حجبٌ بلا مخرجٍ ممنوع»: الرسالةُ تقول ما العمل، والقراءةُ **غيرُ
    --  ممنوعة** (تصديرُ بيانات المالك بعد الانتهاء باقٍ كما هو).
    raise exception 'subscription inactive: renew to sync (read/export remain available)'
      using errcode = '42501';
  end if;
  return null;
end;
$$;

revoke all on function app_private.assert_write_licensed() from public;

drop trigger if exists trg_sync_rows_license_gate on public.sync_rows;
create trigger trg_sync_rows_license_gate
  before insert or update or delete on public.sync_rows
  for each statement execute function app_private.assert_write_licensed();

drop trigger if exists trg_applied_ops_license_gate on public.applied_ops;
create trigger trg_applied_ops_license_gate
  before insert or update or delete on public.applied_ops
  for each statement execute function app_private.assert_write_licensed();

-- ══ B-02 — مقاعدُ الأجهزة: مسارٌ خادميٌّ واحد ═══════════════════════════════
--  الإدراجُ الذاتيُّ المباشرُ كان يمنح مقعداً ثانياً على حساب حدُّه واحد
--  (verify_license يعيد device_count=2 · max_devices=1 · hw_seat=kept).
revoke insert, update, delete on public.devices from anon, authenticated;

-- ══ B-03 — العدّادُ المعتمد لا يُحرّكه العميل ═══════════════════════════════
--  `record_storage_delta` بصفة المستخدم العادي خفّضت العدّادَ إلى صفرٍ بلا
--  حذفِ ملفٍ فانقلب قرارُ البوابة. والتطبيقُ **لا ينادِيها** (جردةُ RPC).
revoke execute on function public.record_storage_delta(bigint, integer) from anon, authenticated, public;
revoke insert, update, delete on public.storage_usage      from anon, authenticated;
revoke insert, update, delete on public.storage_by_device   from anon, authenticated;

-- سطحٌ بلا وظيفة: لا دالّةَ تكتب user_data إطلاقاً.
revoke insert, update, delete on public.user_data from anon, authenticated;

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

  -- ══ B-02 (م365) — التفعيلُ لا يخلق مقعداً ══════════════════════════════
  --  كان يُدرج المقعدَ **بلا حدٍّ ولا إنفاذ** قبل نداء verify_license، فكان
  --  التفعيلُ مدخلاً ثانياً يتجاوز حدَّ الأجهزة (البند B-02، فرعُ activate_code).
  --  الآن: مقعدٌ **موجودٌ** يُحدَّث وصفُه فقط، والمقعدُ الجديد يُترك لـ
  --  verify_license المنادى بعد أسطرٍ في **المعاملة نفسِها** — وهو المخصِّصُ
  --  الوحيد الذي يطبّق الحدَّ والإنفاذ. فلا يفشل تفعيلُ كودٍ مدفوعٍ بسبب
  --  الحدّ (الاشتراكُ يُفعَّل)، ولا يُخلق مقعدٌ فوق الحدّ.
  if v_device_id is not null then
    update public.devices set
      platform    = coalesce(nullif(p_device->>'platform',''),    platform),
      model       = coalesce(nullif(p_device->>'model',''),       model),
      app_version = coalesce(nullif(p_device->>'app_version',''), app_version),
      last_seen   = now()
    where user_id = v_uid and device_id = v_device_id;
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
$function$
;

insert into supabase_migrations.schema_migrations (version, name)
values ('0092', 'b01_b02_b03_write_boundaries')
on conflict (version) do nothing;

commit;
