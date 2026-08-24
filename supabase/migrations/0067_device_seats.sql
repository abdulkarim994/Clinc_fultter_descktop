-- ============================================================================
-- 0067 — م192/أ: عدّ الأجهزة بنموذج المقاعد — إصلاحٌ من الجذر
-- ============================================================================
--
--  العلّة المقيسة (تدقيق 2026-08-24 على الإنتاج):
--    • جهاز فيزيائي واحد ظهر 6 صفوف فعّالة على حدّ 1 (المستخدم mam…):
--      device_id معرّفُ تنصيبٍ يتجدّد مع كل خروج/إعادة تنصيب، والعميل لا
--      يحرّر جهازه عند الخروج قط — فالصفوف تتراكم revoked=false للأبد.
--    • verify_license كان يعدّ كل الصفوف ويحجب الحساب كله (device_block
--      واحداً للجميع) — فجهازٌ شبح يقفل الباب على الجهاز الحقيقي.
--    • التسجيل كان يسبق العدّ — فالجهاز الزائد يسجَّل ويضخّم العدّ دائماً.
--
--  التصميم الجديد (مقاعد):
--    ١) المقعد = صف غير مبطل في devices. الحد = max_devices الفعّال.
--    ٢) جهاز له صفٌّ فعّال ⇒ مسموح دائماً (لا يُحجب قائمٌ بسبب شبح).
--    ٣) جهاز جديد والمقاعد ممتلئة ⇒ استصلاح: يُبطَل آلياً أقدمُ مقعدٍ
--       **خامل** (آخر ظهوره أقدم من license.device_idle_days، افتراضياً 30
--       يوماً) — جلسة قديمة لا جهازاً حيّاً، مع تدقيق device_seat_reclaimed.
--    ٤) لا مقعد بعد الاستصلاح ⇒ يُسجَّل الجديد revoked=true (لا يضخّم
--       العدّ) وdevice_block=true **له وحده**.
--    ٥) تحرير المقعد عند الخروج: release_my_device (self) يُبطل صفّ
--       الجهاز المنادي — يناديه العميل قبل تسجيل الخروج.
--
--  تنظيفٌ لمرة واحدة (لا حذف — إبطالٌ مع تدقيق device_dedup_m192):
--    لكل مستخدمٍ متجاوزٍ حدَّه تُبطل الصفوف الأقدم ويبقى أحدثُ الصفوف ضمن
--    الحد — فينفكّ فوراً حجبُ من قفلتهم أشباحُ جلساتهم القديمة.
--
--  بلا تغيير مخطط: أعمدة devices كما هي. القرار كله في الدوال.

-- ── ١) عتبة الخمول قابلة للضبط (license.device_idle_days) ──────────────────
insert into app_private.config (key, value)
values ('license', jsonb_build_object('device_idle_days', 30))
on conflict (key) do update
  set value = app_private.config.value
    || jsonb_build_object(
         'device_idle_days',
         coalesce(app_private.config.value->'device_idle_days', '30'::jsonb));

-- ── ٢) تحرير مقعد الجهاز عند تسجيل الخروج (self) ───────────────────────────
create or replace function public.release_my_device(p_device_id text)
returns boolean
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_n   int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  update public.devices
     set revoked = true
   where user_id = v_uid
     and device_id = nullif(p_device_id, '')
     and revoked = false;
  get diagnostics v_n = row_count;
  if v_n > 0 then
    insert into public.admin_audit
      (actor, actor_email, action, target_user, target_email, detail)
    values (v_uid, (select email from auth.users where id = v_uid),
            'device_released', v_uid,
            (select email from auth.users where id = v_uid),
            jsonb_build_object('device_id', p_device_id));
  end if;
  return v_n > 0;
end;
$$;
revoke all on function public.release_my_device(text) from public, anon;
grant execute on function public.release_my_device(text) to authenticated;

-- ── ٣) verify_license v2 — نموذج المقاعد ────────────────────────────────────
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

  s            public.subscriptions%rowtype;
  v_had_paid   boolean;
  v_trial_plan public.plans%rowtype;
  v_plan_code  text;
  v_eff        jsonb;
  v_max_dev    int;
  v_dev_count  int;
  v_dev_enf    boolean;
  v_dev_block  boolean := false;   -- م192/أ: قرارٌ لهذا الجهاز وحده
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

  -- الحضور يُختم دائماً (لا علاقة له بالمقاعد).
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

  -- ── منطق المقاعد (م192/أ) ──
  if v_device_id is not null then
    select * into v_mine
      from public.devices
     where user_id = v_uid and device_id = v_device_id;

    if v_mine.id is not null and v_mine.revoked = false then
      -- جهازٌ له مقعد ⇒ تحديث بياناته فقط. مسموحٌ مهما كان عدّ الآخرين.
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
      -- جهاز بلا مقعد (جديد، أو أُبطل سابقاً): هل من مقعدٍ حرّ؟
      select count(*) into v_dev_count
        from public.devices
       where user_id = v_uid and revoked = false;

      if v_max_dev is null or v_max_dev <= 0 or v_dev_count < v_max_dev then
        null; -- مقعدٌ حرّ — سيُسجَّل أدناه فعّالاً
      else
        -- ممتلئ: استصلح أقدمَ مقعدٍ خامل (جلسة قديمة لا جهازاً حيّاً).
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

      -- أعد العدّ بعد الاستصلاح المحتمل وقرّر مقعد هذا الجهاز.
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
        revoked     = v_dev_block; -- إن حُجز مقعدٌ الآن فالصف يعود فعّالاً

      -- قياسٌ حين الإجبار مطفأ وكان سيُحجب — كما كان (مرة/ساعة/مستخدم).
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

-- ── ٤) تنظيفٌ لمرة واحدة: إبطال أشباح الجلسات المتراكمة (لا حذف) ────────────
-- لكل مستخدمٍ عددُ صفوفه الفعّالة فوق حدّه: تبقى أحدثُ الصفوف ضمن الحد
-- ويُبطل الأقدم — مع سجلّ تدقيقٍ يذكر كم أُبطل.
do $$
declare
  r record;
  v_n int;
begin
  for r in
    select d.user_id,
           nullif(public.effective_features(d.user_id)->>'max_devices','')::int as max_dev,
           count(*) filter (where not d.revoked) as active
      from public.devices d
     group by d.user_id
  loop
    if r.max_dev is not null and r.max_dev > 0 and r.active > r.max_dev then
      update public.devices set revoked = true
       where id in (
         select id from public.devices
          where user_id = r.user_id and revoked = false
          order by coalesce(last_seen, first_seen) desc
         offset r.max_dev
       );
      get diagnostics v_n = row_count;
      insert into public.admin_audit
        (actor, actor_email, action, target_user, target_email, detail)
      values (r.user_id,
              (select email from auth.users where id = r.user_id),
              'device_dedup_m192', r.user_id,
              (select email from auth.users where id = r.user_id),
              jsonb_build_object('revoked_stale', v_n, 'kept', r.max_dev));
    end if;
  end loop;
end;
$$;
