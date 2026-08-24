-- ============================================================================
-- 0072 — م194: عقد فترة السماح + إبطال الجلسات بالحقبة (session_epoch)
-- ============================================================================
--
--  العطلان (مقيسان لا مفترضان):
--
--   ١) **فجوة عقد فترة السماح.** العميل يقرأ `grace_days` من حمولة
--      verify_license (license_service.dart:118)، و**verify_license لم تُرجعه
--      قط** — `grep -c grace_days` على 0060 و0067 = صفر. فالقيمة null دائماً
--      ويسقط العميل لافتراضٍ صلب (7 أيام) مهما ضُبط في اللوحة. الإعداد الحيّ
--      الآن `license.grace_days = 1` ولم يكن يُطبَّق: جهازٌ أوفلاين 5 أيام
--      على إعداد 3 استمر يعمل (بلاغ المالك) لأن 5 < 7.
--      ⇒ الآن تُرجعها verify_license من app_private.config.license.
--
--   ٢) **إبطال الجلسات بلا أثر.** «خروج من كل الأجهزة» في اللوحة ينادي دالة
--      الحافة admin-user-op التي تُبطل رموز التحديث عبر Auth admin — لكن رمز
--      الوصول يبقى صالحاً حتى انتهائه، **والجهاز الأوفلاين لا يكتشف شيئاً
--      أصلاً** (يعمل من التخبئة). العمود `subscriptions.session_epoch`
--      موجودٌ وverify_license تُصدّره… **والعميل لا يقرأه** (اسمُه يظهر في
--      تعليقٍ واحد بكل lib/). فالإبطال بلا كاشف.
--      ⇒ `admin_bump_session_epoch` ترفع الحقبة (مع تدقيق)، والعميل يخزّنها
--        ويخرج فور رؤية ارتفاعها — حتى لو بعد أيام أوفلاين، أول اتصالٍ يكشف.
--
--  لا مساس بأي منطقٍ آخر: verify_license منسوخة من 0067 حرفياً + مفتاحان.

-- ── ١) رفع حقبة الجلسة (اللوحة) — إبطالٌ يكتشفه كل جهاز عند أول اتصال ─────
create or replace function public.admin_bump_session_epoch(p_user uuid)
returns bigint
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_actor uuid := (select auth.uid());
  v_email text := public._admin_guard();
  v_target text;
  v_new   bigint;
begin
  update public.subscriptions
     set session_epoch = coalesce(session_epoch, 0) + 1,
         updated_at = now()
   where user_id = p_user
  returning session_epoch into v_new;

  if v_new is null then
    -- لا صفَّ اشتراك بعد: أنشئ واحداً بحقبةٍ 1 كي لا يضيع الإبطال.
    insert into public.subscriptions (user_id, status, session_epoch, updated_at)
    values (p_user, 'none', 1, now())
    on conflict (user_id) do update
      set session_epoch = coalesce(public.subscriptions.session_epoch, 0) + 1,
          updated_at = now()
    returning session_epoch into v_new;
  end if;

  select email into v_target from auth.users where id = p_user;
  insert into public.admin_audit
    (actor, actor_email, action, target_user, target_email, detail)
  values (v_actor, v_email, 'session_epoch_bumped', p_user, v_target,
          jsonb_build_object('new_epoch', v_new));
  return v_new;
end;
$$;
revoke all on function public.admin_bump_session_epoch(uuid) from public, anon;
grant execute on function public.admin_bump_session_epoch(uuid) to authenticated;

