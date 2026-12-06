-- Tenant subscriptions belong to the owner; device/session identity stays with the actor.
-- Existing bans/freezes on a member still apply. No subscription transfer or creation for members.
begin;
set local lock_timeout = '5s';
CREATE OR REPLACE FUNCTION public.verify_license(p_device jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor      uuid := (select auth.uid());
  v_uid        uuid := (select app_private.my_tenant());
  v_actor_status text;
  v_actor_epoch bigint;
  v_device_id  text := nullif(p_device->>'device_id', '');
  v_hw_id      text := left(nullif(p_device->>'hw_id', ''), 64);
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
  v_grace      int;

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
  v_seat       text := 'none';
  v_recent     boolean;

  v_used       bigint := 0;
  v_quota      bigint;
  v_files      int := 0;
begin
  if v_actor is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if v_uid is null then
    raise exception 'membership_revoked' using errcode = '42501';
  end if;
  select status, session_epoch into v_actor_status, v_actor_epoch
    from public.subscriptions where user_id = v_actor;

  select value into v_gate      from app_private.config where key = 'gate';
  select value into v_trial_cfg from app_private.config where key = 'trial';
  select value into v_lic_cfg   from app_private.config where key = 'license';
  v_enforce    := coalesce((v_gate->>'enforce')::boolean, false);
  v_trial_en   := coalesce((v_trial_cfg->>'enabled')::boolean, false);
  v_trial_days := coalesce((v_trial_cfg->>'days')::int, 14);
  v_dev_enf    := coalesce((v_gate->>'enforce_devices')::boolean, false);
  -- قرار المالك #4: قابلة للضبط من اللوحة، والافتراض 7 أيام عند الغياب.
  v_grace      := coalesce((v_lic_cfg->>'grace_days')::int, 7);

  insert into public.user_presence (user_id, last_seen, app_version, platform, updated_at)
  values (v_actor, now(), v_app_ver, v_platform, now())
  on conflict (user_id) do update set
    last_seen   = now(),
    app_version = coalesce(excluded.app_version, public.user_presence.app_version),
    platform    = coalesce(excluded.platform,    public.user_presence.platform),
    updated_at  = now();

  select * into s from public.subscriptions where user_id = v_uid;

  if v_uid = v_actor and (s.user_id is null or s.status = 'none') and v_trial_en then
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
  v_eff     := coalesce(public.effective_features(v_uid), '{}'::jsonb);
  v_max_dev := nullif(v_eff->>'max_devices', '')::int;

  if v_device_id is not null then
    select * into v_mine
      from public.devices
     where user_id = v_actor and device_id = v_device_id;

    if v_mine.id is null and v_hw_id is not null then
      select * into v_mine
        from public.devices
       where user_id = v_actor and hw_id = v_hw_id and revoked = false
       order by coalesce(last_seen, first_seen) desc
       limit 1;
      if v_mine.id is not null then
        update public.devices
           set device_id = v_device_id, last_seen = now(), last_sync = now()
         where id = v_mine.id;
        insert into public.admin_audit
          (actor, actor_email, action, target_user, target_email, detail)
        values (v_actor, (select email from auth.users where id = v_actor),
                'device_seat_reused', v_actor,
                (select email from auth.users where id = v_actor),
                jsonb_build_object('row', v_mine.id,
                                   'old_device', v_mine.device_id,
                                   'new_device', v_device_id));
        v_mine.device_id := v_device_id;
        v_seat := 'reused';
      end if;
    end if;

    if v_mine.id is not null and v_mine.revoked = false then
      update public.devices set
        platform    = coalesce(v_platform, platform),
        model       = coalesce(v_model, model),
        brand       = coalesce(v_brand, brand),
        os_version  = coalesce(v_os_ver, os_version),
        app_version = coalesce(v_app_ver, app_version),
        hw_id       = coalesce(v_hw_id, hw_id),
        last_seen   = now(),
        last_sync   = now()
      where id = v_mine.id;
      if v_seat = 'none' then v_seat := 'kept'; end if;
    else
      select count(*) into v_dev_count
        from public.devices
       where user_id = v_actor and revoked = false;
      v_dev_block := v_dev_enf
                     and v_max_dev is not null and v_max_dev > 0
                     and v_dev_count >= v_max_dev;

      insert into public.devices (user_id, device_id, hw_id, platform, model, brand,
                                  os_version, app_version, first_seen, last_seen,
                                  last_sync, revoked)
      values (v_actor, v_device_id, v_hw_id, v_platform, v_model, v_brand, v_os_ver,
              v_app_ver, now(), now(), now(), v_dev_block)
      on conflict (user_id, device_id) do update set
        platform    = coalesce(excluded.platform, public.devices.platform),
        model       = coalesce(excluded.model, public.devices.model),
        brand       = coalesce(excluded.brand, public.devices.brand),
        os_version  = coalesce(excluded.os_version, public.devices.os_version),
        app_version = coalesce(excluded.app_version, public.devices.app_version),
        hw_id       = coalesce(excluded.hw_id, public.devices.hw_id),
        last_seen   = now(),
        last_sync   = now(),
        revoked     = v_dev_block;
      v_seat := case when v_dev_block then 'blocked' else 'new' end;

      if (not v_dev_enf) and v_max_dev is not null and v_max_dev > 0
         and v_dev_count >= v_max_dev then
        select exists(
          select 1 from public.admin_audit
           where action = 'device_over_probe' and target_user = v_actor
             and created_at > now() - interval '1 hour'
        ) into v_recent;
        if not v_recent then
          insert into public.admin_audit
            (actor, actor_email, action, target_user, target_email, detail)
          values (v_actor, (select email from auth.users where id = v_actor),
                  'device_over_probe', v_actor,
                  (select email from auth.users where id = v_actor),
                  jsonb_build_object('devices', v_dev_count, 'max', v_max_dev));
        end if;
      end if;
    end if;
  end if;

  v_dev_allow := not v_dev_block;
  select count(*) into v_dev_count
    from public.devices
   where user_id = v_actor and revoked = false;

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
    'status',         case when v_actor <> v_uid and v_actor_status in ('banned','frozen')
                           then v_actor_status else coalesce(s.status, 'none') end,
    'plan_code',      v_plan_code,
    'features',       v_eff,
    'expires_at',     s.expires_at,
    'server_time',    now(),
    'session_epoch',  case when v_actor = v_uid then coalesce(s.session_epoch, 0)
                           else coalesce(v_actor_epoch, 0) end,
    'grace_days',     v_grace,
    'trial',          jsonb_build_object('enabled', v_trial_en, 'days', v_trial_days),
    'device_allowed', v_dev_allow,
    'device_block',   v_dev_block,
    'device_enforced', v_dev_enf,
    'device_count',   v_dev_count,
    'max_devices',    v_max_dev,
    'hw_seat',        v_seat,
    'storage', jsonb_build_object(
      'used_bytes',  v_used,
      'quota_bytes', v_quota,
      'file_count',  v_files
    )
  );
