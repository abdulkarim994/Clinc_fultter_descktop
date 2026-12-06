-- Disposable synthetic fixture; no real user data. Function and policy bodies
-- captured from the deployed schema on 2026-12-06. is_admin is deliberately false
-- so the ordinary authenticated path is tested; no admin bypass is under test.
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE anon NOLOGIN;
CREATE ROLE service_role NOLOGIN;
CREATE SCHEMA auth;
CREATE SCHEMA app_private;
CREATE SCHEMA extensions;
CREATE TABLE auth.users(id uuid PRIMARY KEY, email text);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
SELECT coalesce(nullif(current_setting('request.jwt.claim.sub',true),''),
                nullif(current_setting('request.jwt.claims',true),'')::jsonb ->> 'sub')::uuid
$$;
CREATE FUNCTION public.is_admin() RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT false $$;
CREATE SEQUENCE public.global_change_seq;
GRANT USAGE ON SEQUENCE public.global_change_seq TO authenticated;
CREATE TABLE public.sync_rows("user_id" uuid DEFAULT auth.uid() NOT NULL,"entity" text NOT NULL,"id" text NOT NULL,"payload" jsonb DEFAULT '{}'::jsonb NOT NULL,"clinic_id" text,"_hlc" text NOT NULL,"_deleted" boolean DEFAULT false NOT NULL,"_origin" text,"server_seq" bigint DEFAULT nextval('global_change_seq'::regclass) NOT NULL,"updated_at" timestamp with time zone DEFAULT now() NOT NULL,"txid" bigint DEFAULT 0 NOT NULL);
ALTER TABLE public.sync_rows ADD CONSTRAINT "sync_rows_pkey1" PRIMARY KEY (user_id, entity, id);
CREATE TABLE public.applied_ops("user_id" uuid DEFAULT auth.uid() NOT NULL,"op_id" text NOT NULL,"applied_at" timestamp with time zone DEFAULT now() NOT NULL);
ALTER TABLE public.applied_ops ADD CONSTRAINT "applied_ops_pkey" PRIMARY KEY (user_id, op_id);
CREATE TABLE public.subscriptions("id" uuid DEFAULT gen_random_uuid() NOT NULL,"user_id" uuid NOT NULL,"plan_id" uuid,"status" text DEFAULT 'none'::text NOT NULL,"starts_at" timestamp with time zone,"expires_at" timestamp with time zone,"features" jsonb DEFAULT '{}'::jsonb NOT NULL,"limits_override" jsonb DEFAULT '{}'::jsonb NOT NULL,"trial" boolean DEFAULT false NOT NULL,"session_epoch" integer DEFAULT 0 NOT NULL,"activated_code_id" uuid,"created_at" timestamp with time zone DEFAULT now(),"updated_at" timestamp with time zone DEFAULT now());
ALTER TABLE public.subscriptions ADD CONSTRAINT "subscriptions_pkey" PRIMARY KEY (id);
ALTER TABLE public.subscriptions ADD CONSTRAINT "subscriptions_status_check" CHECK ((status = ANY (ARRAY['none'::text, 'trial'::text, 'active'::text, 'expired'::text, 'frozen'::text, 'banned'::text])));
ALTER TABLE public.subscriptions ADD CONSTRAINT "subscriptions_user_id_key" UNIQUE (user_id);
CREATE TABLE public.plans("id" uuid DEFAULT gen_random_uuid() NOT NULL,"code" text NOT NULL,"name" text NOT NULL,"description" text DEFAULT ''::text,"is_active" boolean DEFAULT true NOT NULL,"features" jsonb DEFAULT '{}'::jsonb NOT NULL,"sort" integer DEFAULT 0 NOT NULL,"created_at" timestamp with time zone DEFAULT now(),"updated_at" timestamp with time zone DEFAULT now());
ALTER TABLE public.plans ADD CONSTRAINT "plans_code_key" UNIQUE (code);
ALTER TABLE public.plans ADD CONSTRAINT "plans_pkey" PRIMARY KEY (id);
CREATE TABLE public.devices("id" uuid DEFAULT gen_random_uuid() NOT NULL,"user_id" uuid NOT NULL,"device_id" text NOT NULL,"platform" text,"model" text,"app_version" text,"first_seen" timestamp with time zone DEFAULT now(),"last_seen" timestamp with time zone DEFAULT now(),"revoked" boolean DEFAULT false NOT NULL,"brand" text,"os_version" text,"last_sync" timestamp with time zone,"hw_id" text);
ALTER TABLE public.devices ADD CONSTRAINT "devices_pkey" PRIMARY KEY (id);
ALTER TABLE public.devices ADD CONSTRAINT "devices_user_id_device_id_key" UNIQUE (user_id, device_id);
CREATE TABLE public.user_presence("user_id" uuid NOT NULL,"last_seen" timestamp with time zone,"last_login" timestamp with time zone,"last_ip" inet,"app_version" text,"platform" text,"updated_at" timestamp with time zone DEFAULT now());
ALTER TABLE public.user_presence ADD CONSTRAINT "user_presence_pkey" PRIMARY KEY (user_id);
CREATE TABLE public.storage_usage("user_id" uuid NOT NULL,"used_bytes" bigint DEFAULT 0 NOT NULL,"quota_bytes" bigint,"file_count" integer DEFAULT 0 NOT NULL,"updated_at" timestamp with time zone DEFAULT now());
ALTER TABLE public.storage_usage ADD CONSTRAINT "storage_usage_pkey" PRIMARY KEY (user_id);
CREATE TABLE public.activation_codes("id" uuid DEFAULT gen_random_uuid() NOT NULL,"code_hash" text NOT NULL,"code_prefix" text NOT NULL,"plan_id" uuid,"features" jsonb DEFAULT '{}'::jsonb NOT NULL,"duration_days" integer,"starts_at" timestamp with time zone,"expires_at" timestamp with time zone,"status" text DEFAULT 'unused'::text NOT NULL,"bound_user_id" uuid,"bound_email" text,"used_at" timestamp with time zone,"created_by" uuid,"note" text DEFAULT ''::text,"created_at" timestamp with time zone DEFAULT now(),"updated_at" timestamp with time zone DEFAULT now());
ALTER TABLE public.activation_codes ADD CONSTRAINT "activation_codes_code_hash_key" UNIQUE (code_hash);
ALTER TABLE public.activation_codes ADD CONSTRAINT "activation_codes_pkey" PRIMARY KEY (id);
ALTER TABLE public.activation_codes ADD CONSTRAINT "activation_codes_status_check" CHECK ((status = ANY (ARRAY['unused'::text, 'used'::text, 'revoked'::text])));
CREATE TABLE public.admin_audit("id" bigint NOT NULL,"actor" uuid,"actor_email" text,"action" text NOT NULL,"target_user" uuid,"target_email" text,"detail" jsonb DEFAULT '{}'::jsonb NOT NULL,"created_at" timestamp with time zone DEFAULT now() NOT NULL);
ALTER TABLE public.admin_audit ADD CONSTRAINT "admin_audit_pkey" PRIMARY KEY (id);
CREATE TABLE app_private.config("key" text NOT NULL,"value" jsonb DEFAULT '{}'::jsonb NOT NULL,"updated_at" timestamp with time zone DEFAULT now() NOT NULL);
ALTER TABLE app_private.config ADD CONSTRAINT "config_pkey" PRIMARY KEY (key);
CREATE TABLE app_private.tenant_members("user_id" uuid NOT NULL,"tenant_id" uuid NOT NULL,"role" text NOT NULL,"label" text,"active" boolean DEFAULT true NOT NULL,"revoked_at" timestamp with time zone,"lease_days" integer DEFAULT 7 NOT NULL,"last_renewed_at" timestamp with time zone,"epoch" integer DEFAULT 0 NOT NULL,"created_at" timestamp with time zone DEFAULT now() NOT NULL,"created_by" uuid);
ALTER TABLE app_private.tenant_members ADD CONSTRAINT "tenant_members_not_self" CHECK ((user_id <> tenant_id));
ALTER TABLE app_private.tenant_members ADD CONSTRAINT "tenant_members_pkey" PRIMARY KEY (user_id);
ALTER TABLE app_private.tenant_members ADD CONSTRAINT "tenant_members_role_check" CHECK ((role = ANY (ARRAY['admin'::text, 'clinic'::text])));
CREATE TABLE app_private.member_clinics("user_id" uuid NOT NULL,"clinic_id" text NOT NULL);
ALTER TABLE app_private.member_clinics ADD CONSTRAINT "member_clinics_pkey" PRIMARY KEY (user_id, clinic_id);
CREATE TABLE app_private.isolation_config("tenant_id" uuid NOT NULL,"enforce" boolean DEFAULT true NOT NULL);
ALTER TABLE app_private.isolation_config ADD CONSTRAINT "isolation_config_pkey" PRIMARY KEY (tenant_id);
ALTER TABLE public.subscriptions ADD FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE public.devices ADD FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE public.user_presence ADD FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE public.storage_usage ADD FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE app_private.tenant_members ADD FOREIGN KEY(user_id) REFERENCES auth.users(id) ON DELETE CASCADE;
ALTER TABLE app_private.member_clinics ADD FOREIGN KEY(user_id) REFERENCES app_private.tenant_members(user_id) ON DELETE CASCADE;
CREATE TABLE public.device_cursors(user_id uuid, detail text);
CREATE TABLE public.device_sync_state(user_id uuid, detail text);
CREATE TABLE public.archive_log(user_id uuid, detail text);
CREATE TABLE public.archive_horizon(user_id uuid, detail text);
CREATE TABLE public.audit_log(user_id uuid, detail text);
CREATE TABLE public.client_errors(user_id uuid, detail text);
CREATE TABLE public._bool_flags_backup_20260731(user_id uuid, detail text);
CREATE TABLE public._thumb_cleanup_backup_20260730(user_id uuid, detail text);
CREATE OR REPLACE FUNCTION app_private.my_tenant()
 RETURNS uuid
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION app_private.my_clinics()
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION app_private.assert_self_or_admin(p_user uuid)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  if p_user is not null
     and coalesce(p_user = (select app_private.my_tenant()), false) then
    return;                                    -- الهدفُ هو مستأجرُ المستدعي (عضوُ عيادة)
  end if;
  if public.is_admin() then
    return;                                    -- مسؤولٌ موثَّق (admins.user_id)
  end if;
  raise exception 'forbidden: helper target is not the caller'
    using errcode = '42501';
