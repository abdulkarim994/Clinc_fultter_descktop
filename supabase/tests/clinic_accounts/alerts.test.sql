-- Alert rules, receipts and cancellation. Runs through apply_changes, the same
-- path the app uses. Rolls back. Users come from seed.sql (all synthetic):
-- 1 owner; 2,3,5 clinic C03; 4 C03+C04; 6 admin; 7 revoked; 12 other tenant.
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
begin;
delete from app_private.booking_events;
create temp table t_log(n serial, name text);
create function pg_temp.ok(c boolean, name text) returns void language plpgsql as $$
begin if c is not true then raise exception 'FAILED: %', name; end if;
  insert into t_log(name) values(name); raise notice 'ok   %', name; end $$;
create function pg_temp.today(d int default 0) returns text language sql as
  $$ select to_char((now() at time zone 'Africa/Tripoli') + make_interval(days=>d),'YYYY-MM-DD') $$;
create temp sequence hlc start 1000000;
create temp sequence opn;
create function pg_temp.put(e text, i text, p jsonb, act text default 'upsert', op text default null, h text default null) returns jsonb language plpgsql as $$
declare r jsonb; begin
  r := public.apply_changes(jsonb_build_array(jsonb_build_object('op_id',coalesce(op,'t'||nextval('opn')),
    'entity',e,'id',i,'action',act,'hlc',coalesce(h,lpad(nextval('hlc')::text,15,'0')||':0000:dev'),'row',p||jsonb_build_object('id',i))));
  return r; end $$;
create function pg_temp.bk(d text, st text default 'pending', c text default 'C03') returns jsonb language sql as
  $$ select jsonb_build_object('patient_name','Test Person','service','Root canal','date',d,'time','18:00','clinic',c,'clinic_id',c,'status',st,'phone','0910000000') $$;
create function pg_temp.q(d text, st text default 'waiting') returns jsonb language sql as
  $$ select jsonb_build_object('patient_name','Queue Person','notes','Filling','date',d,'est_time','10:15','clinic','C03','clinic_id','C03','status','new','state',st,'period','morning') $$;
create function pg_temp.kinds(i text) returns text language sql as
  $$ select coalesce(string_agg(notify_kind,',' order by event_seq),'') from app_private.booking_events where booking_id=i $$;