end;
$function$
;
CREATE OR REPLACE FUNCTION public.get_my_subscription()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := (select auth.uid());
  v_uid uuid := (select app_private.my_tenant());
  s     public.subscriptions%rowtype;
  v_plan_code text;
  v_plan_name text;
  v_code_prefix text;
  v_last_verified timestamptz;
  v_last_sync timestamptz;
  v_device_count int;
begin
  if v_actor is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if v_uid is null then
    raise exception 'membership_revoked' using errcode = '42501';
  end if;

  select * into s from public.subscriptions where user_id = v_uid;
  select code, name into v_plan_code, v_plan_name
    from public.plans where id = s.plan_id;

  -- بادئة آخر كودٍ فعّله هذا المستخدم (بلا كشف الكود كاملاً — البادئة فقط).
  select code_prefix into v_code_prefix
    from public.activation_codes
   where bound_user_id = v_uid and v_uid = v_actor
   order by used_at desc nulls last
   limit 1;

  select last_seen into v_last_verified
    from public.user_presence where user_id = v_actor;

  select max(last_sync), count(*) filter (where not revoked)
    into v_last_sync, v_device_count
    from public.devices where user_id = v_actor;

  return jsonb_build_object(
    'status',        coalesce(s.status, 'none'),
    'plan_code',     v_plan_code,
    'plan_name',     v_plan_name,
    'trial',         coalesce(s.trial, false),
    'starts_at',     s.starts_at,
    'expires_at',    s.expires_at,
    'code_prefix',   v_code_prefix,
    'last_verified', v_last_verified,
    'last_sync',     v_last_sync,
    'device_count',  coalesce(v_device_count, 0)
  );
end;
$function$
;
CREATE OR REPLACE FUNCTION public.storage_can_upload(p_add_bytes bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor      uuid := (select auth.uid());
  v_uid        uuid := (select app_private.my_tenant());
  v_add        bigint := greatest(coalesce(p_add_bytes, 0), 0);
  v_used       bigint;
  v_quota      bigint;
  v_enforced   boolean;
  v_would      boolean;
  v_email      text;
  v_recent     boolean;
  v_xray       boolean;
begin
  if v_actor is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if v_uid is null then
    raise exception 'membership_revoked' using errcode = '42501';
  end if;

  select coalesce(used_bytes, 0) into v_used
    from public.storage_usage where user_id = v_uid;
  v_used  := coalesce(v_used, 0);
  v_quota := public.storage_quota_bytes(v_uid);
  v_would := v_used::numeric + v_add::numeric > v_quota::numeric;

  v_enforced := coalesce(
    (select (value->>'enforce_storage')::boolean
       from app_private.config where key = 'gate'), false);

  -- م348 — رفعُ الأشعة موقوفٌ للحساب (من الخطة أو من اللوحة) ⇒ رفضٌ صريح،
  -- مستقلٌّ عن الحصة وعن `enforce_storage`. الغيابُ = مسموح (توافقٌ رجعي).
  v_xray := coalesce(
    (public.effective_features(v_uid)->>'allow_xray')::boolean, true);
  if not v_xray then
    return jsonb_build_object(
      'allowed',     false,
      'reason',      'xray_disabled',
      'used',        v_used,
      'quota',       v_quota,
      'add',         v_add,
      'would_block', v_would,
      'enforced',    v_enforced
    );
  end if;

  -- قياس فقط حين سيتجاوز ولمّا يُفعَّل الحجب — مرة/ساعة/مستخدم (بلا إغراق).
  if v_would and not v_enforced then
    select exists(
      select 1 from public.admin_audit
       where action = 'storage_block_probe'
         and target_user = v_uid
         and created_at > now() - interval '1 hour'
    ) into v_recent;
    if not v_recent then
      select email into v_email from auth.users where id = v_uid;
      insert into public.admin_audit
        (actor, actor_email, action, target_user, target_email, detail)
      values (v_actor, (select email from auth.users where id = v_actor),
              'storage_block_probe', v_uid, v_email,
              jsonb_build_object('used', v_used, 'add', v_add,
                                 'quota', v_quota));
    end if;
  end if;

  return jsonb_build_object(
    'allowed',     (not v_would) or (not v_enforced),
    'used',        v_used,
    'quota',       v_quota,
    'add',         v_add,
    'would_block', v_would,
    'enforced',    v_enforced
  );
end;
$function$
;
notify pgrst, 'reload schema';
commit;
