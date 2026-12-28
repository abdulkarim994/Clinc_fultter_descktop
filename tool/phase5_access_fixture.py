"""Emit a transaction for a disposable, empty PostgreSQL 17 database.

Uses the project's membership code and policies directly. No network calls,
production identifiers, or credentials. Database guard runs before role DDL.
"""
from pathlib import Path

root = Path(__file__).resolve().parent.parent
migrations = root / 'supabase' / 'migrations'


def migration(prefix):
    path, = migrations.glob(prefix+'*.sql')
    return path.read_text()


def section(sql, start, end):
    a = sql.index(start)
    return sql[a:sql.index(end, a)]


print("""
begin;
do $$ begin
  if current_database() <> 'clinic_phase5_ci' or to_regnamespace('auth') is not null
      or to_regnamespace('app_private') is not null then
    raise exception 'Expected empty clinic_phase5_ci';
  end if;
end $$;
create role anon;
create role authenticated;
create role service_role;
create schema auth;
create schema app_private;
grant usage on schema auth to authenticated;
create table auth.users(id uuid primary key);
create table auth.sessions(id uuid primary key,user_id uuid not null,not_after timestamptz);
create function auth.jwt() returns jsonb language sql stable as
$$select nullif(current_setting('request.jwt.claims',true),'')::jsonb$$;
create function auth.uid() returns uuid language sql stable as
$$select (auth.jwt()->>'sub')::uuid$$;
create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,
 clinic_id text,_hlc text,_deleted boolean default false,_origin text,
 server_seq bigint,updated_at timestamptz,txid bigint, primary key(user_id,entity,id));
alter table public.sync_rows enable row level security;
create table public.subscriptions(user_id uuid primary key,status text,expires_at timestamptz);
create table app_private.config(key text primary key, value jsonb);
create function app_private.money_audit_immutable() returns trigger language plpgsql
as $$begin raise exception 'immutable'; end$$;
""")
members = migration('0120_')
print(section(members, 'create table if not exists app_private.tenant_members', '$fn$;')+'$fn$;')
print(section(migration('0142_'), 'alter table app_private.tenant_members', 'commit;'))
policy = migration('0143_')
print(section(policy, 'create or replace function app_private.member_has_permission', 'CREATE OR REPLACE FUNCTION public.apply_changes'))
print(section(policy, 'CREATE OR REPLACE FUNCTION public.my_membership', 'revoke all on function app_private.require_finance'))
print(section(policy, 'grant execute on function app_private.member_has_permission','revoke all on function public.my_membership'))
print(migration('0146_'))
new, = migrations.glob('*_clinic_access_phase5.sql')
# Check replay, rollback, then installation on the original schema.
print(new.read_text())
print(new.read_text())
print((root/'supabase'/'rollback'/new.name).read_text())
print(new.read_text())
print((root/'tool'/'check_stability_phase5.sql').read_text())
print('rollback;')
