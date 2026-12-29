"""Emit a disposable PostgreSQL test for the panel migration. Run only on CI."""
from pathlib import Path

root = Path(__file__).resolve().parents[1]
migration, = (root/'supabase/migrations').glob('*_panel_controls_and_users.sql')
directory, = (root/'supabase/migrations').glob('*_panel_directory.sql')
print("""
begin;
do $$ begin
  if current_database() <> 'clinic_phase5_ci'
     or to_regnamespace('app_private') is not null or to_regnamespace('auth') is not null then
    raise exception 'Expected empty clinic_phase5_ci';
  end if;
end $$;
create role authenticated;
create role anon;
create role service_role;
create schema app_private;
grant usage on schema app_private to authenticated;
create schema auth;
create function auth.uid() returns uuid language sql as $$ select null::uuid $$;
create function public._admin_guard() returns text language plpgsql as $$
begin
  if current_setting('fixture.admin',true) is distinct from 'yes' then
    raise insufficient_privilege;
  end if;
  return 'test';
end $$;
create table app_private.config(key text primary key, value jsonb, updated_at timestamptz);
create table admin_audit(actor uuid,actor_email text,action text, detail jsonb);
create function public.admin_get_config(p_key text default null) returns jsonb
language plpgsql security definer as $$ begin
  perform public._admin_guard();
  return (select jsonb_object_agg(key,value) from app_private.config);
end $$;
create table profiles(id uuid, full_name text, email text, created_at date);
create table user_presence(user_id uuid, last_login date,last_seen date,last_ip text,app_version text,platform text);
create table subscriptions(user_id uuid,plan_id integer,status text,expires_at date,trial boolean,session_epoch int,features jsonb,limits_override jsonb);
create table plans(id integer,code text,features jsonb);
create table storage_usage(user_id uuid, used_bytes bigint, quota_bytes bigint,file_count int);
create table devices(user_id uuid, revoked boolean);
create table sync_rows(user_id uuid, clinic_id text, entity text, _deleted boolean);
insert into app_private.config values
  ('r2','{"account_id":"fixture","api_token":"fixture"}',now()),
  ('gate','{"enforce":true,"grace_write_days":7}',now()),
  ('license','{"device_idle_days":30,"grace_days":3}',now());
insert into profiles select lpad(n::text,32,'0')::uuid,'profile',null,current_date from generate_series(1,3) n;
insert into plans values (1,'basic','{"limit":1}');
insert into subscriptions values('00000000000000000000000000000001',1,'active',null,false,0,'{"limit":2}','{"limit":3}');
insert into devices values ('00000000000000000000000000000001',true),('00000000000000000000000000000001',false);
insert into sync_rows values ('00000000000000000000000000000001','a','patients',false),('00000000000000000000000000000001','a','patients',true),
  ('00000000000000000000000000000001',null,'patients',false),('00000000000000000000000000000001','b','xrays',false),('00000000000000000000000000000003','c','patients',false);
""")
print(migration.read_text())
print(directory.read_text())
totals, = (root/'supabase/migrations').glob('*_phase5_panel_totals.sql')
print(totals.read_text())
print("""
set local role authenticated;
do $$ begin
  begin perform public.admin_panel_directory(100,0); raise exception 'unprotected directory';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_panel_settings(); raise exception 'unprotected settings';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_users_page(10,0); raise exception 'unprotected list';
  exception when insufficient_privilege then null; end;
  begin perform public.admin_set_config('gate','{"grace_write_days":1}'); raise exception 'unprotected edit';
  exception when insufficient_privilege then null; end;
end $$;
set local fixture.admin = 'yes';
do $$ declare cfg jsonb; p jsonb; n int; invalid jsonb;
begin
  p := public.admin_users_page(2,0);
  if public.admin_panel_directory(2,0)#>'{rows,0}' is distinct from ((p#>'{rows,0}') - 'counts')
    then raise exception 'incorrect directory'; end if;
  if not (p @> '{"total":3,"limit":2,"offset":0}') or jsonb_array_length(p->'rows')<>2
      or p#>'{rows,0,counts}' is distinct from '{"clinics":2,"patients":2,"xrays":1}'::jsonb
      or p#>>'{rows,0,subscription,features,limit}' is distinct from '3'
      or p#>>'{rows,0,device_count}' is distinct from '1'
      or p#>>'{rows,1,counts,clinics}' is distinct from '0'
      or public.admin_users_page(2,2)#>>'{rows,0,user_id}' is distinct from '00000000-0000-0000-0000-000000000003'
      or public.admin_users_page(2,4)->'rows' is distinct from '[]'::jsonb
    then raise exception 'invalid admin page'; end if;
  foreach n in array array[0,1,7,23,365] loop
    perform public.admin_set_config('license',jsonb_build_object('grace_days',n));
    cfg := public.admin_panel_settings();
    if (cfg#>>'{license,grace_days}')::int is distinct from n
       or cfg#>>'{license,device_idle_days}' is distinct from '30'
       or cfg#>>'{gate,grace_write_days}' is distinct from '7'
       or cfg->'r2' is distinct from '{"configured":true}'::jsonb then raise exception 'settings mismatch'; end if;
  end loop;
  perform public.admin_set_config('gate','{"grace_write_days":0}');
  if public.admin_panel_settings()->'gate' is distinct from '{"enforce":true,"grace_write_days":0}'::jsonb
    then raise exception 'gate merge'; end if;
  foreach invalid in array array['-1'::jsonb,'1.2','"3"','null','true','100000000'] loop
    begin perform public.admin_set_config('license', jsonb_build_object('grace_days',invalid));
      raise exception 'invalid duration accepted'; exception when sqlstate '22023' then null; end;
    begin perform public.admin_set_config('gate', jsonb_build_object('grace_write_days',invalid));
      raise exception 'invalid duration accepted'; exception when sqlstate '22023' then null; end;
  end loop;
  if has_function_privilege('anon','public.admin_panel_settings()','execute') then raise exception 'anonymous access'; end if;
end $$;
reset role;
insert into sync_rows select id,'a','records',false from profiles cross join generate_series(1,1000);
update sync_rows set _deleted=true where clinic_id='b';
insert into sync_rows select id,'','patients',false from profiles;
set local role authenticated;
do $$ begin
 if public.admin_user_entity_counts('00000000000000000000000000000001')
      is distinct from '{"clinics":2,"patients":3,"xrays":0}'::jsonb
   or public.admin_users_page(1,2)#>'{rows,0,counts}'
      is distinct from '{"clinics":3,"patients":2,"xrays":0}'::jsonb
 then raise exception 'stale or cross-tenant counts'; end if;
end $$;
reset role;
""")
print((root/'supabase/rollback'/totals.name).read_text())
print((root/'supabase/rollback'/directory.name).read_text())
print((root/'supabase/rollback'/migration.name).read_text())
print(migration.read_text())
print(directory.read_text())
print('rollback;')
