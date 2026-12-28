-- Run only through phase5_access_fixture.py in the ephemeral CI database.
create function public.check_access(ok boolean,label text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'Failed: %',label; end if;
end $$;
create function public.test_id(n int) returns uuid language sql immutable as $$
  select ('00000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid
$$;
create function public.test_actor(n int) returns void language sql as $$
  select set_config('request.jwt.claims',jsonb_build_object(
    'sub',test_id(n),'session_id',test_id(100+n),'role','authenticated')::text,true)
$$;
insert into auth.users select test_id(i) from generate_series(1,7) i;
insert into auth.sessions select test_id(100+i),test_id(i),null from generate_series(1,7) i;
insert into app_private.config values('gate','{"enforce":true}');
insert into public.subscriptions values(test_id(1),'active',now()+interval '1 day');
insert into app_private.tenant_members(user_id,tenant_id,role,permissions)
 select test_id(i),test_id(1),case when i=2 then 'admin' else 'clinic' end,
 jsonb_build_object('patients_records',i in (3,6),'finance',i in (4,6),'xrays',true)
 from generate_series(2,6) i;
insert into app_private.member_clinics select test_id(i),'A' from generate_series(3,6) i;
insert into public.sync_rows(user_id,clinic_id,entity,id,payload)
 select test_id(n),cl,ent,cl||'-'||ent,'{"diagnosis":"synthetic","amount":17,"notes":"note"}'
 from unnest(array[1,7]) n,unnest(array['A','B']) cl,
 unnest(array['records','debts','appointments','queue_patients','xrays','expenses']) ent;
insert into public.sync_rows(user_id,entity,id,payload) values
 (test_id(1),'settings','app.config','{"value":{"centerName":"demo","private":true}}');
select check_access(not has_table_privilege('anon','public.member_sync_rows','SELECT'),'anon records');
select check_access(not has_function_privilege('anon','public.xray_access_v1()','execute'),'anon image RPC');
select check_access(not has_table_privilege('authenticated','public.sync_rows','select,insert,update,delete'),'raw grants');
select check_access(not has_table_privilege('authenticated','app_private.tenant_members','update'),'membership grants');
set local role authenticated;
select test_actor(1);
select check_access((select count(*)=13 and bool_and(user_id=test_id(1)) from member_sync_rows),'owner reads own center only');
select check_access((xray_access_v1()->>'write')::boolean,'owner uploads');
select test_actor(2);
select check_access((select count(*)=13 and bool_and(user_id=test_id(1)) from member_sync_rows),'admin only within owner');
select check_access(xray_access_v1()->>'tenant_id'=test_id(1)::text,'admin images scoped by tenant');
select test_actor(3);
select check_access((select count(*)=4 and bool_and(user_id=test_id(1) and (clinic_id='A' or entity='settings')) from member_sync_rows),'clinical scope');
select check_access((select payload ? 'diagnosis' and not payload ? 'amount' from member_sync_rows where entity='records'),'clinical projection');
select check_access((select not (payload->'value') ? 'private' from member_sync_rows where entity='settings'),'no private settings');
select check_access(not (xray_access_v1()->>'read')::boolean,'clinic cannot list tenant images');
select check_access(app_private.can_write_row('appointments','new','A',null) is null,'authorized booking');
select check_access(app_private.can_write_row('appointments','new','B',null)='clinic_forbidden','other clinic');
select check_access(app_private.can_write_row('appointments','B-appointments','A',null)='clinic_forbidden','cannot move another booking');
select check_access(app_private.can_write_row('records','r','A',null)='clinic_forbidden','clinical read does not grant writes');
select test_actor(4);
select check_access((select payload ? 'amount' and not payload ? 'diagnosis' from member_sync_rows where entity='records'),'finance projection');
select check_access((select count(*)=6 and bool_and(user_id=test_id(1)) from member_sync_rows),'finance scope');
select test_actor(5);
select check_access((select count(*)=3 and bool_and(entity in ('settings','appointments','queue_patients')) from member_sync_rows),'booking-only clinic');
select test_actor(6);
select check_access((select payload ? 'amount' and payload ? 'diagnosis' from member_sync_rows where entity='records'),'both grants');
select check_access(renew_membership()->>'active'='true','device A renewed');
reset role;
update app_private.tenant_members set active=false,revoked_at=now() where user_id=test_id(6);
set local role authenticated;
select check_access(renew_membership()->>'error'='membership_revoked','remote revoke');
select check_access(not exists(select from member_sync_rows),'no reads after revoke');
select check_access(app_private.can_write_row('appointments','new','A',null)='clinic_forbidden','no writes after revoke');
select test_actor(7);
select check_access((select count(*)=12 and bool_and(user_id=test_id(7)) from member_sync_rows),'unrelated owner');
reset role;
update public.subscriptions set expires_at=now() where user_id=test_id(1);
set local role authenticated;
select test_actor(1);
select check_access((select count(*)=13 from member_sync_rows),'expired still reads');
select check_access(xray_access_v1() @> '{"read":true,"write":false}','expired owner images');
select test_actor(2);
select check_access(xray_access_v1() @> '{"read":true,"write":false}','expired admin images');
reset role;
update public.subscriptions set status='frozen' where user_id=test_id(1);
set local role authenticated;
select check_access(xray_access_v1() @> '{"read":false,"write":false}','frozen image access');
reset role;
update public.subscriptions set status='active',expires_at=null where user_id=test_id(1);
update auth.sessions set not_after=now() where user_id=test_id(2);
set local role authenticated;
select check_access(not (xray_access_v1()->>'read')::boolean,'device session revoked');
select test_actor(1);
select check_access((xray_access_v1()->>'write')::boolean,'renewed owner');
reset role;
