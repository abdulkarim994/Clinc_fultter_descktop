-- ============================================================================
--  0090 — م346/م347/م348/م350: مقاعدُ الأجهزة بهوية الجهاز الفيزيائي،
--  والتحريرُ من اللوحة فقط، وقناةٌ فورية، وحارسُ الأشعة على الخادم
-- ============================================================================
--
--  بلاغُ المالك (2026-09-04):
--  «لو ثبتت التطبيق على جهازين ورجعت حذفته وثبته أو سجلت خروج من واحد ورجعت
--   دخلت من جديد عم يحسب حساب جهاز تالت … تعتبر نفس الأجهزة ولا قبل غيرها
--   حتى يتم إعادة التعيين من لوحة التحكم».
--
--  الجذرُ المقيس (تعريفاتُ الخادم قبل هذه الهجرة):
--   • هويةُ المقعد كانت `device_id` لكلِّ **تنصيب** — يُولَّد عشوائياً ويُحفظ
--     في مجلد بيانات التطبيق، فيموت مع الحذف ⇒ إعادةُ التثبيت مقعدٌ جديد.
--   • `release_my_device` عند الخروج يُبطل المقعد ⇒ يأخذه غيرُه.
--   • `verify_license` يستصلح أيَّ مقعدٍ خاملٍ `device_idle_days` (30) يوماً.
--   ثلاثةُ أبوابٍ يدخل منها «جهازٌ ثالث» — وكلُّها تُغلَق هنا.
--
--  التغييرات:
--   ١) `devices.hw_id` — بصمةُ جهازٍ فيزيائيٍّ **مهشَّرةٌ بالحساب** يحسبها
--      العميل (أندرويد: ANDROID_ID · ويندوز: MachineGuid). لا بصمةَ خاماً هنا.
--   ٢) `verify_license`: لا صفَّ لهذا التنصيب لكنَّ للجهاز الفيزيائيِّ نفسِه
--      مقعدٌ فعّالٌ بنفس `hw_id` ⇒ **يُعاد استعمالُه** (يُنقل إليه معرّفُ
--      التنصيب الجديد) — فإعادةُ التثبيت لا تستهلك مقعداً. **ولا استصلاحَ
--      آلياً** لمقعدٍ خامل (سياسةُ المالك: التحريرُ من اللوحة فقط).
--   ٣) `release_my_device`: بلا أثرٍ (يعيد false) — فالنسخُ القديمة التي ما
--      زالت تناديه عند الخروج لا تحرّر مقعداً هي الأخرى.
--   ٤) `admin_user_row(p_user)`: صفُّ مستخدمٍ واحدٍ **بنفس شكل** صفوف
--      `admin_users_page` (عبر مساعدٍ مشتركٍ `_user_row_json` كي لا ينحرف
--      الشكلان) — تُحدِّث به اللوحةُ رأسَ الورقة من الخادم بعد كلِّ عملية.
--   ٥) نشرُ `subscriptions` و`storage_usage` في `supabase_realtime`: القناةُ
--      الفوريةُ التي يسمع بها التطبيقُ تغييرَ الخطة/الحدود/الحصة. سياساتُ
--      SELECT للمالك موجودةٌ على الجدولين، فلا يرى مستخدمٌ إلا صفَّه.
--   ٦) `storage_can_upload`: `allow_xray = false` ⇒ الرفعُ مرفوضٌ من الخادم
--      (دفاعٌ ثانٍ خلف إخفاء التبويب في العميل).
--
--  ما لا يتغيّر: عدُّ المقاعد الفعّالة (`revoked = false`)، الإبطالُ وإعادةُ
--  التعيين من اللوحة (`admin_revoke_device` / `admin_reset_devices`)، الحجبُ
--  خلف `gate.enforce_devices`، وشكلُ حمولة `verify_license` للعميل (تُضاف
--  إليها `hw_seat` فقط).
--
--  🔴 لا تحذف هذه الهجرةُ صفاً ولا تُغيّر قيمةً مخزَّنة: أعمدةٌ ودوالٌ ونشرٌ.
-- ============================================================================

-- ── ١) العمودُ والفهرس ───────────────────────────────────────────────────────
alter table public.devices add column if not exists hw_id text;

create index if not exists devices_user_hw_idx
  on public.devices (user_id, hw_id)
  where hw_id is not null;

comment on column public.devices.hw_id is
  'م346 — بصمةُ الجهاز الفيزيائي مهشَّرةً بالحساب (يحسبها العميل). هويةُ المقعد؛ device_id هويةُ التنصيب.';

