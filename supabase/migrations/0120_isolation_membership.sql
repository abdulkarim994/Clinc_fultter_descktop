-- ============================================================================
--  م-P10a / هجرة 0120 — عضويات العزل + دوال الرؤية (مسودة — غير مطبَّقة)
-- ============================================================================
--  ⚠ مسودة لم تُطبَّق على أي قاعدة. تُجرَّب على staging أولاً.
--
--  ما تفعله: جداول app_private.tenant_members / member_clinics / isolation_config
--  (RLS مفعّل وبلا أي سياسة عميل ⇒ لا يلمسها إلا دوال DEFINER أو service_role)،
--  ودوال my_tenant / my_clinics / can_see_row / can_write_row + RPC عامّتان
--  my_membership / renew_membership.
--
--  🔴 لا تغيير سلوك وحده: لا تُستدعى أيّ من الدوال من سياسة أو دالة قائمة قبل 0122.
--  وبغياب صفوف عضوية: my_tenant() = auth.uid() و my_clinics() = NULL.
--
--  مُتحقَّق من الكتالوج الحيّ (قراءة فقط):
--    • schema app_private موجود؛ ACL: postgres=UC, service_role=U (لا USAGE لـauthenticated).
--      ⇒ هذه الهجرة تمنح USAGE على app_private لـauthenticated (لازم لاستدعاء الدوال
--        من السياسات). آمن: كلُّ دوال/جداول app_private الحالية إمّا بلا EXECUTE
--        لـauthenticated أو دوال trigger (لا تُستدعى مباشرةً)، والجداول بلا منح.
--    • sync_rows: user_id uuid، entity text، id text، payload jsonb،
--      clinic_id text NULLABLE، _deleted boolean NOT NULL. مالكها postgres، بلا FORCE RLS
--      ⇒ دوال DEFINER (مالكها postgres) تتجاوز RLS (ضروري: can_see_row تقرأ sync_rows
--      وإلا تكرار لا نهائي عبر السياسة).
--
--  قرارات تصميم (انحرافات مقصودة صغيرة عن نص التكليف — راجعها):
--    (أ) can_see_row: قاعدة «clinic_id ∈ عيادات العضو» لا تسري على staff:%/stafflock:%؛
--        هذه تُرى فقط بتقاطع payload->'clinics' (قرار 5) وإلا لتسرّبت هاشات كلمات
--        المرور لصفٍّ موسوم بعيادة العضو.
--    (ب) CHECK (user_id <> tenant_id) على tenant_members: مالكٌ لا يكون عضواً في نفسه
--        (وإلا لانقلب إلى عضو مُقيَّد). يمنع خطأ إداريّاً.
--    (ج) my_membership تعيد مفتاحاً إضافياً server_now (لتفادي ساعة جهاز خاطئة في
--        حساب انتهاء الإيجار) — إضافة فقط لا تغيّر المفاتيح المتفق عليها.
--    (د) الإيجار (lease) يُفرض على العميل فقط (قرار 6)؛ الخادم لا يرفض بسبب انتهائه.
--
--  التراجع: انظر ROLLBACK في CHANGES.md (drop للدوال والجداول الجديدة؛ لا بيانات أصلية).
-- ============================================================================

set lock_timeout = '10s';

-- ───────────────────────── الجداول ─────────────────────────
create table if not exists app_private.tenant_members (
  user_id         uuid primary key references auth.users on delete cascade,
  tenant_id       uuid not null,
  role            text not null check (role in ('admin','clinic')),
  label           text,
  active          boolean not null default true,
  revoked_at      timestamptz,
  lease_days      int not null default 7,
  last_renewed_at timestamptz,
  epoch           int not null default 0,
  created_at      timestamptz not null default now(),
  created_by      uuid,
  constraint tenant_members_not_self check (user_id <> tenant_id)
);

create table if not exists app_private.member_clinics (
  user_id   uuid references app_private.tenant_members(user_id) on delete cascade,
  clinic_id text not null,
  primary key (user_id, clinic_id)
);

create table if not exists app_private.isolation_config (
  tenant_id uuid primary key,
  enforce   boolean not null default true
);

create index if not exists idx_tenant_members_tenant
  on app_private.tenant_members (tenant_id);
-- (member_clinics: PK (user_id, clinic_id) يخدم my_clinics؛ لا فهرس إضافي.)

