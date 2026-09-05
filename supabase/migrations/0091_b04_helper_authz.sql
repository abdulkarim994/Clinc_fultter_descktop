-- ============================================================================
--  0091 — B-04: مساعداتُ الامتياز لا تقبل هدفاً يختاره العميل (+ B-10 نسبةُ الحدث)
-- ============================================================================
--
--  المصدر: ملفُّ تسليم المالك الأمنيّ (2026-09-05) — البند B-04 «كشفُ خصائص
--  حسابٍ آخر عبر مساعداتٍ ذات امتياز»، والبند B-10 «نسبةُ حدث التدقيق إلى
--  الهدف لا الفاعل».
--
--  ## الجذرُ المقيس حيّاً (لا من التقرير)
--  ثمانيةُ مساعداتٍ `SECURITY DEFINER` تقبل `uuid` **يختاره العميل** ومنحُها
--  لـ`authenticated`: effective_features · storage_quota_bytes ·
--  storage_device_sum · storage_recount · storage_truth_of ·
--  license_allows_sync · clinics_guard · clinic_readonly_set.
--  ومالكُها `postgres` يتجاوز RLS ⇒ حسابٌ يقرأ خصائصَ حسابٍ آخر وحدودَه.
--
--  ## قياسانِ حكما التصميم
--  ① **صفرُ سياسات RLS** تعتمد على أيٍّ من الثمانية (استعلامُ pg_policies) ⇒
--     تحصينُها لا يُسقط تقييمَ سياسةٍ.
--  ② أنواعُ أمانِ المنادين: `apply_changes` و`_user_row_json` **INVOKER**،
--     وبقيةُ المنادين (admin_* · get_my_storage · storage_can_upload ·
--     verify_license · report_my_storage · reset_limits_to_plan) **DEFINER**.
--     ⇒ ما ينادَى من DEFINER وحدَه يُسحب من العميل بلا أثر (الامتيازُ داخلَه
--     امتيازُ `postgres`)، وما ينادَى من `apply_changes` يبقى منشوراً ويُحرَس
--     في جسمه. وثالثاً: التطبيقُ ولوحةُ التحكّم **لا ينادِيان** أيَّ مساعدٍ
--     من مجموعة السحب مباشرةً (فحصُ نداءات RPC في المصدر).
--
--  ## التراجع
--  إعادةُ التعريفات من `live_defs/` (نسخةُ ما قبل الهجرة) و:
--    grant execute on function public.storage_quota_bytes(uuid) to authenticated;
--    grant execute on function public.storage_device_sum(uuid)  to authenticated;
--    grant execute on function public.storage_recount(uuid)     to authenticated;
--    grant execute on function public.storage_truth_of(uuid,text) to authenticated;

begin;

-- ── الحارسُ المشترك ─────────────────────────────────────────────────────────
--  null-safe بقصد: `p_user = auth.uid()` تعطي NULL حين يكون أحدُهما NULL،
--  و`if NULL` **لا يرفع** — وهي الثغرةُ التي حذّر منها التقرير حرفياً.
--
--  ويسمح بثلاثٍ فقط: الهدفُ هو المستدعي · دورُ الخدمة · مسؤولٌ موثَّق.
--  واتصالُ القاعدة المباشر (هجرةٌ/صيانةٌ بلا مطالباتِ طلب) يمرّ — فهو مميَّزٌ
--  أصلاً ويستطيع تجاوزَ كلِّ شيءٍ بلا هذه الدالّة.
create or replace function app_private.assert_self_or_admin(p_user uuid)
returns void
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_claims text := current_setting('request.jwt.claims', true);
begin
  if v_claims is null or v_claims = '' then
    return;                                    -- اتصالٌ مباشرٌ بالقاعدة
  end if;
  if coalesce((v_claims::jsonb ->> 'role') = 'service_role', false) then
    return;                                    -- دورُ الخدمة
  end if;
  if p_user is not null
     and coalesce(p_user = (select auth.uid()), false) then
    return;                                    -- الهدفُ هو المستدعي
  end if;
  if public.is_admin() then
    return;                                    -- مسؤولٌ موثَّق (admins.user_id)
  end if;
  raise exception 'forbidden: helper target is not the caller'
    using errcode = '42501';
end;
$$;

revoke all on function app_private.assert_self_or_admin(uuid) from public;
grant execute on function app_private.assert_self_or_admin(uuid) to postgres, service_role;

-- ══ المجموعة (ب) — تبقى منشورةً للعميل (يناديها apply_changes وهو INVOKER)
--    وتُحرَس في جسمها **قبل أيِّ قراءة**، ومنه تهيئةُ متغيّرات DECLARE.