select t_as(1) \g /dev/null
do $$ declare r jsonb; n bigint; begin
  -- additions
  n := (select count(*) from net.calls);
  perform pg_temp.put('appointments','b1',pg_temp.bk(pg_temp.today()),op=>'op-b1',h=>'000000000900001:0000:dev');
  perform pg_temp.ok(pg_temp.kinds('b1')='created','new booking today alerts once');
  perform pg_temp.ok((select count(*) from net.calls)=n+1,'the sender is called at once');
  perform pg_temp.ok((select array_agg(user_id order by user_id) from app_private.booking_event_recipients r join app_private.booking_events e using(event_id) where booking_id='b1')
    = array[t_uid(2),t_uid(3),t_uid(4),t_uid(5)],'only active accounts of that clinic receive it');
  perform pg_temp.put('appointments','b1',pg_temp.bk(pg_temp.today()),op=>'op-b1',h=>'000000000900001:0000:dev');
  perform pg_temp.put('appointments','b1',pg_temp.bk(pg_temp.today()),op=>'op-b1-again',h=>'000000000900001:0000:dev');
  perform pg_temp.put('appointments','b1',pg_temp.bk(pg_temp.today()));
  perform pg_temp.ok(pg_temp.kinds('b1')='created','retry and re-sync do not repeat it');
  perform pg_temp.put('appointments','b2',pg_temp.bk(pg_temp.today(9),'upcoming'));
  perform pg_temp.ok(pg_temp.kinds('b2')='created','new future booking alerts');
  -- edits and list moves
  perform pg_temp.put('appointments','b2',pg_temp.bk(pg_temp.today(),'scheduled'));
  perform pg_temp.put('appointments','b2',pg_temp.bk(pg_temp.today(),'arrived')||'{"time":"19:30","notes":"x"}');
  perform pg_temp.put('appointments','b2',pg_temp.bk(pg_temp.today(),'pending','C04'));
  perform pg_temp.put('appointments','b2',pg_temp.bk(pg_temp.today(),'pending'));
  perform pg_temp.ok(pg_temp.kinds('b2')='created','upcoming to today, time, notes, status and clinic edits are silent');
  -- archive
  perform pg_temp.put('appointments','b2',pg_temp.bk(pg_temp.today(),'completed')||jsonb_build_object('archivedOn',pg_temp.today()));
  perform pg_temp.put('appointments','b2',pg_temp.bk(pg_temp.today(),'pending')||'{"archivedOn":""}');
  perform pg_temp.put('appointments','b2',pg_temp.bk(pg_temp.today(),'no_show')||jsonb_build_object('archivedOn',pg_temp.today()));
  perform pg_temp.put('appointments','b2','{}','delete');
  perform pg_temp.ok(pg_temp.kinds('b2')='created','archive, undo archive and archive clean-up are silent');
  perform pg_temp.put('appointments','old1',pg_temp.bk(pg_temp.today(-1)));
  perform pg_temp.put('appointments','old1','{}','delete');
  perform pg_temp.put('appointments','done1',pg_temp.bk(pg_temp.today(),'completed'));
  perform pg_temp.put('appointments','rec-9',pg_temp.bk(pg_temp.today()));
  perform pg_temp.put('appointments','brk',pg_temp.bk(pg_temp.today())||'{"isBreak":1}');
  perform pg_temp.ok(pg_temp.kinds('old1')||pg_temp.kinds('done1')||pg_temp.kinds('rec-9')||pg_temp.kinds('brk')='','past, finished, record-derived and break rows are silent');
  -- cancellation by status
  perform pg_temp.put('appointments','b1',pg_temp.bk(pg_temp.today(),'cancelled')||jsonb_build_object('archivedOn',pg_temp.today()),op=>'op-c1');
  perform pg_temp.ok(pg_temp.kinds('b1')='created,cancelled','cancelling alerts once');
  perform pg_temp.put('appointments','b1',pg_temp.bk(pg_temp.today(),'cancelled'),op=>'op-c1');
  perform pg_temp.put('appointments','b1',pg_temp.bk(pg_temp.today(),'cancelled')||'{"notes":"late"}');
  perform pg_temp.put('appointments','b1','{}','delete');
  perform pg_temp.ok(pg_temp.kinds('b1')='created,cancelled','re-sent cancel, edit after cancel and its clean-up are silent');
  -- cancellation by delete; the delete carries no booking fields
  perform pg_temp.put('appointments','b3',pg_temp.bk(pg_temp.today(2)));
  perform pg_temp.put('appointments','b3','{}','delete');
  perform pg_temp.put('appointments','b3','{}','delete');
  perform pg_temp.ok(pg_temp.kinds('b3')='created,cancelled','deleting an open booking is one cancellation');
  perform pg_temp.ok((select snapshot->>'patient_name'='Test Person' and clinic_id='C03' from app_private.booking_events where booking_id='b3' and notify_kind='cancelled'),'its alert keeps the name and clinic');
  perform pg_temp.put('appointments','b3',pg_temp.bk(pg_temp.today(2)));
  perform pg_temp.ok(pg_temp.kinds('b3')='created,cancelled,created','a booking restored after its cancellation is announced again');
  -- queue
  perform pg_temp.put('queue_patients','q1',pg_temp.q(pg_temp.today()));
  perform pg_temp.put('queue_patients','q1',pg_temp.q(pg_temp.today())||'{"seq":4,"est_time":"11:00"}');
  perform pg_temp.put('queue_patients','q1',pg_temp.q(pg_temp.today(),'done'));
  perform pg_temp.put('queue_patients','q1',pg_temp.q(pg_temp.today()));
  perform pg_temp.put('queue_patients','q1',pg_temp.q(pg_temp.today(),'done'));
  perform pg_temp.put('queue_patients','q1','{}','delete');
  perform pg_temp.ok(pg_temp.kinds('q1')='created','queue: renumber, enter, restore, delete from archive are silent');
  perform pg_temp.put('queue_patients','q2',pg_temp.q(pg_temp.today()));
  perform pg_temp.put('queue_patients','q2','{}','delete');
  perform pg_temp.ok(pg_temp.kinds('q2')='created,cancelled','queue: cancel button is one cancellation');
