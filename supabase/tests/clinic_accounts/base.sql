-- Local test stand-in for what existed before migration 0012 and for Supabase's own
-- schemas. Generated from column lists; no data, no secrets. Never apply to a real project.

do $$ begin
 create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
do $$ begin create role service_role nologin bypassrls; exception when duplicate_object then null; end $$;
do $$ begin create role supabase_admin nologin; exception when duplicate_object then null; end $$;
do $$ begin create role supabase_auth_admin nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticator nologin; exception when duplicate_object then null; end $$;
create schema auth; create schema app_private; create schema extensions; create schema cron; create schema net; create schema vault; create schema realtime; create schema storage;
create extension pg_trgm with schema extensions; create extension pgcrypto with schema extensions;
create extension pg_stat_statements with schema extensions;
create publication supabase_realtime;
create table auth.users(id uuid primary key default gen_random_uuid(),email text,created_at timestamptz default now(),last_sign_in_at timestamptz,updated_at timestamptz default now(),raw_user_meta_data jsonb default '{}',raw_app_meta_data jsonb default '{}',phone text,banned_until timestamptz,deleted_at timestamptz,email_confirmed_at timestamptz,encrypted_password text);
create table auth.sessions(id uuid primary key default gen_random_uuid(),user_id uuid references auth.users on delete cascade,not_after timestamptz,created_at timestamptz default now(),updated_at timestamptz default now(),refreshed_at timestamp);
create table auth.refresh_tokens(id bigserial primary key,user_id text,session_id uuid,revoked boolean);
create function auth.uid() returns uuid language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claim.sub',true),''),(nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub'))::uuid $$;
create function auth.role() returns text language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claim.role',true),''),(nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'role'))::text $$;
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claim',true),''),nullif(current_setting('request.jwt.claims',true),''))::jsonb $$;
grant usage on schema auth,extensions,realtime,storage to anon,authenticated,service_role;
grant usage on schema public to anon,authenticated,service_role;
create table cron.job(jobid bigserial primary key,jobname text unique,schedule text,command text,active boolean default true);
create function cron.schedule(text,text,text) returns bigint language sql as $$ insert into cron.job(jobname,schedule,command) values($1,$2,$3) on conflict(jobname) do update set schedule=$2,command=$3 returning jobid $$;
create function cron.unschedule(text) returns boolean language sql as $$ with d as(delete from cron.job where jobname=$1 returning 1) select exists(select 1 from d) $$;
create function cron.unschedule(bigint) returns boolean language sql as $$ with d as(delete from cron.job where jobid=$1 returning 1) select exists(select 1 from d) $$;
create table cron.job_run_details(runid bigserial,jobid bigint,status text,start_time timestamptz,end_time timestamptz,return_message text);
create table net.calls(id bigserial primary key,url text,headers jsonb,body jsonb,at timestamptz default clock_timestamp());
create function net.http_post(url text,body jsonb default '{}',params jsonb default '{}',headers jsonb default '{}',timeout_milliseconds integer default 5000) returns bigint language sql security definer as $$ insert into net.calls(url,headers,body) values($1,$4,$2) returning id $$;
create table vault.decrypted_secrets(name text primary key,decrypted_secret text);
insert into vault.decrypted_secrets values('booking_push_url','http://sender.local'),('booking_push_service_role','stub'),('booking_push_apikey','stub'),('booking_push_worker_secret','stub');
create table realtime.messages(id bigserial primary key,topic text,extension text default 'broadcast',event text,payload jsonb,private boolean,inserted_at timestamptz default clock_timestamp());
alter table realtime.messages enable row level security; grant select on realtime.messages to authenticated;
create function realtime.send(payload jsonb,event text,topic text,private boolean default true) returns void language sql security definer as $$ insert into realtime.messages(payload,event,topic,private) values($1,$2,$3,$4) $$;
create function realtime.topic() returns text language sql stable as $$ select current_setting('realtime.topic',true) $$;
create table storage.buckets(id text primary key,name text,public boolean); create table storage.objects(id uuid,bucket_id text,name text,owner uuid,metadata jsonb);
create sequence public.global_change_seq;