alter table app_private.tenant_members  enable row level security;
alter table app_private.member_clinics  enable row level security;
alter table app_private.isolation_config enable row level security;
-- 🔴 عمداً: لا CREATE POLICY لأي دور عميل. القراءة/الكتابة عبر دوال DEFINER أو
--    Edge Function (service_role يتجاوز RLS) فقط.
revoke all on app_private.tenant_members   from public, anon, authenticated;
revoke all on app_private.member_clinics   from public, anon, authenticated;
revoke all on app_private.isolation_config from public, anon, authenticated;

-- لازم لتقييم دوال app_private داخل سياسات RLS بدور authenticated.
grant usage on schema app_private to authenticated;

-- ───────────────────────── my_tenant() ─────────────────────────
-- owner (لا صفّ عضوية)      → auth.uid()
-- عضو فعّال                 → tenant_id (enforcing أو لا)
-- عضو موقوف/مسحوب           → NULL (⇒ user_id = NULL ⇒ لا صفوف ولا كتابة)
-- بلا جلسة (auth.uid() NULL) → NULL
create or replace function app_private.my_tenant()
returns uuid
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  m     app_private.tenant_members%rowtype;
begin
  if v_uid is null then
    return null;
  end if;
  select * into m from app_private.tenant_members where user_id = v_uid;
  if not found then
    return v_uid;                                   -- مالك/حساب بلا أعضاء
  end if;
  if m.active is not true or m.revoked_at is not null then
    return null;                                    -- مسحوب
  end if;
  return m.tenant_id;
end;
$fn$;

-- ───────────────────────── my_clinics() ─────────────────────────
-- NULL = كل العيادات (مالك، عضو admin، أو مستأجر غير مُطبِّق).
-- مصفوفة (قد تكون فارغة = لا شيء) لعضو clinic.
-- مسحوب → '{}' (دفاعيّاً؛ my_tenant NULL أصلاً).
create or replace function app_private.my_clinics()
returns text[]
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  m     app_private.tenant_members%rowtype;
  v_enf boolean;
begin
  if v_uid is null then
    return null;       -- لا جلسة: my_tenant() NULL فلا يصل شيء؛ NULL = سلوك المالك
  end if;
  select * into m from app_private.tenant_members where user_id = v_uid;
  if not found then
    return null;                                    -- مالك
  end if;
  if m.active is not true or m.revoked_at is not null then
    return '{}'::text[];                            -- مسحوب: لا شيء
  end if;
  if m.role = 'admin' then
    return null;                                    -- كل عيادات المستأجر
  end if;
  select c.enforce into v_enf from app_private.isolation_config c
   where c.tenant_id = m.tenant_id;
  if coalesce(v_enf, true) is false then
    return null;                                    -- المفتاح مُطفأ للمستأجر
  end if;
  return coalesce(
    (select array_agg(mc.clinic_id order by mc.clinic_id)
       from app_private.member_clinics mc where mc.user_id = v_uid),
    '{}'::text[]);
end;
$fn$;

-- ───────────────────────── can_see_row() ─────────────────────────
-- لا تفحص user_id (المستدعي يفعل: user_id = my_tenant()).
-- DEFINER ضروري: الفرع patients يقرأ sync_rows (تجاوز RLS لمنع التكرار).
create or replace function app_private.can_see_row(
  p_entity  text,
  p_id      text,
  p_clinic  text,
  p_payload jsonb)
returns boolean
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_cl     text[] := app_private.my_clinics();
  v_tenant uuid;
  v_is_staff boolean;
