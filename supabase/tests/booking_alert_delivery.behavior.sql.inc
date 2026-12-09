-- Regression tests after migrations 0144 and 0145. All fixtures roll back.
-- Runs in PostgreSQL (as a database test administrator) or the local WASM runner.
begin;
create function pg_temp.assert_booking_delivery(p_condition boolean,p_message text)
returns void language plpgsql as $$
begin
  if p_condition is distinct from true then raise exception '%',p_message; end if;
end;
$$;
create temp table delivery_test_ids as
select gen_random_uuid() owner_id,gen_random_uuid() reader_id,
  gen_random_uuid() second_id,gen_random_uuid() outsider_id;

do $$
declare ids delivery_test_ids;
begin
  select * into ids from delivery_test_ids;
  insert into auth.users(id,email) values
    (ids.owner_id,'delivery-owner@example.invalid'),
    (ids.reader_id,'delivery-clinic@example.invalid'),
    (ids.second_id,'delivery-second@example.invalid'),
    (ids.outsider_id,'delivery-outsider@example.invalid');
  insert into app_private.tenant_members(user_id,tenant_id,role,label) values
    (ids.reader_id,ids.owner_id,'clinic','Delivery Reader'),
    (ids.second_id,ids.owner_id,'clinic','Delivery Reader Two');
  insert into app_private.member_clinics(user_id,clinic_id) values
    (ids.reader_id,'Delivery Clinic'),(ids.second_id,'Delivery Clinic');
  perform set_config('request.jwt.claim.sub',ids.owner_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.owner_id,'role','authenticated')::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);
end;
$$;

do $$
begin
  perform pg_temp.assert_booking_delivery(
    not has_table_privilege('authenticated','app_private.booking_alert_preferences','SELECT,INSERT,UPDATE,DELETE'),
    'preferences must not expose a direct authenticated table surface');
  perform pg_temp.assert_booking_delivery(
    not has_function_privilege('anon','public.get_booking_alert_preferences()','EXECUTE')
      and not has_function_privilege('anon','public.set_booking_alert_auto_send(boolean)','EXECUTE')
      and not has_function_privilege('anon','public.mark_booking_push_received(uuid,uuid)','EXECUTE')
      and not has_function_privilege('anon','public.mark_booking_push_received_batch(uuid[])','EXECUTE'),
    'anonymous users must not execute preferences or receipt RPCs');
  perform pg_temp.assert_booking_delivery(
    has_function_privilege('authenticated','public.mark_booking_push_received_batch(uuid[])','EXECUTE')
      and not has_function_privilege('authenticated','public.claim_booking_push_outbox(integer,integer)','EXECUTE')
      and has_function_privilege('service_role','public.claim_booking_push_outbox(integer,integer)','EXECUTE'),
    'receipt and sender RPC grants must stay separated');
end;
$$;
select 'private storage and RPC grants' check_name;

do $$
declare ids delivery_test_ids; e app_private.booking_events; result jsonb;
begin
  select * into ids from delivery_test_ids;
  perform pg_temp.assert_booking_delivery(public.get_booking_alert_preferences()->>'auto_send'='true',
    'automatic delivery must default to enabled');
  perform public.set_booking_alert_auto_send(false);
  perform pg_temp.assert_booking_delivery(public.get_booking_alert_preferences()->>'auto_send'='false',
    'owner preference did not persist');
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted)
    values(ids.owner_id,'appointments','delivery-disabled','Delivery Clinic',
      '{"booking_kind":"review","status":"scheduled"}', '0000000000001-0000-owner',false);
  select * into strict e from app_private.booking_events
    where tenant_id=ids.owner_id and booking_id='delivery-disabled';
  result:=app_private.booking_event_json(e);
  perform pg_temp.assert_booking_delivery(e.booking_kind='review' and e.booking_status='scheduled'
    and not e.auto_send and cardinality(e.recipient_ids)=2,'event metadata or recipient snapshot wrong');
  perform pg_temp.assert_booking_delivery(result->>'delivery_state'='disabled'
    and result->>'received_at' is null
    and not exists(select 1 from app_private.booking_delivery_outbox where event_id=e.event_id),
    'disabled auto-send was reported as no_token or created a sender job');
  result:=public.resend_booking_event(e.event_id);
  perform pg_temp.assert_booking_delivery(result->>'ok'='true' and result->>'attempts_added'='2',
    'manual resend must work even with auto-send disabled');
  perform pg_temp.assert_booking_delivery(app_private.booking_event_json(e)->>'delivery_state'='pending',
    'manual resend must replace disabled state with the actual delivery state');
  perform pg_temp.assert_booking_delivery(public.resend_booking_event(e.event_id)->>'error'='resend_cooldown',
    'manual resend cooldown missing');
