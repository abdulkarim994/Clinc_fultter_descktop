-- Task 4 pgTAP contract. Run after migrations 0120, 0143 and 0144 on staging:
--   supabase test db supabase/tests/booking_alerts.test.sql
begin;
select plan(26);

select has_table('app_private', 'booking_events', 'immutable booking event table exists');
select has_table('app_private', 'booking_receipts', 'per-recipient receipt table exists');
select has_table('app_private', 'booking_delivery_outbox', 'delivery outbox exists');
select has_table('app_private', 'push_installations', 'push installation table exists');
select has_index('app_private', 'booking_events', 'booking_events_tenant_id_entity_booking_id_revision_key',
  'event identity is unique per tenant/booking/revision');
select has_index('app_private', 'booking_delivery_outbox', 'booking_delivery_outbox_event_id_recipient_id_generation_key',
  'outbox retries are idempotent per generation');

select has_function('public', 'get_clinic_booking_inbox', array['text','integer'], 'clinic inbox RPC exists');
select has_function('public', 'get_booking_event_details', array['uuid'], 'event details RPC exists');
select has_function('public', 'mark_booking_event_read', array['uuid','bigint'], 'read receipt RPC exists');
select has_function('public', 'get_owner_booking_alerts', array['text','text[]'], 'owner status RPC exists');
select has_function('public', 'resend_booking_event', array['uuid'], 'resend RPC exists');
select has_function('public', 'register_push_installation', array['text','text','text'], 'registration RPC exists');
select has_function('public', 'unregister_push_installation', array['text'], 'unregistration RPC exists');
select has_function('public', 'claim_booking_push_outbox', array['integer','integer'], 'service claim RPC exists');
select has_function('public', 'complete_booking_push_outbox', array['uuid','uuid','text','text','text[]'], 'service complete RPC exists');

select ok((select relrowsecurity from pg_class where oid='app_private.booking_events'::regclass),
  'event table has RLS enabled');
select ok((select relrowsecurity from pg_class where oid='app_private.booking_receipts'::regclass),
  'receipt table has RLS enabled');
select ok((select relrowsecurity from pg_class where oid='app_private.booking_delivery_outbox'::regclass),
  'outbox table has RLS enabled');
select ok((select relrowsecurity from pg_class where oid='app_private.push_installations'::regclass),
  'installation table has RLS enabled');
select is(has_function_privilege('anon','public.get_clinic_booking_inbox(text,integer)','EXECUTE'),false,
  'anon cannot invoke inbox RPC');
select is(has_function_privilege('authenticated','public.claim_booking_push_outbox(integer,integer)','EXECUTE'),false,
  'authenticated cannot claim sender jobs');
select ok(has_function_privilege('service_role','public.claim_booking_push_outbox(integer,integer)','EXECUTE'),
  'service role can claim sender jobs');
select ok(has_function_privilege('service_role','public.complete_booking_push_outbox(uuid,uuid,text,text,text[])','EXECUTE'),
  'service role can complete sender jobs');

-- Signature helper is deliberately insensitive to sync metadata and automatic
-- queue maintenance, but sees a manually supplied estimate.
select is(app_private.booking_alert_signature('queue_patients',
  '{"patient_name":"A","_hlc":"1","_mod":1,"est_time":"10:00","est_manual":0}'::jsonb),
  app_private.booking_alert_signature('queue_patients',
  '{"patient_name":"A","_hlc":"2","_origin":"x","server_seq":4,"est_time":"11:00","est_manual":0}'::jsonb),
  'automatic queue estimates and sync metadata do not change signature');
select isnt(app_private.booking_alert_signature('queue_patients',
  '{"patient_name":"A","est_time":"10:00","est_manual":1}'::jsonb),
  app_private.booking_alert_signature('queue_patients',
  '{"patient_name":"A","est_time":"11:00","est_manual":1}'::jsonb),
  'manual estimate changes signature');

