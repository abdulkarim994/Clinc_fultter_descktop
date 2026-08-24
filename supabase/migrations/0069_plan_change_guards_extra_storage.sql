-- ============================================================================
-- 0069 — م192/ج: فحوص تغيير الخطة + المساحة الإضافية المنفصلة
-- ============================================================================
--
--  العلّتان (تدقيق 2026-08-24):
--   ١) activate_code كان يطبّق أي تخفيضٍ صامتاً: مستخدمٌ يستهلك 60GB ينزل
--      لخطة 50GB فيصير فوق حصته فوراً — بلا إنذارٍ ولا خيار. القرار: يُصدّ
--      التفعيل **قبل** تطبيقه بخطأٍ مهيكلٍ يحمل الأرقام (المستخدم/الحصة/
--      الزائد) فيعرض التطبيق نافذة الخيارين: تحرير مساحة أو مساحة إضافية
--      من مزوّد الخدمة. **لا حذف تلقائي أبداً.**
--   ٢) لا مفهوم لمساحةٍ إضافية فوق مساحة الخطة: quota_bytes الفردي يستبدل
--      الكل استبدالاً. القرار: extra_storage_mb تعيش في limits_override
--      (لا يمسّها activate_code بالتصميم ⇒ تنجو من كل تغيير خطة) وتُجمَع
--      فوق مساحة الخطة الأساسية.
--
--  ملاحظة عيادات: تخفيضٌ يجعل العيادات فوق الحد **لا يصدّ التفعيل** —
--  نافذة اختيار العيادات النشطة الإلزامية في التطبيق (م192/ب) تُحلّ الحالة
--  بعد التفعيل مباشرةً، والبيانات كلها محفوظة. أما التخزين فيُصدّ لأن لا
--  مسار حلٍّ آمنٍ بعده (الحصة الجديدة أصغر من المستهلك فعلاً).

-- ── ١) الحصة = تجاوز فردي ← وإلا (أساس الخطة + الإضافية) ← أرضية 200 م.ب ──
create or replace function public.storage_quota_bytes(p_user uuid)
returns bigint
language sql
stable
security definer
set search_path to ''
as $$
  select coalesce(
    -- التجاوز الفردي (يضبطه admin_set_storage_quota) يستبدل كل شيء.
    (select su.quota_bytes from public.storage_usage su
       where su.user_id = p_user and su.quota_bytes is not null),
    -- م192/ج: أساس الخطة (أو أرضية 200 م.ب) + المساحة الإضافية جمعاً.
    (coalesce(
       nullif(public.effective_features(p_user)->>'storage_mb', '')::bigint,
       200
     )
     + coalesce(
       nullif(public.effective_features(p_user)->>'extra_storage_mb', '')::bigint,
       0
     )) * 1048576
  );
$$;
revoke all on function public.storage_quota_bytes(uuid) from public, anon;
grant execute on function public.storage_quota_bytes(uuid) to authenticated;

-- ── ٢) get_my_storage v2 — تفصيل الحصة للواجهة (أساسية/إضافية/تجاوز) ────────
create or replace function public.get_my_storage()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_used  bigint;
  v_files int;
  v_eff   jsonb;
  v_over  bigint;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  select coalesce(used_bytes, 0), coalesce(file_count, 0)
    into v_used, v_files
    from public.storage_usage where user_id = v_uid;
  select quota_bytes into v_over
    from public.storage_usage where user_id = v_uid;
  v_eff := coalesce(public.effective_features(v_uid), '{}'::jsonb);
  return jsonb_build_object(
    'used_bytes',  coalesce(v_used, 0),
    'file_count',  coalesce(v_files, 0),
    'quota_bytes', public.storage_quota_bytes(v_uid),
    -- م192/ج — التفصيل: «الأساسية + الإضافية = الإجمالي» في الواجهة.
    'base_mb',     coalesce(nullif(v_eff->>'storage_mb', '')::bigint, 200),
    'extra_mb',    coalesce(nullif(v_eff->>'extra_storage_mb', '')::bigint, 0),
    'override_bytes', v_over
  );