end;
$function$
;
CREATE OR REPLACE FUNCTION app_private.can_see_row(p_entity text, p_id text, p_clinic text, p_payload jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION app_private.can_write_row(p_entity text, p_id text, p_new_clinic text, p_stored_clinic text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare
  v_cl      text[] := app_private.my_clinics();
  v_s_cl    text;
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

  -- P10 قرار المالك (يلغي قرار المشرف السابق): «بيانات كل مريض وحساباته تتبع عيادته؛
  -- السجلات منفصلة». المريضُ المشترك المرئيّ (can_see_row عبر سجلّاتٍ مرتبطة) **للقراءة
  -- فقط** لعضو clinic من غير عيادته: لا تعديل ولا حذف (tombstone) ولا إعادة وسم. الصفُّ
  -- المخزَّن يُقرأ هنا (DEFINER ⇒ يتجاوز RLS) فتعمل الدالة من السياسة (p_stored_clinic
  -- = NULL) ومن apply_changes. الإنشاء (لا صفٌّ مخزَّن) مشروطٌ بعيادةٍ ضمن عياداته أدناه،
  -- وللعضو إضافةُ سجلاته/ديونه/مواعيده (كياناتٌ أخرى بعيادته) المرتبطة بالمريض المشترك.
  if p_entity = 'patients' and p_id is not null then
    select s.clinic_id, true
      into v_s_cl, v_s_found
      from public.sync_rows s
     where s.user_id = app_private.my_tenant()
       and s.entity = 'patients' and s.id = p_id;
    if coalesce(v_s_found, false) then
      -- عيادة الصفّ المخزَّن يجب أن تكون ضمن عياداته (NULL ⇒ ليست ضمنها) لأيّ
      -- تعديل/حذف؛ والعيادة الجديدة تُفحص أدناه (لا نقل إلى عيادةٍ ليست له).
      if v_s_cl is null or not (v_s_cl = any (v_cl)) then
        return 'clinic_forbidden';
      end if;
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
$function$
;
CREATE OR REPLACE FUNCTION app_private.stored_clinic_of(p_tenant uuid, p_entity text, p_id text)
 RETURNS text
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  -- لا تُرجِع شيئاً إلا لمستأجر المستدعي نفسِه (لا تسريبَ عبر uuid يختاره العميل).
  select s.clinic_id
    from public.sync_rows s
   where p_tenant is not null
     and p_tenant = (select app_private.my_tenant())
     and s.user_id = p_tenant and s.entity = p_entity and s.id = p_id
$function$
;
CREATE OR REPLACE FUNCTION app_private.stored_row_hidden(p_tenant uuid, p_entity text, p_id text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  -- صحيحٌ فقط إن وُجد الصفُّ **ولا يراه** المستدعي (RLS ستُخفيه ⇒ نرفض العمليةَ
  -- بدل أن تنفجر الدفعةُ بخطأ RLS عند ON CONFLICT DO UPDATE).
  select exists (
    select 1 from public.sync_rows s
     where p_tenant is not null
       and p_tenant = (select app_private.my_tenant())
       and s.user_id = p_tenant and s.entity = p_entity and s.id = p_id
       and not app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
$function$
;
CREATE OR REPLACE FUNCTION app_private.clinic_names_full(p_uid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare v_out jsonb; begin   if p_uid is null then raise exception 'clinic_names: missing user' using errcode='22023'; end if;   v_out := (
  with blob as (
    select distinct trim(both from e.value #>> '{}') as name
      from public.sync_rows s,
           jsonb_array_elements(
             case when jsonb_typeof(s.payload->'value'->'clinics') = 'array'
                  then s.payload->'value'->'clinics'
                  else '[]'::jsonb end
           ) e
     where s.user_id = p_uid and s.entity = 'settings' and s.id = 'app.config'
       and coalesce(s._deleted, false) = false
       and trim(both from e.value #>> '{}') <> ''
  ),
  items as (
    select substr(s.id, char_length('cfg:l:clinics:') + 1) as slug,
           coalesce(s._deleted, false) as dead,
           nullif(trim(both from s.payload->'value'->>'v'), '') as name
      from public.sync_rows s
     where s.user_id = p_uid and s.entity = 'settings'
       and s.id like 'cfg:l:clinics:%'
  ),
  live as (
    select distinct name from items where not dead and name is not null
  ),
  survivors as (
    -- اسمٌ من الكتلة يسقط إن غطّاه صفُّ عنصرٍ بنفس السلاج (حي أو شاهدة):
    -- الحي يعوّضه (يظهر عبر live)، والشاهدة حذفٌ صريح له.
    select b.name from blob b
     where not exists (
       select 1 from items i
        where i.slug = replace(replace(replace(b.name, '~', '~0'),
                                       '.', '~1'), ':', '~2')
     )
  )
  select coalesce(
    (select jsonb_agg(name order by name)
       from (select name from survivors union select name from live) t),
    '[]'::jsonb
  )); return v_out; end; $function$
;
CREATE OR REPLACE FUNCTION app_private.assert_write_licensed()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  v_uid := (select app_private.my_tenant());   -- المستأجر (المالك: auth.uid() نفسُه)
  if v_uid is null then
    if (select auth.uid()) is null then
      raise exception 'not authenticated' using errcode = '28000';
    end if;
    raise exception 'membership_revoked' using errcode = '42501';
  end if;
  if public.is_admin() then
    return null;                                  -- مسؤولٌ موثّق
  end if;
  if public.license_allows_sync(v_uid) then
    return null;                                  -- اشتراكٌ سارٍ
  end if;

  -- م374 — منتهٍ: هل نحن داخل **نافذة الإتمام**؟
  -- طولُها من `app_private.config` مفتاح `gate` ⇒ `grace_write_days`
  -- (الغائبُ = 7؛ والصفرُ = **إطفاءُ طوارئٍ** يعيد السلوكَ القديم بلا DDL).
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
$function$
;
CREATE OR REPLACE FUNCTION app_private.assert_row_writable_in_grace()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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

  -- (أ) تعديلُ صفٍّ **موجودٍ على الخادم سلفاً** ⇒ إتمامٌ مسموح.
  --     (يغطّي «حضر» وأيَّ تعديلٍ لموعدٍ أو سجلٍّ قديم. والفحصُ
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
$function$
;
CREATE OR REPLACE FUNCTION public.license_allows_sync(p_uid uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION public.effective_features(p_user uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION public.hlc_clamp_future(h text)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  ms      bigint;
  ceiling bigint;
begin
  if h is null or h = '' then return h; end if;
  ms := nullif(split_part(h, ':', 1), '')::bigint;
  if ms is null then return h; end if;
  -- الحدّ: الآن (ملي ثانية) + 24 ساعة، مطابقٌ لـkMaxClockDriftMs في العميل.
  ceiling := (extract(epoch from now()) * 1000)::bigint + 86400000;
  if ms <= ceiling then return h; end if;
  -- القصّ إلى **الآن** لا إلى السقف: القصّ إلى (الآن+الحدّ) يترك الختم في
  -- المستقبل 24 ساعة فيظلّ يحجب التعديلات يوماً كاملاً. الكشف بالسقف،
  -- والهبوط إلى الحاضر.
  return ((extract(epoch from now()) * 1000)::bigint)::text || ':' ||
         coalesce(nullif(split_part(h, ':', 2), ''), '0') || ':' ||
         split_part(h, ':', 3);
end;
$function$
;
CREATE OR REPLACE FUNCTION public.hlc_is_newer(a text, b text)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  am bigint; ac bigint; ad text;
    bm bigint; bc bigint; bd text;
    begin
      if b is null then return true;  end if;
        if a is null then return false; end if;
          am := nullif(split_part(a, ':', 1), '')::bigint;
            ac := coalesce(nullif(split_part(a, ':', 2), '')::bigint, 0);
              ad := split_part(a, ':', 3);
                bm := nullif(split_part(b, ':', 1), '')::bigint;
                  bc := coalesce(nullif(split_part(b, ':', 2), '')::bigint, 0);
                    bd := split_part(b, ':', 3);
                      if am is distinct from bm then return coalesce(am, 0) > coalesce(bm, 0); end if;
                        if ac <> bc then return ac > bc; end if;
                          return coalesce(ad, '') > coalesce(bd, '');
                          end;
                          $function$
;
CREATE OR REPLACE FUNCTION public.clinic_readonly_set(p_uid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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

  v_all := app_private.clinic_names_full(p_uid);   -- م193: التجميعُ الكامل (حارسُ الاشتراك يرى الكلَّ ولو كان المستدعي عضواً مقيَّداً)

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
$function$
;
CREATE OR REPLACE FUNCTION public.clinics_guard(p_uid uuid, p_count integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION public.clinics_enforcement_on()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'app_private', 'pg_temp'
AS $function$
  select coalesce((select (value->>'enforce_clinics')::boolean
                     from app_private.config where key='gate'), false)
$function$
;
CREATE OR REPLACE FUNCTION public.clinic_names(p_uid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_caller uuid   := (select auth.uid());
  v_tenant uuid   := (select app_private.my_tenant());
  v_my     text[] := (select app_private.my_clinics());
  v_out    jsonb;
begin
  if p_uid is null then raise exception 'clinic_names: missing user' using errcode='22023'; end if;
  -- المستدعي هو الهدف، أو الهدفُ مستأجرُه (عضو)، أو مسؤولٌ موثَّق.
  if v_caller is not null and p_uid <> v_caller
     and p_uid is distinct from v_tenant and not public.is_admin() then
    raise exception 'clinic_names: forbidden' using errcode='42501';
  end if;
  v_out := app_private.clinic_names_full(p_uid);
  -- قرار ٧: العضوُ المقيَّد يرى أسماءَ عياداته فقط (المالك/الإدارة: v_my = NULL ⇒ الكلّ).
  if v_my is not null and p_uid is not distinct from v_tenant then
    select coalesce(jsonb_agg(e.value order by e.value #>> '{}'), '[]'::jsonb)
      into v_out
      from jsonb_array_elements(v_out) e
     where exists (select 1 from unnest(v_my) c
                    where trim(both from c) = trim(both from e.value #>> '{}'));
  end if;
  return v_out;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.bump_server_seq()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
begin
  new.server_seq := nextval('global_change_seq');
  new.updated_at := now();
  new.txid       := pg_current_xact_id()::text::bigint;
  return new;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.apply_changes(ops jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_tenant        uuid := app_private.my_tenant();
  v_is_mem        boolean := auth.uid() is distinct from app_private.my_tenant();
  v_wr            text;
  op              jsonb;
  v_opid          text; v_entity text; v_action text; v_id text; v_hlc text;
  v_payload       jsonb; v_clinic text; v_origin text;
  cur             sync_rows%rowtype;
  v_cur_found     boolean;
  v_fin_seq       bigint;
  v_fin_hlc       text;
  did_apply       boolean;
  v_feat          jsonb;
  v_results_arr   jsonb[] := '{}'::jsonb[];
  v_cc            int;
  v_guard         jsonb;
  v_ro            jsonb;
  v_ro_done       boolean := false;
  v_active        jsonb;
  v_op_cl         text;
  v_cur_cl        text;
  v_max           int;
  v_names         jsonb;
  v_cl_done       boolean := false;
  v_cl_live_start int := 0;
  v_cl_batch_dels int := 0;
  v_cl_batch_adds int := 0;
begin
  if auth.uid() is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  if v_tenant is null then
    for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
      v_entity := op->>'entity';
      v_id     := coalesce(op->>'id', op->'row'->>'id');
      if v_entity is null or v_id is null then
        continue;
      end if;
      v_results_arr := array_append(v_results_arr, jsonb_build_object(
        'op_id', op->>'op_id', 'entity', v_entity, 'id', v_id,
        'rejected', 'membership_revoked'));
    end loop;
    return jsonb_build_object('results', coalesce(to_jsonb(v_results_arr), '[]'::jsonb),
                              'error', 'membership_revoked');
  end if;

  if not public.license_allows_sync(v_tenant) then
    raise exception 'license: subscription inactive — activate to sync'
      using errcode = 'P0001';
  end if;

  if exists (
    select 1 from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) c(op)
     where c.op->>'entity' = 'settings'
       and coalesce(c.op->>'id', c.op->'row'->>'id') like 'cfg:l:clinics:%'
  ) then
    v_names := public.clinic_names(v_tenant);
    v_cl_live_start := jsonb_array_length(v_names);
    select count(*) into v_cl_batch_dels
      from (
        select distinct coalesce(d.op->>'id', d.op->'row'->>'id') as target
          from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) d(op)
         where d.op->>'entity' = 'settings'
           and coalesce(d.op->>'action', 'upsert') = 'delete'
           and coalesce(d.op->>'id', d.op->'row'->>'id') like 'cfg:l:clinics:%'
           and not (
             d.op->>'op_id' is not null
             and exists (
               select 1 from applied_ops a
                where a.user_id = v_tenant and a.op_id = d.op->>'op_id')
           )
      ) t
     where exists (
       select 1 from sync_rows r
        where r.user_id = v_tenant and r.entity = 'settings'
          and r.id = t.target
          and coalesce(r._deleted, false) = false
     );
    v_cl_done := true;
  end if;

  for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
    v_opid    := op->>'op_id';
    v_entity  := op->>'entity';
    v_action  := coalesce(op->>'action', 'upsert');
    v_payload := coalesce(op->'row', '{}'::jsonb);
    v_id      := coalesce(op->>'id',  v_payload->>'id');
    v_hlc     := coalesce(op->>'hlc', v_payload->>'_hlc');
    v_clinic  := v_payload->>'clinic_id';
    v_origin  := v_payload->>'_origin';

    if v_entity is null or v_id is null then
      continue;
    end if;

    if v_is_mem then
      if app_private.stored_row_hidden(v_tenant, v_entity, v_id) then
        v_wr := 'clinic_forbidden';
      else
        v_wr := app_private.can_write_row(
                  v_entity, v_id, nullif(v_clinic, ''),
                  nullif(app_private.stored_clinic_of(v_tenant, v_entity, v_id), ''));
      end if;
      if v_wr is not null then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', v_wr, 'clinic', nullif(v_clinic, '')));
        continue;
      end if;
    end if;

    if v_entity = 'settings' and v_id = 'app.config' and v_action <> 'delete'
       and jsonb_typeof(v_payload->'value'->'clinics') = 'array' then
      v_cc := jsonb_array_length(v_payload->'value'->'clinics');
      if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
      v_active := v_feat->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(v_feat->>'max_clinics','')::int,
                      jsonb_array_length(v_active)) then
        null;
      else
        v_guard := public.clinics_guard(v_tenant, v_cc);
        if (v_guard->>'block')::boolean then
          raise exception 'clinics_over_limit: % of %',
            v_guard->>'count', v_guard->>'max' using errcode = 'P0001';
        end if;
      end if;
    end if;

    if v_entity = 'settings' and v_id like 'cfg:l:clinics:%'
       and v_action <> 'delete'
       and (v_payload->'value'->>'v') is not null then
      if not exists (
        select 1 from sync_rows r
         where r.user_id = v_tenant and r.entity = 'settings' and r.id = v_id
           and coalesce(r._deleted, false) = false
      ) then
        if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
        v_max := nullif(v_feat->>'max_clinics', '')::int;
        if v_max is not null and v_max > 0
           and public.clinics_enforcement_on() then
          if not v_cl_done then
            v_names := public.clinic_names(v_tenant);
            v_cl_live_start := jsonb_array_length(v_names);
            v_cl_done := true;
          end if;
          if not exists (
               select 1 from jsonb_array_elements(v_names) n
                where trim(both from n.value #>> '{}') =
                      trim(both from v_payload->'value'->>'v')
             ) then
            v_cl_batch_adds := v_cl_batch_adds + 1;
            if v_cl_live_start + v_cl_batch_adds - v_cl_batch_dels >
               greatest(v_max, v_cl_live_start) then
              v_results_arr := array_append(v_results_arr, jsonb_build_object(
                'op_id', v_opid, 'entity', v_entity, 'id', v_id,
                'rejected', 'clinics_over_limit',
                'max', v_max, 'live', v_cl_live_start));
              continue;
            end if;
          end if;
        end if;
      end if;
    end if;

    -- قراءةٌ واحدةٌ فقط للصفّ المخزون (تُستعمل لعيادة المخزون و HLC والنتيجة عند عدم التعديل)
    select * into cur from sync_rows
     where user_id = v_tenant and entity = v_entity and id = v_id;
    v_cur_found := found;

    v_op_cl := coalesce(nullif(trim(both from v_payload->>'clinic'), ''),
                        nullif(trim(both from v_payload->>'clinic_id'), ''),
                        nullif(trim(both from v_clinic), ''));
    v_cur_cl := case when v_cur_found then nullif(trim(both from cur.clinic_id), '') else null end;
    if v_entity <> 'settings' and (v_op_cl is not null or v_cur_cl is not null) then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_tenant);
        v_ro_done := true;
      end if;
      if v_ro is not null and (
           (v_op_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_op_cl))
        or (v_cur_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_cur_cl))
      ) then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', 'clinic_readonly',
          'clinic', coalesce(v_op_cl, v_cur_cl)));
        continue;
      end if;
    end if;

    v_hlc := public.hlc_clamp_future(v_hlc);
    if v_payload ? '_hlc' then
      v_payload := jsonb_set(v_payload, '{_hlc}', to_jsonb(v_hlc));
    end if;

    if v_opid is not null and exists (select 1 from applied_ops where user_id = v_tenant and op_id = v_opid) then
      v_results_arr := array_append(v_results_arr, jsonb_build_object(
        'op_id', v_opid, 'entity', v_entity, 'id', v_id,
        'server_seq', case when v_cur_found then cur.server_seq else null end,
        'applied_hlc', case when v_cur_found then cur._hlc else null end,
        'skipped', true));
      continue;
    end if;

    did_apply := false;
    v_fin_seq := case when v_cur_found then cur.server_seq else null end;
    v_fin_hlc := case when v_cur_found then cur._hlc else null end;

    if not v_cur_found
       or hlc_is_newer(v_hlc, cur._hlc)
       or (cur._hlc is distinct from public.hlc_clamp_future(cur._hlc)
           and v_hlc = public.hlc_clamp_future(v_hlc)) then
      insert into sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
      values (v_tenant, v_entity, v_id, v_payload, v_clinic, v_hlc, (v_action = 'delete'), v_origin)
      on conflict (user_id, entity, id) do update
        set payload   = excluded.payload,
            clinic_id = excluded.clinic_id,
            _hlc      = excluded._hlc,
            _deleted  = excluded._deleted,
            _origin   = excluded._origin
      returning server_seq, _hlc into v_fin_seq, v_fin_hlc;
      did_apply := true;
    end if;

    if v_opid is not null then
      insert into applied_ops (user_id, op_id) values (v_tenant, v_opid)
      on conflict (user_id, op_id) do nothing;
    end if;

    v_results_arr := array_append(v_results_arr, jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', v_fin_seq, 'applied_hlc', v_fin_hlc, 'applied', did_apply));
  end loop;

  return jsonb_build_object('results', coalesce(to_jsonb(v_results_arr), '[]'::jsonb));
end;
$function$
;
CREATE OR REPLACE FUNCTION public.delete_my_account()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  t     text;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated' USING ERRCODE = '28000';
  END IF;

  -- م185 — أكواد التنشيط: تجريدٌ من الهوية لا حذفاً. حذفُ الصف يمحو سجلّ
  -- الترخيص عند الإدارة، وإعادةُ الكود صالحاً تفتح ثغرة تجربةٍ لا نهائية.
  IF to_regclass('public.activation_codes') IS NOT NULL THEN
    UPDATE public.activation_codes
       SET bound_user_id = NULL,
           bound_email   = NULL,
           note          = btrim(coalesce(note, '') || ' [حساب محذوف]'),
           updated_at    = now()
     WHERE bound_user_id = v_uid;
  END IF;

  -- بيانات المستدعي حصراً — user_id = auth.uid() في كل جدول.
  -- 🔴 عند إضافة أي جدول يحمل user_id: أضِفه هنا، أو اجعل مفتاحه الأجنبي
  --    ON DELETE CASCADE. حارس account_purge_gaps() أدناه يكشف النسيان.
  FOREACH t IN ARRAY ARRAY[
    'sync_rows',                      -- الشرائح تتبع الأصل بالتتالي
    'applied_ops',
    'device_cursors',
    'device_sync_state',
    'archive_log',
    'archive_horizon',
    'audit_log',
    -- B-11 (م366) — كان غائباً عن القائمة ولا FK ولا trigger يعوّض الإغفال،
    -- والحقولُ تشمل رسالةً وسياقاً ومكدَّساً ومعرّفَي مستخدمٍ وجهاز. وسجلُّ
    -- التدقيق admin_audit **لا يُحذف** (قرارُ التقرير صريح).
    'client_errors',
    -- م185 — بقايا مهاجرات قديمة تحمل بيانات مستخدمين (كانت تبقى بعد الحذف)
    '_bool_flags_backup_20260731',
    '_thumb_cleanup_backup_20260730'
  ] LOOP
    IF to_regclass('public.' || t) IS NOT NULL THEN
      EXECUTE format('DELETE FROM public.%I WHERE user_id = $1', t)
        USING v_uid;
    END IF;
  END LOOP;

  -- صفّ المستخدم أخيراً: يتتالى معه كل ما ارتبط به بـCASCADE.
  DELETE FROM auth.users WHERE id = v_uid;
END;
$function$
;
CREATE TRIGGER trg_applied_ops_license_gate BEFORE INSERT OR DELETE OR UPDATE ON public.applied_ops FOR EACH STATEMENT EXECUTE FUNCTION app_private.assert_write_licensed();
CREATE TRIGGER trg_sync_rows_license_gate BEFORE INSERT OR DELETE OR UPDATE ON public.sync_rows FOR EACH STATEMENT EXECUTE FUNCTION app_private.assert_write_licensed();
CREATE TRIGGER trg_sync_rows_grace_row BEFORE INSERT OR DELETE OR UPDATE ON public.sync_rows FOR EACH ROW EXECUTE FUNCTION app_private.assert_row_writable_in_grace();
CREATE TRIGGER trg_sync_rows_seq BEFORE INSERT OR UPDATE ON public.sync_rows FOR EACH ROW EXECUTE FUNCTION bump_server_seq();
ALTER TABLE public.sync_rows ENABLE ROW LEVEL SECURITY;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.sync_rows TO authenticated;
CREATE POLICY sync_rows_select ON public.sync_rows FOR SELECT TO authenticated USING (((user_id = ( SELECT app_private.my_tenant() AS my_tenant)) AND ((( SELECT app_private.my_clinics() AS my_clinics) IS NULL) OR app_private.can_see_row(entity, id, clinic_id, payload))));
CREATE POLICY sync_rows_insert ON public.sync_rows FOR INSERT TO authenticated WITH CHECK (((user_id = ( SELECT app_private.my_tenant() AS my_tenant)) AND ((( SELECT app_private.my_clinics() AS my_clinics) IS NULL) OR (app_private.can_write_row(entity, id, clinic_id, NULL::text) IS NULL))));
CREATE POLICY sync_rows_update ON public.sync_rows FOR UPDATE TO authenticated USING (((user_id = ( SELECT app_private.my_tenant() AS my_tenant)) AND ((( SELECT app_private.my_clinics() AS my_clinics) IS NULL) OR app_private.can_see_row(entity, id, clinic_id, payload)))) WITH CHECK (((user_id = ( SELECT app_private.my_tenant() AS my_tenant)) AND ((( SELECT app_private.my_clinics() AS my_clinics) IS NULL) OR (app_private.can_write_row(entity, id, clinic_id, NULL::text) IS NULL))));
ALTER TABLE public.applied_ops ENABLE ROW LEVEL SECURITY;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.applied_ops TO authenticated;
CREATE POLICY applied_ops_rw ON public.applied_ops FOR ALL TO authenticated USING ((user_id = ( SELECT app_private.my_tenant() AS my_tenant))) WITH CHECK ((user_id = ( SELECT app_private.my_tenant() AS my_tenant)));
GRANT USAGE ON SCHEMA public,auth,app_private TO authenticated;
REVOKE ALL ON FUNCTION public.delete_my_account() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.delete_my_account() TO authenticated;