begin
  if auth.uid() is null then
    return false;
  end if;
  if v_cl is null then
    -- مالك / admin / مستأجر غير مُطبِّق: كل صفوف المستأجر (لكن المسحوب: my_tenant NULL
    -- فيفشل شرط user_id في السياسة؛ ونتحقّق هنا أيضاً دفاعيّاً).
    return app_private.my_tenant() is not null;
  end if;
  -- عضو clinic (حتى بلا عيادات: القائمة البيضاء للإعدادات تبقى — قرار 4/5؛
  -- والمسحوب '{}' لكن my_tenant NULL يمنعه في السياسة).

  -- (1) إعدادات
  if p_entity = 'settings' then
    v_is_staff := (p_id like 'staff:%' or p_id like 'stafflock:%');
    if v_is_staff then
      -- يُرى فقط إن تقاطعت payload->'clinics' مع عيادات العضو.
      return coalesce((
        select true
          from jsonb_array_elements_text(
                 -- صفوف الإعدادات تُخزَّن {id, value:{…}} ⇒ المسار الحقيقي value.clinics
                 -- (كما يقرأ clinic_names)؛ المسار العلوي يُقبل أيضاً (توافق/اختبار).
                 case when jsonb_typeof(p_payload -> 'value' -> 'clinics') = 'array'
                      then p_payload -> 'value' -> 'clinics'
                      when jsonb_typeof(p_payload -> 'clinics') = 'array'
                      then p_payload -> 'clinics' else '[]'::jsonb end) e(v)
         where e.v = any (v_cl)
         limit 1), false);
    end if;
    if p_id = 'app.config' or p_id like 'cfg:%' then
      return app_private.my_tenant() is not null;   -- مرجع مشترك (قرار 5)
    end if;
    -- إعداد آخر: يتبع قاعدة العيادة العامة أدناه.
  end if;

  -- (2) clinic_id ضمن عيادات العضو (NULL ⇒ لا يطابق ⇒ يسقط)
  if p_clinic is not null and p_clinic = any (v_cl) then
    return true;
  end if;

  -- (3) مريض مشترك: أيّ صفّ حيّ مرتبط به في عيادات العضو (قرار 3)
  --     يخدمه idx_sync_rows_patient_id (user_id, entity, payload->>'patient_id').
  if p_entity = 'patients' and p_id is not null then
    v_tenant := app_private.my_tenant();
    if v_tenant is null then
      return false;
    end if;
    return exists (
      select 1
        from public.sync_rows c
       where c.user_id = v_tenant
         and c.entity in ('records','debts','prosthetics','appointments','xrays')
         and c.payload ->> 'patient_id' = p_id
         and not c._deleted
         and c.clinic_id = any (v_cl));
  end if;

  return false;
end;
$fn$;

-- ───────────────────────── can_write_row() ─────────────────────────
-- يُرجع NULL إن سُمح، وإلا 'clinic_forbidden'. المستدعي (apply_changes) يمرّر
-- p_stored_clinic = عيادة الصف المخزَّن (أو NULL إن لا صفّ). السياسة تمرّر NULL
-- (فحص العيادة الجديدة فقط؛ المخزَّن تحميه USING = can_see_row).
-- ملاحظة: NULL في p_stored_clinic لا يميّز «لا صف» عن «صف بلا عيادة»؛ لذا يقرأ فرعُ
-- patients الصفَّ المخزَّن بنفسه (قرار المشرف: تعديل مريض مشترك مرئيّ مسموح بلا تغيير
-- العيادة). بقية الكيانات: صفٌّ مخزَّن بلا عيادة غير مرئيّ للعضو أصلاً (stored_row_hidden).
create or replace function app_private.can_write_row(
  p_entity       text,
  p_id           text,
  p_new_clinic   text,
  p_stored_clinic text)
returns text
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_cl      text[] := app_private.my_clinics();
  v_s_cl    text;
  v_s_pl    jsonb;
  v_s_found boolean;
begin
  if app_private.my_tenant() is null then
    return 'clinic_forbidden';                      -- مسحوب/بلا جلسة
  end if;
  if v_cl is null then
    return null;                                    -- مالك / admin / غير مُطبِّق
  end if;

  if p_entity = 'settings' then
    if p_id = 'app.config'
       or p_id like 'cfg:l:clinics:%'
       or p_id like 'staff:%'
       or p_id like 'stafflock:%' then
      return 'clinic_forbidden';
    end if;
    -- إعدادات أخرى: عيادة جديدة NULL مسموحة؛ غير NULL يجب أن تكون ضمن عياداته.
    if p_new_clinic is not null and not (p_new_clinic = any (v_cl)) then
      return 'clinic_forbidden';
    end if;
    return null;
  end if;

  -- P10 قرار المشرف: مريضٌ مشترك مرئيّ للعضو (can_see_row) يجوز له **تعديله** ما دامت
  -- عيادتُه الجديدة = عيادتَه المخزَّنة (لا نقل/لا إعادة وسم). الإنشاء (لا صفّ مخزَّن)
  -- يبقى مشروطاً بعيادة ضمن عياداته أدناه. الصفُّ المخزَّن يُقرأ هنا (DEFINER ⇒ يتجاوز RLS)
  -- فتعمل الدالة نفسُها من السياسة (تمرّر p_stored_clinic = NULL) ومن apply_changes.
  if p_entity = 'patients' and p_id is not null then
    select s.clinic_id, s.payload, true
      into v_s_cl, v_s_pl, v_s_found
      from public.sync_rows s
     where s.user_id = app_private.my_tenant()
       and s.entity = 'patients' and s.id = p_id;
    if coalesce(v_s_found, false) then
      if not app_private.can_see_row('patients', p_id, v_s_cl, v_s_pl) then
        return 'clinic_forbidden';                  -- صفٌّ مخزَّن لا يراه
      end if;
      if p_new_clinic is not distinct from v_s_cl then
        return null;                                -- تعديلٌ بلا تغيير العيادة
      end if;
      if v_s_cl is null then
        return 'clinic_forbidden';                  -- لا إعادة وسم لصفٍّ بلا عيادة
      end if;
      -- عيادة مخزَّنة غير NULL وتغيّرت: تُحكَم بالقاعدة العامة (نقلٌ بين عيادتَيه فقط).
    end if;
  end if;

  -- كيان غير إعدادات: عيادة جديدة إلزامية وضمن عياداته
  if p_new_clinic is null or not (p_new_clinic = any (v_cl)) then
    return 'clinic_forbidden';
  end if;
  -- عيادة الصف المخزَّن (إن وُجدت) يجب أن تكون ضمن عياداته
  if p_stored_clinic is not null and not (p_stored_clinic = any (v_cl)) then
    return 'clinic_forbidden';
  end if;
  return null;