end;
$$;
revoke all on function public.get_my_storage() from public, anon;
grant execute on function public.get_my_storage() to authenticated;

-- ── ٣) اللوحة: ضبط المساحة الإضافية (تنجو من تغيير الخطة) ──────────────────
create or replace function public.admin_set_extra_storage(p_user uuid, p_extra_mb bigint)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_actor  uuid := (select auth.uid());
  v_email  text := public._admin_guard();
  v_target text;
  v_mb     bigint := coalesce(p_extra_mb, 0);
begin
  if v_mb < 0 then
    raise exception 'extra_storage_negative' using errcode = 'P0001';
  end if;

  update public.subscriptions
     set limits_override = case
           when v_mb = 0
             then coalesce(limits_override, '{}'::jsonb) - 'extra_storage_mb'
           else coalesce(limits_override, '{}'::jsonb)
                  || jsonb_build_object('extra_storage_mb', v_mb)
         end,
         updated_at = now()
   where user_id = p_user;
  if not found then
    raise exception 'no subscription for user' using errcode = 'P0001';
  end if;

  select email into v_target from auth.users where id = p_user;
  insert into public.admin_audit
    (actor, actor_email, action, target_user, target_email, detail)
  values (v_actor, v_email, 'extra_storage_set', p_user, v_target,
          jsonb_build_object('extra_mb', v_mb));
  return jsonb_build_object('extra_storage_mb', v_mb,
                            'quota_bytes', public.storage_quota_bytes(p_user));
end;
$$;
revoke all on function public.admin_set_extra_storage(uuid, bigint) from public, anon;
grant execute on function public.admin_set_extra_storage(uuid, bigint) to authenticated;