end;
$$;
select 'owner preference, metadata, disabled fallback and manual resend' check_name;

do $$
declare ids delivery_test_ids;
begin
  select * into ids from delivery_test_ids;
  perform set_config('request.jwt.claim.sub',ids.reader_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.reader_id,'role','authenticated')::text,true);
  perform pg_temp.assert_booking_delivery(public.get_booking_alert_preferences()->>'error'='forbidden_not_owner'
    and public.set_booking_alert_auto_send(true)->>'error'='forbidden_not_owner',
    'clinic account may not read or change owner preference');
  perform set_config('request.jwt.claim.sub','',true);
  perform set_config('request.jwt.claims','{}',true);
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received_batch('{}')->>'error'='not_authenticated',
    'receipt batch accepted an anonymous caller');
  perform set_config('request.jwt.claim.sub',ids.owner_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.owner_id,'role','authenticated')::text,true);
  perform pg_temp.assert_booking_delivery(public.get_booking_alert_preferences()->>'auto_send'='false',
    'clinic attempt changed owner preference');
  perform public.set_booking_alert_auto_send(true);
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted)
    values(ids.owner_id,'queue_patients','delivery-queue','Delivery Clinic',
      '{"status":"review","state":"waiting"}', '0000000000001-0000-owner',false);
  perform pg_temp.assert_booking_delivery(exists(select 1 from app_private.booking_events
    where tenant_id=ids.owner_id and booking_id='delivery-queue' and booking_kind='review'
      and booking_status='waiting' and auto_send),'queue review metadata missing');
end;
$$;
select 'membership restriction and queue review metadata' check_name;

do $$
declare ids delivery_test_ids; e app_private.booking_events; delivery_id uuid; result jsonb;
begin
  select * into ids from delivery_test_ids;
  select * into strict e from app_private.booking_events
    where tenant_id=ids.owner_id and booking_id='delivery-queue';
  select outbox_id into strict delivery_id from app_private.booking_delivery_outbox
    where event_id=e.event_id and recipient_id=ids.reader_id;
  perform set_config('request.jwt.claim.sub',ids.reader_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.reader_id,'role','authenticated')::text,true);
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received(e.event_id,delivery_id)->>'received'='false',
    'a pending sender job may not be acknowledged as received');
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received_batch(array[e.event_id])->'received_event_ids'='[]'::jsonb,
    'batch receipt accepted a pending sender job');
  update app_private.booking_delivery_outbox set state='sent' where event_id=e.event_id;
  perform pg_temp.assert_booking_delivery(app_private.booking_event_json(e)->>'delivery_state'='sent'
    and not exists(select 1 from app_private.booking_receipts where event_id=e.event_id),
    'FCM acceptance must neither become received nor read automatically');
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received(e.event_id,gen_random_uuid())->>'received'='false',
    'wrong delivery ID accepted');
  result:=public.mark_booking_push_received(e.event_id,delivery_id);
  perform pg_temp.assert_booking_delivery(result->>'received'='true'
    and app_private.booking_event_json(e)->>'delivery_state'='received'
    and not exists(select 1 from app_private.booking_receipts where event_id=e.event_id),
    'app receipt must be distinct from read receipt');
end;
$$;
select 'pending, sent and app-received are distinct states' check_name;