end;
$fn$;

-- ───────────────────────── RPC عامّة ─────────────────────────
-- my_membership: صفّ العضوية (لا يمرّ عبر my_tenant كي يرى المسحوب حالته).
create or replace function public.my_membership()
returns jsonb
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  m     app_private.tenant_members%rowtype;
begin
  if v_uid is null then
    return jsonb_build_object('error', 'not_authenticated');
  end if;
  select * into m from app_private.tenant_members where user_id = v_uid;
  if not found then
    return jsonb_build_object(
      'tenant_id', v_uid, 'role', 'owner', 'clinics', null,
      'active', true, 'lease_days', null, 'last_renewed_at', null,
      'epoch', 0, 'is_owner', true, 'server_now', now());
  end if;
  return jsonb_build_object(
    'tenant_id', m.tenant_id,
    'role', m.role,
    'clinics', case when m.role = 'admin' then null
                    else to_jsonb(coalesce(
                      (select array_agg(mc.clinic_id order by mc.clinic_id)
                         from app_private.member_clinics mc
                        where mc.user_id = v_uid), '{}'::text[])) end,
    'active', (m.active and m.revoked_at is null),
    'lease_days', m.lease_days,
    'last_renewed_at', m.last_renewed_at,
    'epoch', m.epoch,
    'is_owner', false,
    'server_now', now());
end;
$fn$;

-- renew_membership: يجدّد last_renewed_at لعضو فعّال؛ المسحوب يتلقّى membership_revoked.
create or replace function public.renew_membership()
returns jsonb
language plpgsql
volatile
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_uid uuid := auth.uid();
  v_n   int;
begin
  if v_uid is null then
    return jsonb_build_object('error', 'not_authenticated');
  end if;
  if not exists (select 1 from app_private.tenant_members where user_id = v_uid) then
    return public.my_membership();                  -- مالك: is_owner:true
  end if;
  update app_private.tenant_members
     set last_renewed_at = now()
   where user_id = v_uid and active and revoked_at is null;
  get diagnostics v_n = row_count;
  if v_n = 0 then
    return jsonb_build_object('error', 'membership_revoked', 'active', false,
                              'is_owner', false);
  end if;
  return public.my_membership();
end;
$fn$;

-- ───────────────────────── الصلاحيات ─────────────────────────
revoke all on function app_private.my_tenant()                             from public, anon;
revoke all on function app_private.my_clinics()                            from public, anon;
revoke all on function app_private.can_see_row(text,text,text,jsonb)       from public, anon;
revoke all on function app_private.can_write_row(text,text,text,text)      from public, anon;
revoke all on function public.my_membership()                              from public, anon;
revoke all on function public.renew_membership()                           from public, anon;
grant execute on function app_private.my_tenant()                          to authenticated;
grant execute on function app_private.my_clinics()                         to authenticated;
grant execute on function app_private.can_see_row(text,text,text,jsonb)    to authenticated;
grant execute on function app_private.can_write_row(text,text,text,text)   to authenticated;
grant execute on function public.my_membership()                           to authenticated;
grant execute on function public.renew_membership()                        to authenticated;

reset lock_timeout;