-- ── ٢) verify_license — المقاعدُ بالبصمة، ولا استصلاحَ آلياً ────────────────
create or replace function public.verify_license(p_device jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_uid        uuid := (select auth.uid());
  v_device_id  text := nullif(p_device->>'device_id', '');
  -- م346 — بصمةُ الجهاز الفيزيائي (مهشَّرةٌ في العميل). تُقصّ احتياطاً.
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
  v_grace      int; -- م194: عقد فترة السماح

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
  v_seat       text := 'none'; -- م346: كيف حُسم مقعدُ هذا النداء (للتشخيص)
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
  -- م194 — فترة السماح دون اتصال تُصدَّر للعميل؛ صفرٌ يعني «لا سماح».
  v_grace      := coalesce((v_lic_cfg->>'grace_days')::int, 1);
  -- (م346: `license.device_idle_days` لم يعد يُقرأ — لا استصلاحَ آلياً.)

  insert into public.user_presence (user_id, last_seen, app_version, platform, updated_at)
  values (v_uid, now(), v_app_ver, v_platform, now())
  on conflict (user_id) do update set
    last_seen   = now(),
    app_version = coalesce(excluded.app_version, public.user_presence.app_version),
    platform    = coalesce(excluded.platform, public.user_presence.platform),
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
  v_eff     := coalesce(public.effective_features(v_uid), '{}'::jsonb);
  v_max_dev := nullif(v_eff->>'max_devices', '')::int;

  -- ── م346 — منطقُ المقاعد بهوية الجهاز الفيزيائي ──────────────────────────
  if v_device_id is not null then
    select * into v_mine
      from public.devices
     where user_id = v_uid and device_id = v_device_id;

    -- لا صفَّ لهذا التنصيب، لكنَّ الجهازَ الفيزيائيَّ نفسَه له مقعدٌ فعّال
    -- (حذفٌ وإعادةُ تثبيت) ⇒ أعِد استعمالَه بنقل معرّف التنصيب الجديد إليه.
    -- لا تصادمَ على (user_id, device_id): الفحصُ أعلاه أثبت غيابَ المعرّف.
    if v_mine.id is null and v_hw_id is not null then
      select * into v_mine
        from public.devices
       where user_id = v_uid and hw_id = v_hw_id and revoked = false
       order by coalesce(last_seen, first_seen) desc
       limit 1;
      if v_mine.id is not null then
        update public.devices
           set device_id = v_device_id, last_seen = now(), last_sync = now()
         where id = v_mine.id;
        insert into public.admin_audit
          (actor, actor_email, action, target_user, target_email, detail)
        values (v_uid, (select email from auth.users where id = v_uid),
                'device_seat_reused', v_uid,
                (select email from auth.users where id = v_uid),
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
      -- مقعدٌ جديد (أو صفٌّ مُبطَلٌ يعود بعد إعادة تعيينٍ من اللوحة).
      -- م346: **لا استصلاحَ آلياً** لمقعدٍ خامل — التحريرُ من اللوحة فقط.
      select count(*) into v_dev_count
        from public.devices
       where user_id = v_uid and revoked = false;
      v_dev_block := v_dev_enf
                     and v_max_dev is not null and v_max_dev > 0
                     and v_dev_count >= v_max_dev;

      insert into public.devices (user_id, device_id, hw_id, platform, model, brand,
                                  os_version, app_version, first_seen, last_seen,
                                  last_sync, revoked)
      values (v_uid, v_device_id, v_hw_id, v_platform, v_model, v_brand, v_os_ver,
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

      -- قياسٌ فقط حين يتجاوز الحدَّ والحجبُ مطفأ — مرة/ساعة/مستخدم.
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
$function$;

-- ── ٣) release_my_device — بلا أثر: التحريرُ من اللوحة فقط ─────────────────
create or replace function public.release_my_device(p_device_id text)
 returns boolean
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_uid uuid := (select auth.uid());
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  -- م346 — سياسةُ المالك: مقعدُ الجهاز لا يتحرّر إلا من اللوحة (إبطالُ جهازٍ
  -- أو إعادةُ تعيين الأجهزة). الخروجُ من التطبيق لا يحرّره. تبقى الدالةُ
  -- للتوافق مع النسخ القديمة (≤2292) التي تناديها عند الخروج — وتعيد false
  -- **بلا أيِّ كتابة**.
  return false;
end;
$function$;

-- ── ٤) صفُّ مستخدمٍ واحدٍ للوحة — بشكل صفوف admin_users_page نفسِه ──────────
-- مساعدٌ داخليٌّ بلا حارسٍ: لا يُنادى من PostgREST (تُسحب صلاحيةُ التنفيذ
-- أدناه)، بل من الدالتَين المحروستَين فقط.
create or replace function public._user_row_json(p_user uuid)
 returns jsonb
 language sql
 stable
 set search_path to ''
as $function$
  select row_to_json(t)::jsonb
  from (
    select
      pr.id                                   as user_id,
      pr.email,
      pr.full_name,
      pr.created_at,
      jsonb_build_object(
        'last_login',  up.last_login,
        'last_seen',   up.last_seen,
        'last_ip',     up.last_ip,
        'app_version', up.app_version,
        'platform',    up.platform
      )                                        as presence,
      jsonb_build_object(
        'status',        s.status,
        'plan_code',     pl.code,
        'expires_at',    s.expires_at,
        'trial',         s.trial,
        'features',      coalesce(public.effective_features(pr.id), '{}'::jsonb),
        'session_epoch', s.session_epoch
      )                                        as subscription,
      jsonb_build_object(
        'used_bytes',  coalesce(su.used_bytes, 0),
        'quota_bytes', su.quota_bytes,
        'file_count',  coalesce(su.file_count, 0)
      )                                        as storage,
      (select count(*) from public.devices d
         where d.user_id = pr.id and d.revoked = false)   as device_count,
      public.admin_user_entity_counts(pr.id)  as counts
    from public.profiles pr
    left join public.user_presence up on up.user_id = pr.id
    left join public.subscriptions s  on s.user_id  = pr.id
    left join public.plans pl         on pl.id      = s.plan_id
    left join public.storage_usage su on su.user_id = pr.id
    where pr.id = p_user
  ) t;
$function$;

revoke all on function public._user_row_json(uuid) from public, anon, authenticated;

create or replace function public.admin_user_row(p_user uuid)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
declare
  v_email text := public._admin_guard();  -- raises unless admin
  v_row   jsonb;
begin
  v_row := public._user_row_json(p_user);
  if v_row is null then
    raise exception 'user_not_found' using errcode = 'P0002';
  end if;
  return v_row;
end;
$function$;

create or replace function public.admin_users_page(p_limit integer, p_offset integer)
 returns jsonb
 language plpgsql
 stable
 security definer
 set search_path to ''
as $function$
declare
  v_email  text := public._admin_guard();  -- raises unless admin
  v_limit  int  := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_offset int  := greatest(coalesce(p_offset, 0), 0);
  v_total  int;
  v_rows   jsonb;
begin
  select count(*) into v_total from public.profiles;

  -- م346 — الصفُّ من المساعد المشترك نفسِه الذي تعتمده admin_user_row، فلا
  -- ينحرف شكلُ الصفحة عن شكل الصفِّ الواحد أبداً.
  select coalesce(jsonb_agg(r.j), '[]'::jsonb) into v_rows
  from (
    select public._user_row_json(pr.id) as j
    from public.profiles pr
    order by pr.created_at asc
    limit v_limit offset v_offset
  ) r;

  return jsonb_build_object(
    'total',  v_total,
    'limit',  v_limit,
    'offset', v_offset,
    'rows',   v_rows
  );
end;
$function$;

-- ── ٥) القناةُ الفورية: نشرُ الاشتراك والحصة ─────────────────────────────────
do $$
begin
  if not exists (select 1 from pg_publication_tables
                  where pubname = 'supabase_realtime'
                    and schemaname = 'public' and tablename = 'subscriptions') then
    alter publication supabase_realtime add table public.subscriptions;
  end if;
  if not exists (select 1 from pg_publication_tables
                  where pubname = 'supabase_realtime'
                    and schemaname = 'public' and tablename = 'storage_usage') then
    alter publication supabase_realtime add table public.storage_usage;
  end if;
end $$;

-- ── ٦) storage_can_upload — الأشعةُ الموقوفةُ تُرفَض من الخادم ─────────────
create or replace function public.storage_can_upload(p_add_bytes bigint)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_uid        uuid := (select auth.uid());
  v_add        bigint := greatest(coalesce(p_add_bytes, 0), 0);
  v_used       bigint;
  v_quota      bigint;
  v_enforced   boolean;
  v_would      boolean;
  v_email      text;
  v_recent     boolean;
  v_xray       boolean;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select coalesce(used_bytes, 0) into v_used
    from public.storage_usage where user_id = v_uid;
  v_used  := coalesce(v_used, 0);
  v_quota := public.storage_quota_bytes(v_uid);
  v_would := (v_used + v_add) > v_quota;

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
      values (v_uid, v_email, 'storage_block_probe', v_uid, v_email,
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
$function$;