do $$
declare ids delivery_test_ids; e app_private.booking_events; expected jsonb; result jsonb;
begin
  select * into ids from delivery_test_ids;
  select * into strict e from app_private.booking_events
    where tenant_id=ids.owner_id and booking_id='delivery-queue';
  expected:=jsonb_build_array(e.event_id::text);
  result:=public.mark_booking_push_received_batch(array[e.event_id,e.event_id]);
  perform pg_temp.assert_booking_delivery(result->'received_event_ids'=expected,
    'batch must return an already confirmed event exactly once');
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received_batch(array[e.event_id])->'received_event_ids'=expected,
    'receipt batch retry is not idempotent');
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received_batch(null)->'received_event_ids'='[]'::jsonb,
    'empty receipt batch should be empty');
  result:=public.mark_booking_push_received_batch(array(select gen_random_uuid() from generate_series(1,101)));
  perform pg_temp.assert_booking_delivery(result->>'error'='too_many_events' and result->>'max_events'='100',
    'receipt batch must reject requests above 100 IDs');
  perform set_config('request.jwt.claim.sub',ids.outsider_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.outsider_id,'role','authenticated')::text,true);
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received(e.event_id)->>'error'='event_unavailable'
    and public.mark_booking_push_received_batch(array[e.event_id])->'received_event_ids'='[]'::jsonb,
    'another tenant obtained a delivery receipt');
  perform set_config('request.jwt.claim.sub',ids.reader_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.reader_id,'role','authenticated')::text,true);
  update app_private.tenant_members set active=false where user_id=ids.reader_id;
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received(e.event_id)->>'error'='event_unavailable'
    and public.mark_booking_push_received_batch(array[e.event_id])->'received_event_ids'='[]'::jsonb,
    'revoked member obtained a delivery receipt');
  update app_private.tenant_members set active=true where user_id=ids.reader_id;
end;
$$;
select 'idempotent bounded batch and tenant/revocation scope' check_name;

do $$
declare ids delivery_test_ids; e app_private.booking_events; result jsonb; old_delivery_id uuid;
begin
  select * into ids from delivery_test_ids;
  select * into strict e from app_private.booking_events
    where tenant_id=ids.owner_id and booking_id='delivery-queue';
  perform set_config('request.jwt.claim.sub',ids.owner_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.owner_id,'role','authenticated')::text,true);
  update app_private.booking_delivery_outbox set created_at=now()-interval '61 seconds'
    where event_id=e.event_id;
  perform pg_temp.assert_booking_delivery(public.resend_booking_event(e.event_id)->>'ok'='true','resend failed');
  result:=app_private.booking_event_json(e);
  perform pg_temp.assert_booking_delivery(result->>'delivery_state'='pending' and result->>'received_at' is null,
    'an older received generation overrode the newest pending resend');
  perform set_config('request.jwt.claim.sub',ids.reader_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.reader_id,'role','authenticated')::text,true);
  select outbox_id into strict old_delivery_id from app_private.booking_delivery_outbox
    where event_id=e.event_id and recipient_id=ids.reader_id and generation=0;
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received(e.event_id)->>'received'='false'
    and public.mark_booking_push_received(e.event_id,old_delivery_id)->>'received'='false'
    and public.mark_booking_push_received_batch(array[e.event_id])->'received_event_ids'='[]'::jsonb,
    'an old confirmation was applied to a new unsent generation');
  update app_private.booking_delivery_outbox set state='sent'
    where event_id=e.event_id and generation=1;
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received_batch(array[e.event_id])->'received_event_ids'=jsonb_build_array(e.event_id::text),
    'batch did not return a newly acknowledged latest generation');
  perform pg_temp.assert_booking_delivery(app_private.booking_event_json(e)->>'delivery_state'='received',
    'latest received resend not exposed to owner');
  perform public.mark_booking_event_read(e.event_id,e.revision);
  perform pg_temp.assert_booking_delivery(jsonb_array_length(app_private.booking_event_json(e)->'read_by')=1,
    'reading details did not record a read receipt');
  perform set_config('request.jwt.claim.sub',ids.owner_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.owner_id,'role','authenticated')::text,true);
  perform pg_temp.assert_booking_delivery(public.resend_booking_event(e.event_id)->>'error'='already_read',
    'read event allowed another resend');
end;
$$;
select 'resend generations and explicit read receipt' check_name;

