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
print("""
create schema extensions;
create extension pg_trgm with schema extensions;
create function public.norm_name(text) returns text language sql immutable as $$select lower(coalesce($1,''))$$;
create function public.norm_phone(text) returns text language sql immutable as $$select regexp_replace(coalesce($1,''),'[^0-9]','','g')$$;
create function public._admin_guard() returns text language plpgsql as $$
begin
  if auth.uid() is distinct from public.test_id(1) then raise insufficient_privilege; end if;
  return 'test';
end $$;
create table public.admin_audit(actor uuid,actor_email text,action text, detail jsonb);
alter table app_private.config add column updated_at timestamptz;
insert into app_private.config(key,value) values ('r2','{"api_token":"fixture","account_id":"demo"}');
""")
print(migration('0148_'))
scope, = migrations.glob('*_phase5_scope.sql')
monitor, = migrations.glob('*_phase5_monitor.sql')
print(monitor.read_text())
print(scope.read_text())
print("""
select check_access(not has_function_privilege('authenticated','public.monitor_r2_config_v5()','execute')
  and not has_function_privilege('anon','public.monitor_r2_config_v5()','execute'),'server credential grants');
set local role service_role;
select check_access(monitor_r2_config_v5()->>'api_token'='fixture','server only monitor');
reset role;
insert into public.sync_rows(user_id,entity,id,clinic_id,payload) values
(test_id(1),'patients','shared',null,'{"name":"Cross","phone":"123","file_code":"X"}'),
(test_id(1),'appointments','a1','A','{"patient_id":"shared","patient_name":"Cross","date":"2026-03-01"}'),
(test_id(1),'records','r1','B','{"patient_id":"shared","patient_name":"Cross","date":"2026-10-01"}'),
(test_id(1),'records','r2','A','{"patient_id":"shared","patient_name":"Cross","date":"2026-09-01"}'),
(test_id(7),'appointments','a7','A','{"patient_id":"shared","patient_name":"Other","date":"2027-01-01"}');
set local role authenticated;
select test_actor(1);
select check_access(admin_get_config('r2')='{"configured":true}'::jsonb and
 admin_get_config(null)->'r2'=admin_panel_settings()->'r2','credentials in legacy config');
select check_access((select last_activity='2026-10-01' from list_patients_page('B') where patient_key='shared'),'owner directory');
select test_actor(3);
select check_access((select clinic_ids=array['A'] and last_activity='2026-09-01' and registered from list_patients_page('A') where patient_key='shared'),'member directory');
select check_access(not exists(select from list_patients_page('B')),'unassigned clinic');
select check_access(not exists(select from search_patients_page('Cross','B')),'unassigned search');
select test_actor(5);
select check_access((select clinic_ids=array['A'] and last_activity='2026-03-01' from search_patients_page('Cross') where patient_key='shared'),'booking activity only');
reset role;
select test_actor(1);
update public.sync_rows set _deleted=true where id='a1';
set local role authenticated;
select test_actor(5);
select check_access(not exists(select from list_patients_page('A') where patient_key='shared'),'deleted assignment');
select test_actor(6);
select check_access(not exists(select from search_patients_page('Cross')),'revoked assignment');
reset role;
""")
print((root/'supabase/rollback'/scope.name).read_text())
print(scope.read_text())
# Exercise the production installer with the subset present in this database.
# Keep the role boundary, defaults, overloads, stored views and real policies.
print("""
create function public.clinic_readonly_set(uuid) returns boolean language sql as $$select true$$;
create function public.clinics_enforcement_on() returns boolean language sql as $$select true$$;
create function public.clinics_guard(uuid,integer) returns boolean language sql as $$select true$$;
create function public.effective_features(uuid) returns jsonb language sql as $$select '{}'::jsonb$$;
create function public.license_allows_sync(uuid) returns boolean language sql as $$select true$$;
create function public.sync_profile_from_auth() returns trigger language plpgsql as $$begin return new; end$$;
create function public.test_rpc() returns void language sql security definer as
  $$select set_config('fixture.called','yes',true)::void$$;
create function public.test_rpc(v integer) returns setof public.sync_rows
  language sql stable security definer as $$select * from public.member_sync_rows limit $1$$;
create function public.test_rpc(v text) returns text language sql stable as $$select $1$$;
revoke execute on function public.admin_panel_settings(),public.admin_get_config(text),public.admin_set_config(text,jsonb),
 public.my_membership(),public.renew_membership(),public.test_rpc(),public.test_rpc(integer),
 public.test_rpc(text) from public,anon;
grant execute on function public.admin_panel_settings(),public.admin_get_config(text),public.admin_set_config(text,jsonb),
 public.my_membership(),public.renew_membership(),public.test_rpc(),public.test_rpc(integer),
 public.test_rpc(text) to authenticated;
""")
rpc, = migrations.glob('*_phase5_rpc.sql')
# Only the public endpoints above exist in this isolated fixture.
source = rpc.read_text()
start = source.index('  foreach sig')
end = source.index('  ] loop', start)
names = ("'list_patients_page(", "'admin_get_config(", "'admin_panel_settings(",
         "'my_membership(", "'renew_membership(", "'search_patients_page(")
signatures = [s.strip().rstrip(',') for s in source[start:end].splitlines()
              if s.strip().startswith(names)]
assert len(signatures) == len(names)
signatures.extend(["'test_rpc()'", "'test_rpc(integer)'", "'test_rpc(text)'"])
install = (source[:start] + '  foreach sig in array array[' +
           ', '.join(signatures) + source[end:])
print(install)
print("""
set local role authenticated;
select test_actor(1);
select check_access(not has_function_privilege('authenticated','public.clinic_readonly_set(uuid)','execute'),'internal helper');
select check_access(not has_schema_privilege('authenticated','clinic_rpc_v5','usage'),'private schema');
select check_access(public.admin_get_config()#>>'{r2,configured}'='true','admin read');
select check_access(public.admin_panel_settings()#>>'{r2,configured}'='true','nested invoker');
select check_access((select count(*)=1 from public.test_rpc(1)),'setof composite');
select check_access(public.test_rpc('ok'::text)='ok','scalar');
select public.test_rpc();
select check_access(current_setting('fixture.called')='yes','void side effect');
select test_actor(3);
select check_access((select count(*)=1 from list_patients_page('A') where patient_key='shared'),'table results');
select check_access(public.renew_membership()->>'active'='true','nested rpc');
do $$begin
  begin perform public.admin_get_config(); raise exception 'role check skipped';
  exception when insufficient_privilege then null; end;
end$$;
select test_actor(2);
select check_access(not exists(select from member_sync_rows),'expired session read');
do $$begin
  begin perform public.renew_membership(); raise exception 'expired device';
  exception when sqlstate 'PT401' then null; end;
  perform set_config('request.jwt.claims',jsonb_build_object('sub',test_id(3),'session_id',test_id(101))::text,true);
  begin perform public.test_rpc(); raise exception 'wrong session owner';
  exception when sqlstate 'PT401' then null; end;
  perform set_config('request.jwt.claims','{}',true);
  begin perform public.test_rpc(1); raise exception 'no session';
  exception when sqlstate 'PT401' then null; end;
end$$;
reset role;
""")
print((root/'supabase/rollback'/rpc.name).read_text())
print(install)
print('rollback;')