end $$;

-- a clinic account's own booking is not announced to itself
select t_as(2) \g /dev/null
select pg_temp.put('appointments','m1',pg_temp.bk(pg_temp.today())) \g /dev/null
do $$ begin
  perform pg_temp.ok(exists(select 1 from sync_rows where id='m1'),'a clinic account can add a booking');
  perform pg_temp.ok(pg_temp.kinds('m1')='','and is not alerted about it');
end $$;

-- installations: 2 = new app, 3 = installed app (three arguments), 4 = new app, then signed out
set local role authenticated;
select t_as(2) \g /dev/null
select public.register_push_installation(p_installation_id=>'i2',p_token=>'tok2',p_platform=>'android',p_capabilities=>array['data_ack_v1','other']) \g /dev/null
select t_as(3) \g /dev/null
select public.register_push_installation(p_installation_id=>'i3',p_token=>'tok3',p_platform=>'android') \g /dev/null
select t_as(4) \g /dev/null
select public.register_push_installation(p_installation_id=>'i4',p_token=>'tok4',p_platform=>'android',p_capabilities=>array['data_ack_v1']) \g /dev/null
reset role;
delete from app_private.booking_events;
select t_as(1) \g /dev/null
select pg_temp.put('appointments','p1',pg_temp.bk(pg_temp.today())) \g /dev/null

create temp table jobs(j jsonb);
create function pg_temp.claim() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true); delete from jobs;
  insert into jobs select x from jsonb_array_elements(public.claim_booking_push_outbox(50,120)->'jobs') x; end $$;
create function pg_temp.sec(tok text) returns text language sql as $$ select i->>'ack_secret' from jobs, jsonb_array_elements(j->'installations') i where i->>'token'=tok $$;
create function pg_temp.did(tok text) returns uuid language sql as $$ select (j->>'outbox_id')::uuid from jobs, jsonb_array_elements(j->'installations') i where i->>'token'=tok $$;
create function pg_temp.done() returns void language sql as $$ select public.complete_booking_push_outbox((j->>'outbox_id')::uuid,(j->>'lease_token')::uuid,'sent') from jobs $$;
create function pg_temp.st(i text) returns text language sql as $$ select e->>'status' from jsonb_array_elements(public.get_owner_booking_alerts_v2('appointments',array[i])->'events') e $$;
-- the phone: no user session, publishable key only
create function pg_temp.ack(d uuid, s text) returns jsonb language plpgsql as $$ declare r jsonb; begin
  perform set_config('request.jwt.claims','{"role":"anon"}',true);
  set local role anon; r := public.ack_booking_push(d,s); reset role; return r; end $$;
grant all on all functions in schema pg_temp to public;

