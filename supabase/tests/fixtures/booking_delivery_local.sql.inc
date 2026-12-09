-- Minimal pre-0144 dependencies for the isolated PGlite regression runner.
-- Do not run this fixture against an existing database.
create role anon;
create role authenticated;
create role service_role;
create schema auth;
create schema app_private;
create schema realtime;
create table auth.users(id uuid primary key, email text);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
create function auth.role() returns text language sql stable as $$
  select nullif(current_setting('request.jwt.claim.role',true),'')
$$;
grant usage on schema auth to authenticated;
create table app_private.tenant_members(
  user_id uuid primary key,tenant_id uuid not null,role text not null,
  label text not null default '',active boolean not null default true,
  revoked_at timestamptz
);
create table app_private.member_clinics(
  user_id uuid,clinic_id text,primary key(user_id,clinic_id)
);
create table public.sync_rows(
  user_id uuid not null,entity text not null,id text not null,clinic_id text,
  payload jsonb not null,_hlc text,_deleted boolean not null default false,
  server_seq bigint generated always as identity,
  primary key(user_id,entity,id)
);
create function public.test_sync_revision() returns trigger language plpgsql as $$
begin
  new.server_seq:=nextval(pg_get_serial_sequence('public.sync_rows','server_seq'));
  return new;
end;
$$;
create trigger test_sync_revision before update on public.sync_rows
  for each row execute function public.test_sync_revision();
create function app_private.my_tenant() returns uuid
  language sql stable security definer set search_path = '' as $$
  select case when exists(select 1 from app_private.tenant_members where user_id=auth.uid())
    then (select tenant_id from app_private.tenant_members
      where user_id=auth.uid() and active and revoked_at is null)
    else auth.uid() end
$$;
create function app_private.project_member_payload(text,text,jsonb) returns jsonb
  language sql stable as $$ select $3 $$;
create table realtime.messages(extension text,topic text);
alter table realtime.messages enable row level security;
grant usage on schema realtime to authenticated;
grant select on realtime.messages to authenticated;
create table realtime.test_broadcasts(payload jsonb,event text,topic text,private boolean);
create function realtime.send(jsonb,text,text,boolean) returns void language sql as $$
  insert into realtime.test_broadcasts values($1,$2,$3,$4)
$$;