-- ── ٤) تقوية clinic_readonly_set: قائمةٌ أطول من الحد ليست صالحة ────────────
-- (تخفيضٌ ثانٍ يجعل قائمة أمسِ النشطة أكبر من حدّ اليوم ⇒ يجب أن تسقط
-- فيُعاد الاختيار — لا أن تمنح كتابةً فوق الحد.)
create or replace function public.clinic_readonly_set(p_uid uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_enf     boolean := coalesce(
              (select (value->>'enforce_clinics')::boolean
                 from app_private.config where key = 'gate'), false);
  v_max     int := nullif(public.effective_features(p_uid)->>'max_clinics', '')::int;
  v_active  jsonb := public.effective_features(p_uid)->'active_clinics';
  v_all     jsonb;
  v_ro      jsonb;
begin
  if not v_enf or v_max is null or v_max <= 0
     or v_active is null or jsonb_typeof(v_active) <> 'array'
     or jsonb_array_length(v_active) = 0
     or jsonb_array_length(v_active) > v_max then  -- م192/ج
    return null;
  end if;

  select payload->'value'->'clinics' into v_all
    from public.sync_rows
   where user_id = p_uid and entity = 'settings' and id = 'app.config'
     and coalesce(_deleted, false) = false;

  if v_all is null or jsonb_typeof(v_all) <> 'array'
     or jsonb_array_length(v_all) <= v_max then
    return null;
  end if;

  select jsonb_agg(t.v) into v_ro
    from (
      select e.value #>> '{}' as v
        from jsonb_array_elements(v_all) e
       where not exists (
         select 1 from jsonb_array_elements(v_active) a
          where trim(both from a.value #>> '{}') = trim(both from e.value #>> '{}')
       )
    ) t;
  return v_ro;
end;
$$;
revoke all on function public.clinic_readonly_set(uuid) from public, anon;
grant execute on function public.clinic_readonly_set(uuid) to authenticated;

-- ── ٥) activate_code v2 — فحص التخزين قبل التطبيق ───────────────────────────
-- منسوخة حرفياً من نسخة الإنتاج مع كتلة «م192/ج» المعلَّمة وحدها جديدة.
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
  -- م192/ج — فحص التخزين قبل تطبيق الخطة الجديدة
  v_plan    public.plans%rowtype;
  v_newf    jsonb;
  v_extra   bigint;
  v_overq   bigint;
  v_newq    bigint;
  v_used    bigint;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  -- Rate limit: max 8 activation attempts per user per hour.
  insert into app_private.rate_limit (key, window_start, count)
  values ('activate:' || v_uid::text, v_window, 1)
  on conflict (key, window_start) do update set
    count = app_private.rate_limit.count + 1
  returning count into v_attempts;

  if v_attempts > 8 then
    raise exception 'rate limited: too many activation attempts, try later'
      using errcode = 'P0001';
  end if;

  -- Hash the plaintext and look up an UNUSED code.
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

  -- caller email (for binding + audit)
  select email into v_email from auth.users where id = v_uid;

  -- ── م192/ج — حارس التخزين قبل تطبيق الخطة الجديدة ──
  -- الحصة الجديدة = التجاوز الفردي إن وُجد (يستبدل الكل) ← وإلا
  -- (أساس الخطة الجديدة أو أرضية 200) + الإضافية الناجية في limits_override.
  -- إن كان المستهلَك أكبر منها يُرفض التفعيل بخطأٍ مهيكلٍ يحمل الأرقام —
  -- فيعرض التطبيق نافذة الخيارين. الكود يبقى unused فيُعاد استعماله بعد
  -- الحل. لا يُحذف ولا يُفقد أي شيء.
  select * into v_plan from public.plans where id = c.plan_id;
  v_newf := coalesce(v_plan.features, '{}'::jsonb) || coalesce(c.features, '{}'::jsonb);
  select limits_override->>'extra_storage_mb' into v_extra
    from public.subscriptions where user_id = v_uid;
  select quota_bytes, coalesce(used_bytes, 0) into v_overq, v_used
    from public.storage_usage where user_id = v_uid;
  v_used := coalesce(v_used, 0);
  v_newq := coalesce(
    v_overq,
    (coalesce(nullif(v_newf->>'storage_mb', '')::bigint, 200)
     + coalesce(v_extra, 0)) * 1048576
  );
  if v_used > v_newq then
    insert into public.admin_audit
      (actor, actor_email, action, target_user, target_email, detail)
    values (v_uid, v_email, 'plan_change_storage_blocked', v_uid, v_email,
            jsonb_build_object('used', v_used, 'quota', v_newq,
                               'plan_id', c.plan_id, 'code_id', c.id));
    raise exception 'storage_over_limit:{"used":%,"quota":%,"over":%}',
      v_used, v_newq, (v_used - v_newq)
      using errcode = 'P0001';
  end if;

  -- Compute dates: explicit code dates win; else derive from duration_days.
  v_starts  := coalesce(c.starts_at, now());
  if c.expires_at is not null then
    v_expires := c.expires_at;
  elsif c.duration_days is not null then
    v_expires := v_starts + make_interval(days => c.duration_days);
  else
    v_expires := null;  -- perpetual
  end if;

  -- Mark code used + bind to this user.
  update public.activation_codes
     set status        = 'used',
         bound_user_id  = v_uid,
         bound_email    = v_email,
         used_at        = now(),
         updated_at     = now()
   where id = c.id;

  -- Upsert subscription: active, plan/features/dates from the code.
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

  -- Register device (best-effort).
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

  -- Audit (append-only).
  insert into public.admin_audit (actor, actor_email, action, target_user, target_email, detail)
  values (v_uid, v_email, 'code_activated', v_uid, v_email,
          jsonb_build_object('code_prefix', c.code_prefix, 'plan_id', c.plan_id, 'code_id', c.id));

  -- Return the standard verify_license payload.
  return public.verify_license(p_device);
end;
$function$;