-- BOOKING_BEHAVIOR_BEGIN
select lives_ok($test$
do $behavior$
declare
  owner_id uuid:='da140000-0000-4000-8000-000000000001';
  reader_id uuid:='da140000-0000-4000-8000-000000000002';
  second_id uuid:='da140000-0000-4000-8000-000000000003';
  other_id uuid:='da140000-0000-4000-8000-000000000004';
  e1 app_private.booking_events; e2 app_private.booking_events; qe app_private.booking_events;
  result jsonb; claimed jsonb; first_job jsonb; unread_count bigint;
begin
  insert into auth.users(id,email) values(owner_id,'alert-owner@example.invalid'),
    (reader_id,'alert-reader@example.invalid'),(second_id,'alert-second@example.invalid'),
    (other_id,'alert-other@example.invalid');
  insert into app_private.tenant_members(user_id,tenant_id,role,label) values
    (reader_id,owner_id,'clinic','Reader One'),(second_id,owner_id,'clinic','Reader Two'),
    (other_id,'da140000-0000-4000-8000-000000000005','clinic','Other Tenant');
  insert into app_private.member_clinics(user_id,clinic_id) values
    (reader_id,'Alert A'),(reader_id,'Alert B'),(second_id,'Alert A'),(other_id,'Alert A');
  perform set_config('request.jwt.claims',jsonb_build_object('sub',owner_id,'role','authenticated')::text,true);
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted)
    values(owner_id,'appointments','alert-a1','Alert A',
      '{"id":"alert-a1","name":"Patient","clinic_id":"Alert A","date":"2026-12-08","time":"10:00","notes":"first","amount":999,"nested":{"payment":50}}',
      '0000000000001-0000-owner',false);
  select * into strict e1 from app_private.booking_events where tenant_id=owner_id and booking_id='alert-a1';
  if cardinality(e1.recipient_ids)<>2 or (select count(*) from app_private.booking_delivery_outbox where event_id=e1.event_id)<>2 then
    raise exception 'owner write must create one event and an attempt for each of two recipients'; end if;
  update public.sync_rows set payload=payload||'{"_hlc":"new","_mod":2,"_origin":"retry","server_seq":999}'::jsonb
    where user_id=owner_id and id='alert-a1';
  if (select count(*) from app_private.booking_events where tenant_id=owner_id)<>1 then
    raise exception 'internal fields produced an alert'; end if;
  -- Four kinds of synthetic/calendar rows never create events.
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted) values
    (owner_id,'appointments','rec-alert','Alert A','{"name":"derived"}','0000000000001-0000-owner',false),
    (owner_id,'appointments','pros-alert','Alert A','{"name":"derived"}','0000000000001-0000-owner',false),
    (owner_id,'appointments','source-alert','Alert A','{"_src":"rec"}','0000000000001-0000-owner',false),
    (owner_id,'appointments','break-alert','Alert A','{"isBreak":1}','0000000000001-0000-owner',false);
  if (select count(*) from app_private.booking_events where tenant_id=owner_id)<>1 then
    raise exception 'synthetic rows produced alerts'; end if;
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted)
    values(owner_id,'queue_patients','alert-q1','Alert A',
      '{"patient_name":"Patient","seq":1,"est_time":"10:00","est_manual":0}',
      '0000000000001-0000-owner',false);
  update public.sync_rows set payload=payload||'{"seq":7,"est_time":"11:00"}'::jsonb
    where user_id=owner_id and id='alert-q1';
  if (select count(*) from app_private.booking_events where tenant_id=owner_id)<>2 then
    raise exception 'queue renumber/automatic time produced an alert'; end if;
  update public.sync_rows set payload=payload||'{"est_time":"11:15","est_manual":1}'::jsonb
    where user_id=owner_id and id='alert-q1';
  if (select count(*) from app_private.booking_events where tenant_id=owner_id)<>3 then
    raise exception 'manual queue time must produce an alert'; end if;
  select * into qe from app_private.booking_events where tenant_id=owner_id and booking_id='alert-q1' order by event_seq desc limit 1;
  perform set_config('request.jwt.claim.sub',reader_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',reader_id,'role','authenticated')::text,true);
  update public.sync_rows set payload=payload||'{"notes":"clinic edit"}'::jsonb
    where user_id=owner_id and id='alert-a1';
  if (select count(*) from app_private.booking_events where tenant_id=owner_id)<>3 then
    raise exception 'clinic edit must not notify itself'; end if;
  perform public.get_clinic_booking_inbox(null,1);
  result:=public.get_booking_event_details(e1.event_id);
  if result->'booking' ? 'amount' or result->'booking'->'nested' ? 'payment' then
    raise exception 'booking details leaked financial fields to a clinic without finance permission'; end if;
  if exists(select 1 from app_private.booking_receipts where event_id=e1.event_id) then
    raise exception 'listing or details fetch acknowledged event'; end if;
  if public.mark_booking_event_read(e1.event_id,e1.revision+1)->>'error'<>'revision_mismatch' then
    raise exception 'incorrect event revision accepted'; end if;
  -- Clinic edit changes live row revision and clinic, but stays within its grants.
  update public.sync_rows set clinic_id='Alert B',payload=payload||'{"clinic_id":"Alert B"}'::jsonb
    where user_id=owner_id and id='alert-a1';
  perform set_config('request.jwt.claim.sub',second_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',second_id,'role','authenticated')::text,true);
  if public.get_booking_event_details(e1.event_id)->>'error'<>'event_unavailable'
     or public.mark_booking_event_read(e1.event_id,e1.revision)->>'error'<>'event_unavailable' then
    raise exception 'old event exposed a booking moved to an unassigned clinic'; end if;
  perform set_config('request.jwt.claim.sub',reader_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',reader_id,'role','authenticated')::text,true);
  result:=public.mark_booking_event_read(e1.event_id,e1.revision);
  if result->>'user_id' is distinct from reader_id::text then raise exception 'original event revision cannot be read after clinic edit'; end if;
  perform public.mark_booking_event_read(e1.event_id,e1.revision);
  if (select count(*) from app_private.booking_receipts where event_id=e1.event_id)<>1 then
    raise exception 'read receipt is not idempotent'; end if;
  -- New owner revision starts unread; reading the old event cannot affect it.
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',owner_id,'role','authenticated')::text,true);
  update public.sync_rows set clinic_id='Alert A',payload=payload||'{"clinic_id":"Alert A","notes":"second owner revision"}'::jsonb
    where user_id=owner_id and id='alert-a1';
  select * into e2 from app_private.booking_events where tenant_id=owner_id and booking_id='alert-a1' order by event_seq desc limit 1;
  if e1.event_id=e2.event_id or exists(select 1 from app_private.booking_receipts where event_id=e2.event_id) then
    raise exception 'new owner revision inherited receipt'; end if;
  if public.resend_booking_event(e2.event_id)->>'error'<>'resend_cooldown' then raise exception 'resend cooldown absent'; end if;
  update app_private.booking_delivery_outbox set created_at=now()-interval '61 seconds' where event_id=e2.event_id;
  if public.resend_booking_event(e2.event_id)->>'ok'<>'true' then raise exception 'unread resend failed'; end if;
  if (select count(*) from app_private.booking_delivery_outbox where event_id=e2.event_id and generation=1)<>2 then
    raise exception 'resend recipients duplicated or lost'; end if;
  perform set_config('request.jwt.claim.sub',other_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',other_id,'role','authenticated')::text,true);
  if public.get_booking_event_details(e2.event_id)->>'error'<>'event_unavailable' then raise exception 'cross tenant event leaked'; end if;
  if public.resend_booking_event(e2.event_id)->>'error'<>'forbidden_not_owner' then raise exception 'clinic may resend'; end if;
  perform set_config('request.jwt.claim.sub',reader_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',reader_id,'role','authenticated')::text,true);
  update app_private.tenant_members set active=false where user_id=reader_id;
  if public.get_booking_event_details(e2.event_id)->>'error'<>'event_unavailable' then raise exception 'revoked account reads details'; end if;
  update app_private.tenant_members set active=true where user_id=reader_id;
  perform public.mark_booking_event_read(e2.event_id,e2.revision);
  perform public.register_push_installation('booking-test-device','booking-test-token','android');
  if (select user_id from app_private.push_installations where installation_id='booking-test-device')<>reader_id then
    raise exception 'installation not bound to session'; end if;
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claims',jsonb_build_object('sub',owner_id,'role','authenticated')::text,true);
  if public.resend_booking_event(e2.event_id)->>'error'<>'already_read' then raise exception 'read event was resent'; end if;
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  claimed:=public.claim_booking_push_outbox(50,120);
  if jsonb_array_length(claimed->'jobs')<>1 then raise exception 'claim must include only active unread events with tokens: %',claimed; end if;
  first_job:=claimed->'jobs'->0;
  if first_job->>'event_id'<>qe.event_id::text or first_job::text like '%Patient%' then raise exception 'push payload scope/privacy broken'; end if;
  if public.complete_booking_push_outbox((first_job->>'outbox_id')::uuid,gen_random_uuid(),'sent')->>'error'<>'stale_lease' then
    raise exception 'wrong sender lease accepted'; end if;
  result:=public.complete_booking_push_outbox((first_job->>'outbox_id')::uuid,(first_job->>'lease_token')::uuid,'sent',null,array['booking-test-token']);
  if result->>'ok'<>'true' or exists(select 1 from app_private.push_installations where token='booking-test-token') then
    raise exception 'sender completion or invalid token cleanup failed'; end if;
  if exists(select 1 from app_private.booking_receipts where event_id=qe.event_id) then raise exception 'FCM acceptance acknowledged event'; end if;
end;
$behavior$;
$test$, 'owner event, synthetic filtering, scoped receipt, resend and sender lifecycle');
-- BOOKING_BEHAVIOR_END

select * from finish();
rollback;