create or replace function public.effective_features(p_user uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v jsonb;
begin
  perform app_private.assert_self_or_admin(p_user);
  select coalesce(pl.features, '{}'::jsonb)
       || coalesce(s.features, '{}'::jsonb)
       || coalesce(s.limits_override, '{}'::jsonb)
    into v
    from public.subscriptions s
    left join public.plans pl on pl.id = s.plan_id
   where s.user_id = p_user;
  return v;                                    -- NULL بلا اشتراك — كما كان
end;
$$;

create or replace function public.license_allows_sync(p_uid uuid)
returns boolean
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_enf boolean;
begin
  perform app_private.assert_self_or_admin(p_uid);
  v_enf := coalesce(
    (select (value ->> 'enforce')::boolean
       from app_private.config where key = 'gate'), false);
  if not v_enf then
    return true;                               -- الإجبارُ مطفأ ⇒ اسمح دائماً
  end if;
  return exists (
    select 1 from public.subscriptions s
     where s.user_id = p_uid
       and s.status in ('active', 'trial')
       and (s.expires_at is null or s.expires_at > now())
  );
end;
$$;

create or replace function public.clinics_guard(p_uid uuid, p_count integer)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_actor        uuid;
  v_actor_email  text;
  v_target_email text;
  v_max          int;
  v_enf          boolean;
  v_over         boolean;
  v_recent       boolean;
begin
  perform app_private.assert_self_or_admin(p_uid);

  v_max := nullif(public.effective_features(p_uid) ->> 'max_clinics', '')::int;
  v_enf := coalesce(
    (select (value ->> 'enforce_clinics')::boolean
       from app_private.config where key = 'gate'), false);
  v_over := (v_max is not null and v_max > 0 and p_count > v_max);

  if v_over and not v_enf then
    select exists(
      select 1 from public.admin_audit
       where action = 'clinics_over_probe' and target_user = p_uid
         and created_at > now() - interval '1 hour'
    ) into v_recent;
    if not v_recent then
      -- B-10 — الفاعلُ من الهويةِ المتحقَّقة، والهدفُ حقلٌ منفصل. كان
      -- الاثنان `p_uid` فينسب المستدعي حدثاً تشخيصياً إلى غيره.
      v_actor := coalesce((select auth.uid()), p_uid);
      select email into v_actor_email from auth.users where id = v_actor;
      select email into v_target_email from auth.users where id = p_uid;
      insert into public.admin_audit
        (actor, actor_email, action, target_user, target_email, detail)
      values (v_actor, v_actor_email, 'clinics_over_probe', p_uid, v_target_email,
              jsonb_build_object('count', p_count, 'max', v_max));
    end if;
  end if;

  return jsonb_build_object(
    'block',    v_over and v_enf,
    'over',     v_over,
    'count',    p_count,
    'max',      v_max,
    'enforced', v_enf
  );
end;
$$;

create or replace function public.clinic_readonly_set(p_uid uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_enf    boolean;
  v_max    int;
  v_active jsonb;
  v_all    jsonb;
  v_ro     jsonb;
  v_feat   jsonb;
begin
  perform app_private.assert_self_or_admin(p_uid);

  v_enf := coalesce(
    (select (value ->> 'enforce_clinics')::boolean
       from app_private.config where key = 'gate'), false);
  v_feat := public.effective_features(p_uid);
  v_max := nullif(v_feat ->> 'max_clinics', '')::int;
  v_active := v_feat -> 'active_clinics';

  if not v_enf or v_max is null or v_max <= 0
     or v_active is null or jsonb_typeof(v_active) <> 'array'
     or jsonb_array_length(v_active) = 0
     or jsonb_array_length(v_active) > v_max then
    return null;
  end if;

  v_all := public.clinic_names(p_uid);          -- م193: التجميعُ الكامل

  if v_all is null or jsonb_array_length(v_all) <= v_max then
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

-- ══ المجموعة (أ) — تُسحب من العميل: كلُّ مناديها DEFINER، ولا التطبيقُ ولا
--    اللوحةُ ينادِيانها مباشرةً. (الجسمُ لم يُمسّ ⇒ صفرُ خطرٍ سلوكيّ.)
revoke execute on function public.storage_quota_bytes(uuid)     from anon, authenticated, public;
revoke execute on function public.storage_device_sum(uuid)      from anon, authenticated, public;
revoke execute on function public.storage_recount(uuid)         from anon, authenticated, public;
revoke execute on function public.storage_truth_of(uuid, text)  from anon, authenticated, public;

-- دفترُ الهجرات لا يُسجَّل آلياً عند التطبيق بواجهة الإدارة.
insert into supabase_migrations.schema_migrations (version, name)
values ('0091', 'b04_helper_authz')
on conflict (version) do nothing;

commit;
