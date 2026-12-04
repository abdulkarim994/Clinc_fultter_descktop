-- TEST ONLY: no application/production schema bootstrap.
-- auth.uid/auth.users and cron are environment stand-ins, NOT money functions.
-- Identity fixtures do not verify Supabase JWT signatures/PostgREST/session RLS.
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
end $$;
create schema auth;
create schema app_private;
create schema cron;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
    nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')::uuid
$$;
grant usage on schema auth to anon, authenticated;
grant execute on function auth.uid() to anon, authenticated;

-- Minimal relational fixture for the pre-existing sync_rows table (its original
-- DDL is not in the migration repository). No financial computation/merge logic.
-- Two hash partitions exercise the real 0129/0131 index-attachment statements.
create table public.sync_rows (
  user_id uuid not null, entity text not null, id text not null,
  payload jsonb not null, clinic_id text,
  _deleted boolean not null default false,
  txid bigint not null default txid_current(),
  server_seq bigint generated always as identity,
  updated_at timestamptz not null default now(),
  primary key (user_id, entity, id)
) partition by hash (user_id);
create table public.sync_rows_p0 partition of public.sync_rows for values with (modulus 2, remainder 0);
create table public.sync_rows_p1 partition of public.sync_rows for values with (modulus 2, remainder 1);
alter table public.sync_rows enable row level security;
revoke all on public.sync_rows from public, anon, authenticated;

-- Scheduler stand-in stores the real 0134 schedule but never runs background jobs.
create table cron.job (jobname text primary key, schedule text, command text);
create function cron.unschedule(text) returns boolean language sql as $$
  with d as (delete from cron.job where jobname = $1 returning 1) select exists(select 1 from d)
$$;
create function cron.schedule(text, text, text) returns bigint language plpgsql as $$
begin
  insert into cron.job values ($1, $2, $3); return 1;
end $$;