do $$ declare r jsonb; s2 text; d2 uuid; s4 text; d4 uuid; t0 timestamptz; begin
  perform pg_temp.claim(); s2:=pg_temp.sec('tok2'); d2:=pg_temp.did('tok2'); s4:=pg_temp.sec('tok4'); d4:=pg_temp.did('tok4');
  perform pg_temp.ok(length(s2)=64 and pg_temp.sec('tok3') is null and pg_temp.did('tok3') is not null,'secret only for apps that declare data_ack_v1; installed apps still get their job');
  perform pg_temp.ok((select capabilities from app_private.push_installations where installation_id='i2')=array['data_ack_v1'],'unknown capability names are dropped');
  perform pg_temp.ok(not exists(select 1 from app_private.booking_push_secrets where encode(secret_hash,'escape') like '%'||s2||'%'),'only a hash of the secret is stored');
  perform pg_temp.ok((select j->>'kind' from jobs limit 1)='booking_added','job says booking_added');
  perform pg_temp.done();
  perform t_as(1); perform pg_temp.ok(pg_temp.st('p1')='sent','accepted by Firebase is still one gray check');
  perform pg_temp.ok(pg_temp.ack(d2,'wrong')->>'error'='invalid_delivery' and pg_temp.ack(d4,s2)->>'error'='invalid_delivery','wrong secret or another delivery is refused');
  r := pg_temp.ack(d2,s2);
  perform pg_temp.ok((r->>'ok')::boolean and r->>'kind'='booking_added' and r->>'patient_name'='Test Person' and r->>'treatment'='Root canal'
    and r->>'time'='18:00' and r->>'date'=pg_temp.today() and r->>'booking_id'='p1' and r->>'clinic_id'='C03' and r->>'entity'='appointments','the phone gets name, treatment, date and time without a session');
  select delivered_at into t0 from app_private.booking_event_recipients where user_id=t_uid(2);
  perform pg_temp.ok(pg_temp.ack(d2,s2)=r and (select delivered_at from app_private.booking_event_recipients where user_id=t_uid(2))=t0,'a repeated confirmation changes nothing');
  perform pg_temp.ok((select count(*) from app_private.booking_event_recipients where delivered_at is not null)=1,'only that recipient is marked');
  perform t_as(1); perform pg_temp.ok(pg_temp.st('p1')='delivered','owner sees two gray checks');
  perform pg_temp.ok((select count(*) from realtime.messages where topic='owner-booking-alerts:'||t_uid(1)::text)>0,'owner is told live');
  perform t_as(2); perform public.mark_booking_event_read_v2((select event_id from app_private.booking_events where booking_id='p1'));
  perform t_as(1); perform pg_temp.ok(pg_temp.st('p1')='read','opening the alert turns it blue');
  -- cancellation is its own message
  perform pg_temp.put('appointments','p1',pg_temp.bk(pg_temp.today(),'cancelled'));
  perform pg_temp.ok(pg_temp.st('p1')='sent','the cancellation starts again at one check');
  perform pg_temp.claim();
  perform pg_temp.ok((select j->>'kind' from jobs limit 1)='booking_cancelled' and pg_temp.sec('tok2') is not null,'job says booking_cancelled');
  r := pg_temp.ack(pg_temp.did('tok2'),pg_temp.sec('tok2'));
  perform pg_temp.ok((r->>'ok')::boolean and r->>'kind'='booking_cancelled' and r->>'patient_name'='Test Person' and r->>'treatment'='Root canal' and r->>'time'='18:00','cancellation carries the same facts');
  perform t_as(1); perform pg_temp.ok(pg_temp.st('p1')='delivered','cancellation delivered on its own');
end $$;