-- ── ٢) قراءة حالة الجلسة لكل جهاز (شارة اللوحة — تحسين المالك «أ») ─────────
-- تعيد الحقبة الحالية وقائمة الأجهزة بآخر ظهورٍ لها، فيرى المالك مَن التقط
-- الإبطال (last_seen بعد الرفع) ومَن لم يتصل بعد.
create or replace function public.admin_session_state(p_user uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_email text := public._admin_guard();
  v_epoch bigint;
  v_at    timestamptz;
begin
  select coalesce(session_epoch, 0) into v_epoch
    from public.subscriptions where user_id = p_user;

  -- وقت آخر رفعٍ للحقبة من سجل التدقيق (أدقّ من updated_at الذي تمسّه
  -- عملياتٌ أخرى).
  select max(created_at) into v_at
    from public.admin_audit
   where target_user = p_user and action = 'session_epoch_bumped';

  return jsonb_build_object(
    'epoch', coalesce(v_epoch, 0),
    'bumped_at', v_at,
    'devices', coalesce((
      select jsonb_agg(jsonb_build_object(
          'device_id', d.device_id,
          'platform',  d.platform,
          'last_seen', d.last_seen,
          'revoked',   d.revoked,
          -- التقط الإبطال؟ ظهر بعد آخر رفعٍ للحقبة.
          'caught_up', (v_at is null or d.last_seen >= v_at)
        ) order by d.last_seen desc nulls last)
        from public.devices d
       where d.user_id = p_user and d.revoked = false
    ), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.admin_session_state(uuid) from public, anon;
grant execute on function public.admin_session_state(uuid) to authenticated;

-- ── ٣) verify_license v3 — منسوخة من 0067 + grace_days (وsession_epoch) ────
create or replace function public.verify_license(p_device jsonb)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid        uuid := (select auth.uid());
  v_device_id  text := nullif(p_device->>'device_id', '');
  v_platform   text := nullif(p_device->>'platform', '');
  v_model      text := nullif(p_device->>'model', '');
  v_app_ver    text := nullif(p_device->>'app_version', '');
  v_brand      text := nullif(p_device->>'brand', '');
  v_os_ver     text := nullif(p_device->>'os_version', '');

  v_gate       jsonb;
  v_trial_cfg  jsonb;
  v_lic_cfg    jsonb;
  v_enforce    boolean;
  v_trial_en   boolean;
  v_trial_days int;
  v_idle_days  int;
  v_grace      int;      -- م194: عقد فترة السماح

  s            public.subscriptions%rowtype;
  v_had_paid   boolean;
  v_trial_plan public.plans%rowtype;
  v_plan_code  text;
  v_eff        jsonb;
  v_max_dev    int;
  v_dev_count  int;
  v_dev_enf    boolean;
  v_dev_block  boolean := false;
  v_dev_allow  boolean := true;
  v_mine       public.devices%rowtype;
  v_reclaimed  uuid;
  v_recent     boolean;

  v_used       bigint := 0;
  v_quota      bigint;
  v_files      int := 0;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select value into v_gate      from app_private.config where key = 'gate';
  select value into v_trial_cfg from app_private.config where key = 'trial';
  select value into v_lic_cfg   from app_private.config where key = 'license';
  v_enforce    := coalesce((v_gate->>'enforce')::boolean, false);
  v_trial_en   := coalesce((v_trial_cfg->>'enabled')::boolean, false);
  v_trial_days := coalesce((v_trial_cfg->>'days')::int, 14);
  v_dev_enf    := coalesce((v_gate->>'enforce_devices')::boolean, false);
  v_idle_days  := coalesce((v_lic_cfg->>'device_idle_days')::int, 30);
  -- م194 — فترة السماح دون اتصال: **تُصدَّر للعميل** (كانت الفجوة). صفر
  -- يعني «لا سماح» ويحترمه العميل حرفياً؛ الغياب يعني الافتراضي المحافظ 1.
  v_grace      := coalesce((v_lic_cfg->>'grace_days')::int, 1);

  insert into public.user_presence (user_id, last_seen, app_version, platform, updated_at)
  values (v_uid, now(), v_app_ver, v_platform, now())
  on conflict (user_id) do update set
    last_seen   = now(),
    app_version = coalesce(excluded.app_version, public.user_presence.app_version),
    platform    = coalesce(excluded.platform,    public.user_presence.platform),
    updated_at  = now();

  select * into s from public.subscriptions where user_id = v_uid;

  if (s.user_id is null or s.status = 'none') and v_trial_en then
    select not exists (
      select 1 from public.activation_codes c where c.bound_user_id = v_uid
    ) into v_had_paid;
    if v_had_paid then
      select * into v_trial_plan from public.plans where code = 'trial';
      insert into public.subscriptions
        (user_id, plan_id, status, starts_at, expires_at, trial, features, limits_override)
      values
        (v_uid, v_trial_plan.id, 'trial', now(),
         now() + make_interval(days => v_trial_days), true, '{}'::jsonb, '{}'::jsonb)
      on conflict (user_id) do update set
        plan_id    = excluded.plan_id,
        status     = 'trial',
        starts_at  = coalesce(public.subscriptions.starts_at, excluded.starts_at),
        expires_at = excluded.expires_at,
        trial      = true,
        updated_at = now();
      select * into s from public.subscriptions where user_id = v_uid;
    end if;
  end if;

  if s.user_id is not null
     and s.status in ('active','trial')
     and s.expires_at is not null
     and s.expires_at < now() then
    update public.subscriptions
       set status = 'expired', updated_at = now()
     where user_id = v_uid;
    select * into s from public.subscriptions where user_id = v_uid;
  end if;

  select code into v_plan_code from public.plans where id = s.plan_id;
  v_eff := coalesce(public.effective_features(v_uid), '{}'::jsonb);
  v_max_dev := nullif(v_eff->>'max_devices', '')::int;

  -- منطق المقاعد (م192/أ) — بلا تغيير.
  if v_device_id is not null then
    select * into v_mine
      from public.devices
     where user_id = v_uid and device_id = v_device_id;

    if v_mine.id is not null and v_mine.revoked = false then
      update public.devices set
        platform    = coalesce(v_platform,  platform),
        model       = coalesce(v_model,     model),
        brand       = coalesce(v_brand,     brand),
        os_version  = coalesce(v_os_ver,    os_version),
        app_version = coalesce(v_app_ver,   app_version),
        last_seen   = now(),
        last_sync   = now()
      where id = v_mine.id;
    else
      select count(*) into v_dev_count
        from public.devices
       where user_id = v_uid and revoked = false;

      if v_max_dev is null or v_max_dev <= 0 or v_dev_count < v_max_dev then
        null;
      else
        select id into v_reclaimed
          from public.devices
         where user_id = v_uid and revoked = false
           and coalesce(last_seen, first_seen) < now() - make_interval(days => v_idle_days)
         order by coalesce(last_seen, first_seen) asc
         limit 1;
        if v_reclaimed is not null then
          update public.devices set revoked = true where id = v_reclaimed;
          insert into public.admin_audit
            (actor, actor_email, action, target_user, target_email, detail)
          values (v_uid, (select email from auth.users where id = v_uid),
                  'device_seat_reclaimed', v_uid,
                  (select email from auth.users where id = v_uid),
                  jsonb_build_object('reclaimed_row', v_reclaimed,
                                     'for_device', v_device_id,
                                     'idle_days', v_idle_days));
        end if;
      end if;

      select count(*) into v_dev_count
        from public.devices
       where user_id = v_uid and revoked = false;
      v_dev_block := v_dev_enf
                     and v_max_dev is not null and v_max_dev > 0
                     and v_dev_count >= v_max_dev;

      insert into public.devices (user_id, device_id, platform, model, brand,
                                  os_version, app_version, first_seen, last_seen,
                                  last_sync, revoked)
      values (v_uid, v_device_id, v_platform, v_model, v_brand, v_os_ver,
              v_app_ver, now(), now(), now(), v_dev_block)
      on conflict (user_id, device_id) do update set
        platform    = coalesce(excluded.platform,    public.devices.platform),
        model       = coalesce(excluded.model,       public.devices.model),
        brand       = coalesce(excluded.brand,       public.devices.brand),
        os_version  = coalesce(excluded.os_version,  public.devices.os_version),
        app_version = coalesce(excluded.app_version, public.devices.app_version),
        last_seen   = now(),
        last_sync   = now(),
        revoked     = v_dev_block;

      if (not v_dev_enf) and v_max_dev is not null and v_max_dev > 0
         and v_dev_count >= v_max_dev then
        select exists(
          select 1 from public.admin_audit
           where action = 'device_over_probe' and target_user = v_uid
             and created_at > now() - interval '1 hour'
        ) into v_recent;
        if not v_recent then
          insert into public.admin_audit
            (actor, actor_email, action, target_user, target_email, detail)
          values (v_uid, (select email from auth.users where id = v_uid),
                  'device_over_probe', v_uid,
                  (select email from auth.users where id = v_uid),
                  jsonb_build_object('devices', v_dev_count, 'max', v_max_dev));
        end if;
      end if;
    end if;
  end if;

  v_dev_allow := not v_dev_block;
  select count(*) into v_dev_count
    from public.devices
   where user_id = v_uid and revoked = false;

  select used_bytes, quota_bytes, file_count
    into v_used, v_quota, v_files
    from public.storage_usage where user_id = v_uid;
  v_used  := coalesce(v_used, 0);
  v_files := coalesce(v_files, 0);
  if v_quota is null then
    v_quota := public.storage_quota_bytes(v_uid);
  end if;

  return jsonb_build_object(
    'enforce',        v_enforce,
    'status',         coalesce(s.status, 'none'),
    'plan_code',      v_plan_code,
    'features',       v_eff,
    'expires_at',     s.expires_at,
    'server_time',    now(),
    'session_epoch',  coalesce(s.session_epoch, 0),
    'grace_days',     v_grace,                      -- م194: سدّ فجوة العقد
    'trial',          jsonb_build_object('enabled', v_trial_en, 'days', v_trial_days),
    'device_allowed', v_dev_allow,
    'device_block',   v_dev_block,
    'device_enforced', v_dev_enf,
    'device_count',   v_dev_count,
    'max_devices',    v_max_dev,
    'storage',        jsonb_build_object(
                        'used_bytes',  v_used,
                        'quota_bytes', v_quota,
                        'file_count',  v_files
                     )
  );
end;
$function$;
revoke all on function public.verify_license(jsonb) from public, anon;
grant execute on function public.verify_license(jsonb) to authenticated;