create table public.user_data("id" bigserial not null, "user_id" uuid not null, "data_type" text not null, "data_key" text not null default ''::text, "data" jsonb not null default '{}'::jsonb, "updated_at" timestamptz default now(), primary key("id"));
alter table public.user_data enable row level security;
create table public.applied_ops("user_id" uuid not null default auth.uid(), "op_id" text not null, "applied_at" timestamptz not null default now(), primary key("user_id","op_id"));
alter table public.applied_ops enable row level security;
create table public.sync_rows("user_id" uuid not null default auth.uid(), "entity" text not null, "id" text not null, "payload" jsonb not null default '{}'::jsonb, "clinic_id" text, "_hlc" text not null, "_deleted" bool not null default false, "_origin" text, "server_seq" int8 not null default nextval('global_change_seq'::regclass), "updated_at" timestamptz not null default now(), "txid" int8 not null default 0, primary key("user_id","entity","id")) partition by hash(user_id);
alter table public.sync_rows enable row level security;
create table app_private.config("key" text not null, "value" jsonb not null default '{}'::jsonb, "updated_at" timestamptz not null default now(), primary key("key"));
alter table app_private.config enable row level security;
create table app_private.rate_limit("key" text not null, "window_start" timestamptz not null, "count" int4 not null default 0, primary key("key","window_start"));
alter table app_private.rate_limit enable row level security;
create table public.plans("id" uuid not null default gen_random_uuid(), "code" text not null, "name" text not null, "description" text default ''::text, "is_active" bool not null default true, "features" jsonb not null default '{}'::jsonb, "sort" int4 not null default 0, "created_at" timestamptz default now(), "updated_at" timestamptz default now(), primary key("id"));
alter table public.plans enable row level security;
create table public.subscriptions("id" uuid not null default gen_random_uuid(), "user_id" uuid not null, "plan_id" uuid, "status" text not null default 'none'::text, "starts_at" timestamptz, "expires_at" timestamptz, "features" jsonb not null default '{}'::jsonb, "limits_override" jsonb not null default '{}'::jsonb, "trial" bool not null default false, "session_epoch" int4 not null default 0, "activated_code_id" uuid, "created_at" timestamptz default now(), "updated_at" timestamptz default now(), primary key("id"));
alter table public.subscriptions enable row level security;
create table public.activation_codes("id" uuid not null default gen_random_uuid(), "code_hash" text not null, "code_prefix" text not null, "plan_id" uuid, "features" jsonb not null default '{}'::jsonb, "duration_days" int4, "starts_at" timestamptz, "expires_at" timestamptz, "status" text not null default 'unused'::text, "bound_user_id" uuid, "bound_email" text, "used_at" timestamptz, "created_by" uuid, "note" text default ''::text, "created_at" timestamptz default now(), "updated_at" timestamptz default now(), primary key("id"));
alter table public.activation_codes enable row level security;
create table public.storage_usage("user_id" uuid not null, "used_bytes" int8 not null default 0, "quota_bytes" int8, "file_count" int4 not null default 0, "updated_at" timestamptz default now(), primary key("user_id"));
alter table public.storage_usage enable row level security;
create table public.devices("id" uuid not null default gen_random_uuid(), "user_id" uuid not null, "device_id" text not null, "platform" text, "model" text, "app_version" text, "first_seen" timestamptz default now(), "last_seen" timestamptz default now(), "revoked" bool not null default false, "brand" text, "os_version" text, "last_sync" timestamptz, "hw_id" text, primary key("id"));
alter table public.devices enable row level security;
create table public.user_presence("user_id" uuid not null, "last_seen" timestamptz, "last_login" timestamptz, "last_ip" inet, "app_version" text, "platform" text, "updated_at" timestamptz default now(), primary key("user_id"));
alter table public.user_presence enable row level security;
create table public.notifications("id" uuid not null default gen_random_uuid(), "user_id" uuid not null, "title" text not null, "body" text default ''::text, "kind" text not null default 'info'::text, "read" bool not null default false, "created_at" timestamptz default now(), "data" jsonb not null default '{}'::jsonb, primary key("id"));
alter table public.notifications enable row level security;
create table public.admins("user_id" uuid not null, "email" text, "role" text not null default 'admin'::text, "created_at" timestamptz default now(), primary key("user_id"));
alter table public.admins enable row level security;
create table public.admin_audit("id" int8 not null generated by default as identity, "actor" uuid, "actor_email" text, "action" text not null, "target_user" uuid, "target_email" text, "detail" jsonb not null default '{}'::jsonb, "created_at" timestamptz not null default now(), primary key("id"));
alter table public.admin_audit enable row level security;
create table app_private.qa_appointment_note_cas_enrollment("tenant_id" uuid not null, "enabled" bool not null default false, "enrolled_at" timestamptz not null default now(), "expires_at" timestamptz not null, "reason" text not null, primary key("tenant_id"));
alter table app_private.qa_appointment_note_cas_enrollment enable row level security;
create table app_private.qa_exact_clinical_note_enrollment("tenant_id" uuid not null, "enabled" bool not null default false, "enrolled_at" timestamptz not null default now(), "expires_at" timestamptz not null, "reason" text not null, primary key("tenant_id"));
alter table app_private.qa_exact_clinical_note_enrollment enable row level security;
create table public.sync_rows_p0 partition of public.sync_rows for values with (modulus 64, remainder 0);
create table public.sync_rows_p1 partition of public.sync_rows for values with (modulus 64, remainder 1);
create table public.sync_rows_p2 partition of public.sync_rows for values with (modulus 64, remainder 2);
create table public.sync_rows_p3 partition of public.sync_rows for values with (modulus 64, remainder 3);
create table public.sync_rows_p4 partition of public.sync_rows for values with (modulus 64, remainder 4);
create table public.sync_rows_p5 partition of public.sync_rows for values with (modulus 64, remainder 5);
create table public.sync_rows_p6 partition of public.sync_rows for values with (modulus 64, remainder 6);
create table public.sync_rows_p7 partition of public.sync_rows for values with (modulus 64, remainder 7);
create table public.sync_rows_p8 partition of public.sync_rows for values with (modulus 64, remainder 8);
create table public.sync_rows_p9 partition of public.sync_rows for values with (modulus 64, remainder 9);
create table public.sync_rows_p10 partition of public.sync_rows for values with (modulus 64, remainder 10);
create table public.sync_rows_p11 partition of public.sync_rows for values with (modulus 64, remainder 11);
create table public.sync_rows_p12 partition of public.sync_rows for values with (modulus 64, remainder 12);
create table public.sync_rows_p13 partition of public.sync_rows for values with (modulus 64, remainder 13);
create table public.sync_rows_p14 partition of public.sync_rows for values with (modulus 64, remainder 14);
create table public.sync_rows_p15 partition of public.sync_rows for values with (modulus 64, remainder 15);
create table public.sync_rows_p16 partition of public.sync_rows for values with (modulus 64, remainder 16);
create table public.sync_rows_p17 partition of public.sync_rows for values with (modulus 64, remainder 17);
create table public.sync_rows_p18 partition of public.sync_rows for values with (modulus 64, remainder 18);
create table public.sync_rows_p19 partition of public.sync_rows for values with (modulus 64, remainder 19);
create table public.sync_rows_p20 partition of public.sync_rows for values with (modulus 64, remainder 20);
create table public.sync_rows_p21 partition of public.sync_rows for values with (modulus 64, remainder 21);
create table public.sync_rows_p22 partition of public.sync_rows for values with (modulus 64, remainder 22);
create table public.sync_rows_p23 partition of public.sync_rows for values with (modulus 64, remainder 23);
create table public.sync_rows_p24 partition of public.sync_rows for values with (modulus 64, remainder 24);
create table public.sync_rows_p25 partition of public.sync_rows for values with (modulus 64, remainder 25);
create table public.sync_rows_p26 partition of public.sync_rows for values with (modulus 64, remainder 26);
create table public.sync_rows_p27 partition of public.sync_rows for values with (modulus 64, remainder 27);
create table public.sync_rows_p28 partition of public.sync_rows for values with (modulus 64, remainder 28);
create table public.sync_rows_p29 partition of public.sync_rows for values with (modulus 64, remainder 29);
create table public.sync_rows_p30 partition of public.sync_rows for values with (modulus 64, remainder 30);
create table public.sync_rows_p31 partition of public.sync_rows for values with (modulus 64, remainder 31);
create table public.sync_rows_p32 partition of public.sync_rows for values with (modulus 64, remainder 32);
create table public.sync_rows_p33 partition of public.sync_rows for values with (modulus 64, remainder 33);
create table public.sync_rows_p34 partition of public.sync_rows for values with (modulus 64, remainder 34);
create table public.sync_rows_p35 partition of public.sync_rows for values with (modulus 64, remainder 35);
create table public.sync_rows_p36 partition of public.sync_rows for values with (modulus 64, remainder 36);
create table public.sync_rows_p37 partition of public.sync_rows for values with (modulus 64, remainder 37);
create table public.sync_rows_p38 partition of public.sync_rows for values with (modulus 64, remainder 38);
create table public.sync_rows_p39 partition of public.sync_rows for values with (modulus 64, remainder 39);
create table public.sync_rows_p40 partition of public.sync_rows for values with (modulus 64, remainder 40);
create table public.sync_rows_p41 partition of public.sync_rows for values with (modulus 64, remainder 41);
create table public.sync_rows_p42 partition of public.sync_rows for values with (modulus 64, remainder 42);
create table public.sync_rows_p43 partition of public.sync_rows for values with (modulus 64, remainder 43);
create table public.sync_rows_p44 partition of public.sync_rows for values with (modulus 64, remainder 44);
create table public.sync_rows_p45 partition of public.sync_rows for values with (modulus 64, remainder 45);
create table public.sync_rows_p46 partition of public.sync_rows for values with (modulus 64, remainder 46);
create table public.sync_rows_p47 partition of public.sync_rows for values with (modulus 64, remainder 47);
create table public.sync_rows_p48 partition of public.sync_rows for values with (modulus 64, remainder 48);
create table public.sync_rows_p49 partition of public.sync_rows for values with (modulus 64, remainder 49);
create table public.sync_rows_p50 partition of public.sync_rows for values with (modulus 64, remainder 50);
create table public.sync_rows_p51 partition of public.sync_rows for values with (modulus 64, remainder 51);
create table public.sync_rows_p52 partition of public.sync_rows for values with (modulus 64, remainder 52);
create table public.sync_rows_p53 partition of public.sync_rows for values with (modulus 64, remainder 53);
create table public.sync_rows_p54 partition of public.sync_rows for values with (modulus 64, remainder 54);
create table public.sync_rows_p55 partition of public.sync_rows for values with (modulus 64, remainder 55);
create table public.sync_rows_p56 partition of public.sync_rows for values with (modulus 64, remainder 56);
create table public.sync_rows_p57 partition of public.sync_rows for values with (modulus 64, remainder 57);
create table public.sync_rows_p58 partition of public.sync_rows for values with (modulus 64, remainder 58);
create table public.sync_rows_p59 partition of public.sync_rows for values with (modulus 64, remainder 59);
create table public.sync_rows_p60 partition of public.sync_rows for values with (modulus 64, remainder 60);
create table public.sync_rows_p61 partition of public.sync_rows for values with (modulus 64, remainder 61);
create table public.sync_rows_p62 partition of public.sync_rows for values with (modulus 64, remainder 62);
create table public.sync_rows_p63 partition of public.sync_rows for values with (modulus 64, remainder 63);
create index idx_sync_rows_user_txid_seq on public.sync_rows(user_id,txid,server_seq);
create function public.bump_server_seq() returns trigger language plpgsql as $$ begin new.server_seq:=nextval('public.global_change_seq'); new.txid:=pg_current_xact_id()::text::bigint; new.updated_at:=now(); return new; end $$;
create trigger trg_sync_rows_seq before insert or update on public.sync_rows for each row execute function public.bump_server_seq();
create or replace function public.hlc_is_newer(a text, b text) returns boolean language sql immutable as $$
  select b is null or b = '' or (coalesce(nullif(split_part(a,':',1),''),'0')::numeric, coalesce(nullif(split_part(a,':',2),''),'0'), split_part(a,':',3))
    > (coalesce(nullif(split_part(b,':',1),''),'0')::numeric, coalesce(nullif(split_part(b,':',2),''),'0'), split_part(b,':',3)) $$;

create schema supabase_migrations; create table supabase_migrations.schema_migrations(version text primary key,name text,statements text[]);
create function app_private.assert_self_or_admin(uuid) returns void language sql as 'select 1';
create function public.is_admin() returns boolean language sql stable security definer as $$ select exists(select 1 from public.admins a join auth.users u on u.id=auth.uid() where to_jsonb(a)->>'user_id'=u.id::text or to_jsonb(a)->>'email'=u.email) $$;
create function public._admin_guard() returns text language plpgsql stable security definer as $$ begin if not public.is_admin() then raise insufficient_privilege; end if; return 'admin'; end $$;
create function public.record_storage_delta(bigint,integer) returns void language sql as 'select';

create function public.search_patients_by_phone(p_phone text) returns setof public.sync_rows language sql stable as 'select * from public.sync_rows where false';
create function public.search_debts_by_name(p_user uuid,p_name text) returns setof public.sync_rows language sql stable as 'select * from public.sync_rows where false';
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
CREATE OR REPLACE FUNCTION public.storage_quota_bytes(p_user uuid)
 RETURNS bigint
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$
;