-- add then cancel (by delete) before the phone fetched the addition
select pg_temp.put('appointments','p2',pg_temp.bk(pg_temp.today(1))) \g /dev/null
do $$ declare r jsonb; s text; d uuid; ev uuid; begin
  perform pg_temp.claim(); s:=pg_temp.sec('tok2'); d:=pg_temp.did('tok2'); perform pg_temp.done();
  perform t_as(1); perform pg_temp.put('appointments','p2','{}','delete');
  r := pg_temp.ack(d,s);
  perform pg_temp.ok(r->>'ok'='false' and r->>'error' in ('superseded','access_revoked') and not r ? 'patient_name','the late addition shows nothing');
  perform pg_temp.claim(); r := pg_temp.ack(pg_temp.did('tok2'),pg_temp.sec('tok2'));
  perform pg_temp.ok((r->>'ok')::boolean and r->>'kind'='booking_cancelled' and r->>'patient_name'='Test Person' and r->>'treatment'='Root canal','its cancellation still arrives in full after the row is gone');
  ev := (r->>'event_id')::uuid; perform t_as(2);
  r := public.get_booking_event_details(ev);
  perform pg_temp.ok(r#>>'{event,kind}'='booking_cancelled' and r#>>'{booking,status}'='cancelled' and r#>>'{booking,patient_name}'='Test Person','tapping it opens the cancelled booking');
  perform pg_temp.ok(exists(select 1 from jsonb_array_elements(public.get_clinic_booking_inbox_v2()->'events') e where e->>'kind'='booking_cancelled' and e#>>'{booking,id}'='p2'),'and it is listed in the inbox');
  perform pg_temp.ok((public.mark_booking_event_read_v2(ev)->>'ok')::boolean,'and can be marked read');
end $$;

-- an addition never sent is dropped when the booking is cancelled first
select t_as(1) \g /dev/null
select pg_temp.put('appointments','p3',pg_temp.bk(pg_temp.today(1))) \g /dev/null
select pg_temp.put('appointments','p3',pg_temp.bk(pg_temp.today(1),'cancelled')) \g /dev/null
do $$ begin perform pg_temp.claim();
  perform pg_temp.ok((select count(*)=3 and bool_and(j->>'kind'='booking_cancelled') from jobs),'only the cancellation is sent'); end $$;

-- access is checked when the phone answers, not when it was sent
select t_as(1) \g /dev/null
select pg_temp.put('appointments','p4',pg_temp.bk(pg_temp.today(1))) \g /dev/null
do $$ declare s text; d uuid; s4 text; d4 uuid; begin
  perform pg_temp.claim(); s:=pg_temp.sec('tok2'); d:=pg_temp.did('tok2'); s4:=pg_temp.sec('tok4'); d4:=pg_temp.did('tok4');
  delete from auth.sessions where user_id=t_uid(4);
  perform pg_temp.ok(pg_temp.ack(d4,s4)->>'error'='access_revoked','a phone signed out remotely gets no details');
  update app_private.member_clinics set clinic_id='C09' where user_id=t_uid(2);
  perform pg_temp.ok(pg_temp.ack(d,s)->>'error'='access_revoked','clinic taken away: no details');
  update app_private.member_clinics set clinic_id='C03' where user_id=t_uid(2);
  update app_private.tenant_members set active=false where user_id=t_uid(2);
  perform pg_temp.ok(pg_temp.ack(d,s)->>'error'='access_revoked','account disabled: no details');
  perform pg_temp.ok(not exists(select 1 from app_private.booking_event_recipients r join app_private.booking_events e using(event_id) where booking_id='p4' and delivered_at is not null),'and nothing is marked delivered');
  update app_private.tenant_members set active=true where user_id=t_uid(2);
  update app_private.booking_push_secrets set expires_at=now()-interval '1 second';
  perform pg_temp.ok(pg_temp.ack(d,s)->>'error'='invalid_delivery','an expired secret is refused');
end $$;

-- closed surface
do $$ declare f text; begin
  foreach f in array array['app_private.booking_alert_kind(text,sync_rows,sync_rows)','app_private.booking_event_booking(app_private.booking_events)','public.claim_booking_push_outbox(integer,integer)','app_private.member_rows_v1(uuid,text[],boolean,boolean)','app_private.member_scope_v1()'] loop
    perform pg_temp.ok(not has_function_privilege('anon',f,'execute') and not has_function_privilege('authenticated',f,'execute'),'closed to clients: '||f); end loop;
  perform pg_temp.ok(has_function_privilege('anon','public.ack_booking_push(uuid,text)','execute') and not has_function_privilege('anon','public.register_push_installation(text,text,text[],text)','execute'),'anon may only confirm a delivery');
  perform pg_temp.ok(not has_table_privilege('authenticated','app_private.booking_push_secrets','select'),'secrets table closed');
end $$;
select count(*)||' alert checks passed' from t_log;
rollback;