do $$
declare ids delivery_test_ids; e app_private.booking_events; invalidations jsonb;
begin
  select * into ids from delivery_test_ids;
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted)
    values(ids.owner_id,'appointments','delivery-without-readers','Unassigned Delivery Clinic',
      '{"booking_kind":"private-patient-text","status":"private-patient-text"}', '0000000000001-0000-owner',false);
  select * into strict e from app_private.booking_events
    where tenant_id=ids.owner_id and booking_id='delivery-without-readers';
  perform pg_temp.assert_booking_delivery(e.booking_kind='new' and e.booking_status='scheduled'
    and cardinality(e.recipient_ids)=0
    and app_private.booking_event_json(e)->>'delivery_state'='no_token',
    'unknown metadata must be sanitized and no recipient must report no_token');
  perform pg_temp.assert_booking_delivery(exists(select 1 from pg_policies
    where schemaname='realtime' and tablename='messages' and policyname='booking_alert_owner_broadcast_read'
      and roles=array['authenticated']::name[] and cmd='SELECT'),
    'owner Realtime read policy missing');
  perform pg_temp.assert_booking_delivery(not has_function_privilege('authenticated',
    'app_private.broadcast_booking_owner_change(uuid)','EXECUTE'),
    'client may not send owner invalidations through private helper');
end;
$$;
select 'safe metadata fallback and private invalidation authorization' check_name;

do $$
declare ids delivery_test_ids; e app_private.booking_events; result jsonb;
begin
  select * into ids from delivery_test_ids;
  select * into strict e from app_private.booking_events
    where tenant_id=ids.owner_id and booking_id='delivery-disabled';
  perform set_config('request.jwt.claim.sub',ids.reader_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.reader_id,'role','authenticated')::text,true);
  update public.sync_rows set clinic_id='Unassigned Delivery Clinic'
    where user_id=ids.owner_id and entity=e.entity and id=e.booking_id;
  perform pg_temp.assert_booking_delivery(public.mark_booking_push_received(e.event_id)->>'error'='event_unavailable'
    and public.mark_booking_push_received_batch(array[e.event_id])->'received_event_ids'='[]'::jsonb,
    'moved booking still exposed an old-scope delivery acknowledgement');
end;
$$;
select 'current booking clinic scope rechecked for receipts' check_name;

do $$
declare ids delivery_test_ids; e app_private.booking_events; result jsonb; job jsonb;
begin
  select * into ids from delivery_test_ids;
  perform public.register_push_installation('delivery-behavior-installation','test-token-not-a-real-fcm-token','android');
  perform set_config('request.jwt.claim.sub',ids.owner_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',ids.owner_id,'role','authenticated')::text,true);
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted)
    values(ids.owner_id,'appointments','delivery-sender','Delivery Clinic',
      '{"booking_kind":"review","status":"cancelled","name":"private-patient-name","phone":"private-patient-phone","notes":"private-patient-notes"}',
      '0000000000001-0000-owner',false);
  select * into strict e from app_private.booking_events
    where tenant_id=ids.owner_id and booking_id='delivery-sender';
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  result:=public.claim_booking_push_outbox(50,120);
  perform pg_temp.assert_booking_delivery(jsonb_array_length(result->'jobs')=1,
    'sender claim must include only one active recipient with a token');
  job:=result->'jobs'->0;
  perform pg_temp.assert_booking_delivery(job->>'event_id'=e.event_id::text
    and job->>'booking_kind'='review' and job->>'booking_status'='cancelled'
    and job->>'entity'='appointments' and job::text not like '%private-patient-%',
    'sender must receive safe classification/status and exclude patient data');
  result:=public.complete_booking_push_outbox((job->>'outbox_id')::uuid,(job->>'lease_token')::uuid,'sent');
  perform pg_temp.assert_booking_delivery(result->>'ok'='true'
    and app_private.booking_event_json(e)->>'delivery_state'='sent'
    and app_private.booking_event_json(e)->>'received_at' is null,
    'sender completion must record acceptance without inventing an app receipt');
end;
$$;
select 'sender uses sanitized classification and never fabricates receipt' check_name;
rollback;
