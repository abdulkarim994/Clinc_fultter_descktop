-- (B) Booking alerts: which changes alert, device receipts, cancellation alerts.
-- Apply after (A) 20261231080000_clinic_member_read_speed.
--
-- Until now any change of a booking's signature (status, notes, archive, phone)
-- created an alert. From here an alert is created only when a booking is added
-- or cancelled; app_private.booking_alert_kind is the only place that decides.
-- The phone confirms arrival with a one-time secret, so two gray checks never
-- depend on Firebase accepting the message or on an open app session.
-- Installed app versions keep the calls and the message format they know.
-- Deploy the booking-push-sender function after this file, never before it.
-- Rollback: supabase/rollback/20261231081000_booking_alert_receipts.sql
set local lock_timeout = '3s';
set local statement_timeout = '60s';

do $guard$
declare r record; actual text;
begin
  if to_regprocedure('app_private.member_scope_v1()') is null then
    raise exception 'Apply 20261231080000_clinic_member_read_speed first';
  end if;
  for r in select * from (values
    ('app_private.booking_event_status_json(app_private.booking_events,uuid)','1293fab0849764b9f80584ae01fad3ac'),
    ('app_private.booking_event_json(app_private.booking_events,uuid)','eeb786bfb10690d55b7d026dbb101969'),
    ('clinic_rpc_v5.f1_get_booking_event_details(uuid)','7f8e09315131fa055432302807923cb4'),
    ('clinic_rpc_v5.f3_get_clinic_booking_inbox_v2(bigint,bigint,integer)','6f4252ba00c0e0b8db0afd08065f815b'),
    ('clinic_rpc_v5.f2_get_owner_booking_alerts_v2(text,text[])','4645cb51b66d9bd93153c4e777b23c1d'),
    ('app_private.booking_alert_capture()','211afbcbd62e61f559897f773cd3a225'),
    ('app_private.booking_event_access(app_private.booking_events,uuid)','c8741b89346327110220c47b63ca7550'),
    ('clinic_rpc_v5.f3_register_push_installation(text,text,text)','968d03c0a6001b09b1d3a3607f38bcf4'),
    ('public.claim_booking_push_outbox(integer,integer)','cb07d705b261ec961ebfeecf2dbbd907')
  ) t(sig, fp) loop
    select md5(regexp_replace(p.prosrc, '\s+', ' ', 'g')) into actual
      from pg_catalog.pg_proc p where p.oid = to_regprocedure(r.sig);
    if actual is distinct from r.fp then
      raise exception 'Definition drift in %: expected %, found %', r.sig, r.fp, coalesce(actual, 'missing');
    end if;
  end loop;
end $guard$;

-- What an installed app can do, and the sign-in it belongs to. Existing rows
-- keep '{}' (old visible notification) and no session.
alter table app_private.push_installations
  add column capabilities text[] not null default '{}',
  add column session_id uuid;

-- A deleted booking has no readable row any more; its alert still needs a name
-- and a time. Private table, returned only to a current member of that clinic.
alter table app_private.booking_events add column snapshot jsonb;

create table app_private.booking_push_secrets (
  secret_hash bytea primary key,
  outbox_id uuid not null references app_private.booking_delivery_outbox on delete cascade,
  installation_id text not null references app_private.push_installations on delete cascade,
  expires_at timestamptz not null
);
create index booking_push_secrets_outbox on app_private.booking_push_secrets(outbox_id);
create index booking_push_secrets_installation on app_private.booking_push_secrets(installation_id);
create index booking_push_secrets_expiry on app_private.booking_push_secrets(expires_at);
alter table app_private.booking_push_secrets enable row level security;
revoke all on app_private.booking_push_secrets from public, anon, authenticated;

-- THE alert rule. Returns 'created', 'cancelled' or null (no alert).
--   created    a booking for today or later appears, or comes back after its
--              cancellation was announced.
--   cancelled  an open booking for today or later gets status 'cancelled'
--              (appointments), or is deleted while still open (the queue's
--              cancel button and "delete appointment").
-- Everything else is null: edits, time or clinic changes, arrival, completion,
-- no-show, archive and its automatic clean-up, list moves, sync retries.
-- To alert on a time change as well, add that case here.
create function app_private.booking_alert_kind(p_op text, p_old public.sync_rows, p_new public.sync_rows)
returns text language plpgsql stable set search_path = '' as $fn$
declare
  today text := to_char(now() at time zone 'Africa/Tripoli', 'YYYY-MM-DD');
  was_open boolean := false; is_open boolean; was_cancelled boolean := false; is_cancelled boolean;
  day text; last_kind text;
begin
  is_cancelled := not p_new._deleted and p_new.entity = 'appointments'
    and coalesce(p_new.payload->>'status', '') = 'cancelled';
  is_open := not p_new._deleted and case p_new.entity
    when 'queue_patients' then coalesce(p_new.payload->>'state', 'waiting') <> 'done'
    else coalesce(p_new.payload->>'status', '') not in ('completed','cancelled','no_show') end;
  if p_op = 'UPDATE' then
    was_cancelled := not p_old._deleted and p_old.entity = 'appointments'
      and coalesce(p_old.payload->>'status', '') = 'cancelled';
    was_open := not p_old._deleted and case p_old.entity
      when 'queue_patients' then coalesce(p_old.payload->>'state', 'waiting') <> 'done'
      else coalesce(p_old.payload->>'status', '') not in ('completed','cancelled','no_show') end;
  end if;
  -- Nothing opened or closed: the common case, no further reads.
  if was_open = is_open then return null; end if;

  -- A delete may arrive without the booking's fields: use the stored ones.
  day := left(coalesce(case when is_open then p_new.payload->>'date' else p_old.payload->>'date' end, ''), 10);
  if day <> '' and day < today then return null; end if;

  if is_open then
    if p_op = 'UPDATE' and not p_old._deleted and not was_cancelled then return null; end if;
    select e.notify_kind into last_kind from app_private.booking_events e
     where e.tenant_id = p_new.user_id and e.entity = p_new.entity and e.booking_id = p_new.id
     order by e.event_seq desc limit 1;
    if last_kind = 'cancelled' then return 'created'; end if;
    -- Seen before and never cancelled (a replayed or restored row), or a
    -- status that was never announced: silent.
    if last_kind is not null or was_cancelled then return null; end if;
    return 'created';
  end if;
  if p_new._deleted or is_cancelled then return 'cancelled'; end if;
  return null;
end $fn$;

-- The four facts an alert shows, as text, never null.
create function app_private.booking_alert_facts(p_entity text, p jsonb)
returns jsonb language sql immutable set search_path = '' as $fn$
  select jsonb_build_object(
    'patient_name', left(coalesce(nullif(btrim(p->>'patient_name'),''), nullif(btrim(p->>'name'),''), ''), 300),
    'treatment', left(coalesce(nullif(btrim(p->>'service'),''), nullif(btrim(p->>'treatment'),''),
      -- the queue has no treatment field; the center writes it in the note
      case when p_entity = 'queue_patients' then nullif(btrim(p->>'notes'),'') end, ''), 300),
    'date', left(coalesce(p->>'date', ''), 10),
    'time', left(coalesce(nullif(btrim(p->>'time'),''),
      case when p_entity = 'queue_patients' then nullif(btrim(p->>'est_time'),'') end, ''), 16))
$fn$;

create function app_private.booking_public_kind(p_notify_kind text)
returns text language sql immutable set search_path = '' as $fn$
  select case p_notify_kind when 'created' then 'booking_added'
    when 'cancelled' then 'booking_cancelled' else 'booking_updated' end
$fn$;

create or replace function app_private.booking_alert_capture()
returns trigger language plpgsql security definer set search_path = '' as $fn$
declare
  src public.sync_rows; kind text; clinic text;
  recipients uuid[]; eid uuid; seq bigint; send_automatically boolean;
  booking_kind_value text; booking_status_value text; u uuid;
begin
  if new.entity not in ('appointments','queue_patients') or auth.uid() is null
     or auth.uid() is distinct from new.user_id
     or exists(select 1 from app_private.tenant_members where user_id=auth.uid() and tenant_id=new.user_id)
     or new.id like 'rec-%' or new.id like 'pros-%' then
    return new;
  end if;
  if tg_op = 'UPDATE' then kind := app_private.booking_alert_kind(tg_op, old, new);
  else kind := app_private.booking_alert_kind(tg_op, null, new); end if;
  if kind is null then return new; end if;

  -- A cancellation belongs to the clinic that had the booking.
  if kind = 'cancelled' and tg_op = 'UPDATE' then src := old; else src := new; end if;
  clinic := nullif(src.clinic_id, '');
  if clinic is null or coalesce(src.payload->>'_src','') in ('rec','pros')
     or coalesce(src.payload->>'isBreak','0') not in ('0','false','')
     or coalesce(src.payload->>'is_break','false') not in ('0','false','') then
    return new;
  end if;

  select coalesce(array_agg(m.user_id order by m.user_id),'{}'::uuid[]) into recipients
    from app_private.tenant_members m
    join app_private.member_clinics c on c.user_id=m.user_id and c.clinic_id=clinic
   where m.tenant_id=new.user_id and m.role='clinic' and m.active and m.revoked_at is null;
  select p.auto_send into send_automatically
    from app_private.booking_alert_preferences p where p.tenant_id=new.user_id;
  send_automatically := coalesce(send_automatically,true);

  booking_kind_value := case
    when new.entity='queue_patients' and coalesce(src.payload->>'status','new')='review' then 'review'
    when new.entity='appointments' and lower(coalesce(src.payload->>'booking_kind',src.payload->>'followUp',
         src.payload->>'follow_up',src.payload->>'type','')) in ('1','true','review','follow_up') then 'review'
    else 'new' end;
  booking_status_value := case when kind = 'cancelled' then 'cancelled'
    when new.entity='queue_patients' then 'waiting'
    else case coalesce(new.payload->>'status','scheduled')
      when 'pending' then 'pending' when 'upcoming' then 'upcoming' else 'scheduled' end end;

  insert into app_private.booking_events(tenant_id,entity,booking_id,clinic_id,revision,recipient_ids,
                                         booking_kind,booking_status,auto_send,notify_kind,snapshot)
  values(new.user_id,new.entity,new.id,clinic,new.server_seq,recipients,
         booking_kind_value,booking_status_value,send_automatically,kind,
         case when kind = 'cancelled' then app_private.booking_alert_facts(new.entity, src.payload) end)
  on conflict(tenant_id,entity,booking_id,revision) do nothing
  returning event_id, event_seq into eid, seq;
  if eid is null then return new; end if;

  insert into app_private.booking_event_recipients(event_id,user_id,tenant_id)
  select eid, r, new.user_id from unnest(recipients) r on conflict do nothing;
  if send_automatically then
    insert into app_private.booking_delivery_outbox(event_id,recipient_id)
    select eid, r from unnest(recipients) r;
  end if;

  begin  -- in-app broadcast; a failure must not fail the owner's write
    foreach u in array recipients loop
      perform realtime.send(jsonb_build_object('event_id',eid,'event_seq',seq,'entity',new.entity,
        'booking_id',new.id,'clinic_id',clinic,'kind',app_private.booking_public_kind(kind)),
        'booking_alert_new', 'clinic-inbox:'||u::text, true);
    end loop;
  exception when others then null;
  end;
  return new;
end $fn$;

-- Same rule as before, except that a cancellation stays readable after the
-- booking row is deleted. Membership and clinic are still checked now.
create or replace function app_private.booking_event_access(e app_private.booking_events, p_uid uuid)
returns boolean language sql stable security definer set search_path = '' as $fn$
 select p_uid is not null and (p_uid=e.tenant_id and not exists(
   select 1 from app_private.tenant_members where user_id=p_uid and tenant_id=e.tenant_id)
   or p_uid=any(e.recipient_ids) and exists(
     select 1 from app_private.tenant_members m
     join app_private.member_clinics c on c.user_id=m.user_id and c.clinic_id=e.clinic_id
     where m.user_id=p_uid and m.tenant_id=e.tenant_id and m.role='clinic'
       and m.active and m.revoked_at is null
       and (e.notify_kind = 'cancelled' or exists (select 1 from public.sync_rows s
         join app_private.member_clinics current_clinic
           on current_clinic.user_id=p_uid and current_clinic.clinic_id=s.clinic_id
         where s.user_id=e.tenant_id and s.entity=e.entity and s.id=e.booking_id
           and not s._deleted))));
$fn$;

-- The booking an alert refers to, in the shape the app already reads.
create function app_private.booking_event_booking(e app_private.booking_events)
returns jsonb language sql immutable set search_path = '' as $fn$
  select case when e.snapshot is null then null else jsonb_build_object(
    'id', e.booking_id, 'clinic', e.clinic_id, 'clinic_id', e.clinic_id,
    'patient_name', e.snapshot->>'patient_name', 'name', e.snapshot->>'patient_name',
    'service', e.snapshot->>'treatment', 'date', e.snapshot->>'date',
    'time', e.snapshot->>'time', 'est_time', e.snapshot->>'time',
    'status', 'cancelled', 'state', 'done', 'removed', true) end
$fn$;

-- Two forms: installed apps call the three-argument one and get '{}'.
create function clinic_rpc_v5.f4_register_push_installation(
  p_installation_id text, p_token text, p_capabilities text[], p_platform text)
returns jsonb language plpgsql security definer set search_path = '' as $fn$
declare
  tenant uuid := app_private.my_tenant();
  caps text[]; sid text := auth.jwt()->>'session_id';
begin
  if auth.uid() is null then return jsonb_build_object('error','not_authenticated'); end if;
  if tenant is null then return jsonb_build_object('error','membership_revoked'); end if;
  if p_installation_id is null or length(trim(p_installation_id)) not between 1 and 200
     or p_token is null or length(trim(p_token)) not between 1 and 4096 or p_platform is distinct from 'android'
     or cardinality(coalesce(p_capabilities,'{}')) > 20 then
    return jsonb_build_object('error','invalid_request'); end if;
  -- Only names this server knows are stored.
  select coalesce(array_agg(distinct c order by c),'{}') into caps
    from unnest(coalesce(p_capabilities,'{}')) c where c in ('data_ack_v1');
  delete from app_private.push_installations where token=p_token and installation_id<>p_installation_id;
  -- Another account on this phone must not answer secrets sent to the last one.
  delete from app_private.push_installations where installation_id=p_installation_id and user_id<>auth.uid();
  insert into app_private.push_installations(installation_id,user_id,tenant_id,token,platform,capabilities,session_id)
    values(p_installation_id,auth.uid(),tenant,p_token,p_platform,caps,
           case when pg_catalog.pg_input_is_valid(sid,'uuid') then sid::uuid end)
    on conflict(installation_id) do update set user_id=excluded.user_id,tenant_id=excluded.tenant_id,
      token=excluded.token,platform=excluded.platform,capabilities=excluded.capabilities,
      session_id=excluded.session_id,updated_at=now();
  return jsonb_build_object('ok',true);
end $fn$;
revoke all on function clinic_rpc_v5.f4_register_push_installation(text,text,text[],text) from public, anon;
grant execute on function clinic_rpc_v5.f4_register_push_installation(text,text,text[],text) to authenticated, service_role;

create or replace function clinic_rpc_v5.f3_register_push_installation(p_installation_id text, p_token text, p_platform text default 'android')
returns jsonb language sql security definer set search_path = '' as $fn$
  select clinic_rpc_v5.f4_register_push_installation(p_installation_id, p_token, '{}'::text[], p_platform)
$fn$;

create function public.register_push_installation(
  p_installation_id text, p_token text, p_capabilities text[], p_platform text default 'android')
returns jsonb language sql volatile security invoker set search_path = ''
begin atomic
  select clinic_rpc_v5.require_session();
  select clinic_rpc_v5.f4_register_push_installation($1, $2, $3, $4);
end;
revoke all on function public.register_push_installation(text,text,text[],text) from public, anon;
grant execute on function public.register_push_installation(text,text,text[],text) to authenticated;

-- A phone that was signed out remotely must stop receiving patient details.
create function app_private.push_installation_live(i app_private.push_installations)
returns boolean language sql stable security definer set search_path = '' as $fn$
  select i.session_id is null or exists(select 1 from auth.sessions s
    where s.id = i.session_id and s.user_id = i.user_id and (s.not_after is null or s.not_after > now()))
$fn$;

create or replace function public.claim_booking_push_outbox(p_limit integer default 50, p_lease_seconds integer default 120)
returns jsonb language plpgsql security definer set search_path = '' as $fn$
declare
  o app_private.booking_delivery_outbox; e app_private.booking_events; i app_private.push_installations;
  targets jsonb; claimed jsonb := '[]'; lease uuid; secret text;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise insufficient_privilege; end if;
  delete from app_private.booking_push_secrets where expires_at < now();
  for o in select * from app_private.booking_delivery_outbox
    where (state in ('pending','retry') and available_at<=now()) or (state='leased' and lease_until<=now())
    order by available_at,created_at for update skip locked limit greatest(1,least(coalesce(p_limit,50),100)) loop
    select * into e from app_private.booking_events where event_id=o.event_id;
    -- Read means nothing is left to announce. "Delivered" alone does not: the
    -- account may have the list open on a computer while the phone is silent.
    if not app_private.booking_event_access(e,o.recipient_id)
       or exists(select 1 from app_private.booking_event_recipients r
                  where r.event_id=e.event_id and r.user_id=o.recipient_id and r.read_at is not null)
       or exists(select 1 from app_private.booking_events n where n.tenant_id=e.tenant_id
                  and n.entity=e.entity and n.booking_id=e.booking_id and n.event_seq>e.event_seq) then
      update app_private.booking_delivery_outbox
         set state='failed', error_code='not_needed', lease_token=null, lease_until=null where outbox_id=o.outbox_id;
      continue;
    end if;
    targets := '[]';
    for i in select * from app_private.push_installations p
              where p.user_id=o.recipient_id and p.tenant_id=e.tenant_id
                and app_private.push_installation_live(p) loop
      if 'data_ack_v1' = any(i.capabilities) then
        -- 244 random bits, known only to this phone. Earlier attempts stay
        -- valid until they expire: Firebase may deliver one we saw time out.
        secret := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
        insert into app_private.booking_push_secrets(secret_hash,outbox_id,installation_id,expires_at)
        values(sha256(convert_to(secret,'UTF8')), o.outbox_id, i.installation_id, now() + interval '73 hours');
        targets := targets || jsonb_build_array(jsonb_build_object('installation_id',i.installation_id,
          'token',i.token,'capabilities',to_jsonb(i.capabilities),'ack_secret',secret));
      else
        targets := targets || jsonb_build_array(jsonb_build_object('installation_id',i.installation_id,
          'token',i.token,'capabilities','[]'::jsonb));
      end if;
    end loop;
    if jsonb_array_length(targets)=0 then
      update app_private.booking_delivery_outbox
         set state='failed', error_code='no_token', lease_token=null, lease_until=null where outbox_id=o.outbox_id;
      continue;
    end if;
    lease:=gen_random_uuid();
    update app_private.booking_delivery_outbox set state='leased',attempts=attempts+1,lease_token=lease,
      lease_until=now()+make_interval(secs=>greatest(30,least(coalesce(p_lease_seconds,120),600))),error_code=null
     where outbox_id=o.outbox_id;
    claimed:=claimed||jsonb_build_array(jsonb_build_object('outbox_id',o.outbox_id,'event_id',e.event_id,
      'lease_token',lease,'attempt',o.attempts+1,'booking_kind',e.booking_kind,'booking_status',e.booking_status,
      'entity',e.entity,'kind',app_private.booking_public_kind(e.notify_kind),'installations',targets));
  end loop;
  return jsonb_build_object('jobs',claimed);
end $fn$;

-- Called by the phone itself when the message arrives, app open or closed, with
-- the publishable key only. The secret is the whole authorization: it names one
-- delivery to one installation. Wrong, unknown and expired look the same.
create function public.ack_booking_push(p_delivery_id uuid, p_secret text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  o app_private.booking_delivery_outbox; e app_private.booking_events; i app_private.push_installations;
  m app_private.tenant_members; clinics text[]; booking jsonb; booking_clinic text; facts jsonb;
begin
  if p_delivery_id is null or p_secret is null or length(p_secret) > 200 then
    return jsonb_build_object('ok',false,'error','invalid_delivery'); end if;
  select b.* into o from app_private.booking_push_secrets s
    join app_private.booking_delivery_outbox b on b.outbox_id = s.outbox_id
   where s.secret_hash = sha256(convert_to(p_secret,'UTF8')) and s.outbox_id = p_delivery_id
     and s.expires_at > now();
  if not found then return jsonb_build_object('ok',false,'error','invalid_delivery'); end if;
  select p.* into i from app_private.booking_push_secrets s
    join app_private.push_installations p on p.installation_id = s.installation_id
   where s.secret_hash = sha256(convert_to(p_secret,'UTF8'));
  select * into e from app_private.booking_events where event_id = o.event_id;
  if i.user_id is distinct from o.recipient_id or i.tenant_id is distinct from e.tenant_id
     or not app_private.push_installation_live(i)
     or not app_private.booking_event_access(e, o.recipient_id) then
    return jsonb_build_object('ok',false,'error','access_revoked'); end if;

  -- It reached this account's phone, whatever is shown next. Only this
  -- recipient, and only the first time; the existing trigger tells the owner.
  update app_private.booking_event_recipients r set delivered_at = now(), delivered_via = 'push'
   where r.event_id = e.event_id and r.user_id = o.recipient_id and r.delivered_at is null;
  update app_private.booking_delivery_outbox set received_at = now()
   where outbox_id = o.outbox_id and received_at is null;

  -- Added, then cancelled before the phone woke up: the cancellation speaks.
  if exists(select 1 from app_private.booking_events n where n.tenant_id=e.tenant_id
      and n.entity=e.entity and n.booking_id=e.booking_id and n.event_seq>e.event_seq) then
    return jsonb_build_object('ok',false,'error','superseded','event_id',e.event_id); end if;

  if e.notify_kind = 'cancelled' then
    facts := e.snapshot; booking_clinic := e.clinic_id;
  else
    select * into m from app_private.tenant_members where user_id = o.recipient_id;
    select array_agg(c.clinic_id) into clinics from app_private.member_clinics c where c.user_id = o.recipient_id;
    select app_private.project_payload_v1(s.entity, s.id, s.payload, clinics,
             coalesce(m.permissions->'patients_records' = 'true'::jsonb, false),
             coalesce(m.permissions->'finance' = 'true'::jsonb, false)), s.clinic_id
      into booking, booking_clinic
      from public.sync_rows s where s.user_id=e.tenant_id and s.entity=e.entity
       and s.id=e.booking_id and not s._deleted;
    facts := app_private.booking_alert_facts(e.entity, booking);
  end if;
  return coalesce(facts, app_private.booking_alert_facts(e.entity, '{}'))
    || jsonb_build_object('ok',true,'event_id',e.event_id,'entity',e.entity,'booking_id',e.booking_id,
         'clinic_id',booking_clinic,'booking_kind',e.booking_kind,
         'kind',app_private.booking_public_kind(e.notify_kind));
end $fn$;
comment on function public.ack_booking_push(uuid,text) is
  'Callable by anon on purpose: the one-time delivery secret is the authorization.';
revoke all on function public.ack_booking_push(uuid,text) from public;
grant execute on function public.ack_booking_push(uuid,text) to anon, authenticated;

revoke all on function
  app_private.booking_alert_kind(text,public.sync_rows,public.sync_rows),
  app_private.booking_alert_facts(text,jsonb), app_private.booking_public_kind(text),
  app_private.booking_event_booking(app_private.booking_events),
  app_private.push_installation_live(app_private.push_installations)
from public, anon, authenticated;

CREATE OR REPLACE FUNCTION app_private.booking_event_status_json(e app_private.booking_events, p_reader uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  with r as (
    select * from app_private.booking_event_recipients
     where event_id = e.event_id and (p_reader is null or user_id = p_reader)
  )
  select jsonb_build_object(
    'event_id',e.event_id,'event_seq',e.event_seq,'entity',e.entity,'booking_id',e.booking_id,
    'clinic_id',e.clinic_id,'revision',e.revision,'created_at',e.created_at,
    'booking_kind',e.booking_kind,'booking_status',e.booking_status,'notify_kind',e.notify_kind,
    'kind',app_private.booking_public_kind(e.notify_kind),
    'auto_send',e.auto_send,
    'recipients_total',(select count(*) from r),
    'delivered_count',(select count(*) from r where delivered_at is not null),
    'read_count',(select count(*) from r where read_at is not null),
    'first_delivered_at',(select min(delivered_at) from r),
    'first_read_at',(select min(read_at) from r),
    -- ✓ sent | ✓✓ delivered | ✓✓ أزرق read | لا مستلمين no_recipients
    'status', case
       when (select count(*) from r)=0 then 'no_recipients'
       when exists(select 1 from r where read_at is not null) then 'read'
       when exists(select 1 from r where delivered_at is not null) then 'delivered'
       else 'sent' end,
    'recipients',(select coalesce(jsonb_agg(jsonb_build_object(
         'user_id',r.user_id,
         'label',coalesce((select nullif(m.label,'') from app_private.tenant_members m where m.user_id=r.user_id),''),
         'delivered_at',r.delivered_at,'delivered_via',r.delivered_via,'read_at',r.read_at)
         order by r.user_id),'[]'::jsonb) from r),
    -- توافق خلفي مع العميل الحالي
    'read_by',(select coalesce(jsonb_agg(to_jsonb(x) order by x.read_at),'[]'::jsonb)
                 from app_private.booking_receipts x where x.event_id=e.event_id
                  and (p_reader is null or x.user_id=p_reader)),
    'delivery_state', case
       when exists(select 1 from r where delivered_at is not null) then 'received'
       when (select count(*) from r)=0 then 'no_token' else 'sent' end
  );
$function$;

CREATE OR REPLACE FUNCTION app_private.booking_event_json(e app_private.booking_events, p_reader uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select jsonb_build_object(
   'event_id',e.event_id,'entity',e.entity,'booking_id',e.booking_id,
   'clinic_id',e.clinic_id,'revision',e.revision,'created_at',e.created_at,
   'booking_kind',e.booking_kind,'booking_status',e.booking_status,
   'notify_kind',e.notify_kind,'kind',app_private.booking_public_kind(e.notify_kind),
   'auto_send',e.auto_send,
   'read_by',coalesce((select jsonb_agg(to_jsonb(r) order by r.read_at,r.user_id)
     from app_private.booking_receipts r where r.event_id=e.event_id
       and (p_reader is null or r.user_id=p_reader)),'[]'::jsonb),
   'delivery_state',coalesce((
     select case
       when count(*)=0 then case when e.auto_send then 'no_token' else 'disabled' end
       when bool_or(latest.received_at is not null) then 'received'
       when bool_or(latest.state='sent') then 'sent'
       when bool_or(latest.state='leased') then 'leased'
       when bool_or(latest.state in ('pending','retry')
                    and latest.error_code is distinct from 'no_token') then 'pending'
       when bool_or(latest.error_code='no_token') then 'no_token'
       when bool_or(latest.state='failed') then 'failed'
       else 'no_token'
     end
       from (
         select distinct on (o.recipient_id)
                o.state,o.received_at,o.error_code
           from app_private.booking_delivery_outbox o
          where o.event_id=e.event_id
            and (p_reader is null or o.recipient_id=p_reader)
          order by o.recipient_id,o.generation desc,o.created_at desc,o.outbox_id
       ) latest
   ),case when e.auto_send then 'no_token' else 'disabled' end),
   'received_at',(select max(latest.received_at)
     from (
       select distinct on (o.recipient_id) o.received_at
         from app_private.booking_delivery_outbox o
        where o.event_id=e.event_id
          and (p_reader is null or o.recipient_id=p_reader)
        order by o.recipient_id,o.generation desc,o.created_at desc,o.outbox_id
     ) latest)
 );
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f1_get_booking_event_details(p_event_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare e app_private.booking_events; booking jsonb;
begin
  select * into e from app_private.booking_events where event_id=p_event_id;
  if not found or not app_private.booking_event_access(e,auth.uid()) then
    return jsonb_build_object('error','event_unavailable'); end if;
  select s.payload into booking from public.sync_rows s where s.user_id=e.tenant_id
    and s.entity=e.entity and s.id=e.booking_id and not s._deleted
    and (auth.uid()=e.tenant_id or s.clinic_id in (select c.clinic_id
      from app_private.member_clinics c where c.user_id=auth.uid()));
  -- A cancelled booking that was deleted, or moved out of reach since: its alert.
  if booking is null then booking := app_private.booking_event_booking(e); end if;
  if booking is null then return jsonb_build_object('error','event_unavailable'); end if;
  return jsonb_build_object('event',app_private.booking_event_json(e,
    case when auth.uid()=e.tenant_id then null else auth.uid() end),
    'booking',app_private.project_member_payload(e.entity,e.booking_id,booking));
end;
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f3_get_clinic_booking_inbox_v2(p_before_seq bigint DEFAULT NULL::bigint, p_after_seq bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 30)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  lim integer := greatest(1, least(coalesce(p_limit,30),100));
  uid uuid := auth.uid();
  v_scope app_private.member_scope;
  result jsonb;
  unread_count bigint;
begin
  if uid is null then return jsonb_build_object('error','not_authenticated'); end if;
  if not exists(select 1 from app_private.tenant_members where user_id=uid and role='clinic' and active and revoked_at is null) then
    return jsonb_build_object('error','membership_revoked'); end if;
  v_scope := app_private.member_scope_v1();
  -- booking_event_access as one set condition: the event and the booking must
  -- both be in a currently assigned clinic, and the booking must still exist.
  select coalesce(jsonb_agg(x.j order by x.event_seq desc),'[]') into result from (
    select v.event_seq,
           app_private.booking_event_status_json(v.e, uid)
           || jsonb_build_object(
                'my_delivered_at', v.delivered_at, 'my_read_at', v.read_at,
                'booking', case when v.payload is null then app_private.booking_event_booking(v.e)
                  else app_private.project_payload_v1((v.e).entity, (v.e).booking_id, v.payload,
                    v_scope.clinics, v_scope.records, v_scope.finance) end) as j
      from (select e.event_seq, e, r.delivered_at, r.read_at, s.payload
              from app_private.booking_event_recipients r
              join app_private.booking_events e on e.event_id = r.event_id
              left join public.sync_rows s on s.user_id = v_scope.tenant and s.entity = e.entity
                and s.id = e.booking_id and not s._deleted and s.clinic_id = any(v_scope.clinics)
             where (s.id is not null or e.notify_kind = 'cancelled')
               and r.user_id = uid and e.tenant_id = v_scope.tenant and uid = any(e.recipient_ids)
               and e.clinic_id = any(v_scope.clinics)
               and (p_before_seq is null or e.event_seq < p_before_seq)
               and (p_after_seq  is null or e.event_seq > p_after_seq)
             order by e.event_seq desc
             limit lim) v) x;
  select count(*) into unread_count
    from app_private.booking_event_recipients r
    join app_private.booking_events e on e.event_id = r.event_id
    left join public.sync_rows s on s.user_id = v_scope.tenant and s.entity = e.entity
      and s.id = e.booking_id and not s._deleted and s.clinic_id = any(v_scope.clinics)
   where (s.id is not null or e.notify_kind = 'cancelled')
     and r.user_id = uid and r.read_at is null
     and e.tenant_id = v_scope.tenant and uid = any(e.recipient_ids)
     and e.clinic_id = any(v_scope.clinics);
  return jsonb_build_object('events', result, 'unread', unread_count);
end;
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f2_get_owner_booking_alerts_v2(p_entity text, p_booking_ids text[])
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare result jsonb;
begin
  if auth.uid() is null or exists(select 1 from app_private.tenant_members where user_id=auth.uid()) then
    return jsonb_build_object('error','forbidden_not_owner'); end if;
  if p_entity not in ('appointments','queue_patients') or cardinality(p_booking_ids)>500 then
    return jsonb_build_object('error','invalid_request'); end if;
  select coalesce(jsonb_agg(
           st.j
           || jsonb_build_object(
                'status', case when h.any_read then 'read' when h.any_delivered then 'delivered'
                               else st.j->>'status' end,
                'sticky_from_previous', (h.any_read or h.any_delivered)
                      and (st.j->>'status') in ('sent','delivered'),
                'history_recipients', h.per_account)),'[]'::jsonb)
    into result
    from (select distinct on (e.booking_id) e as l from app_private.booking_events e
           where e.tenant_id=auth.uid() and e.entity=p_entity and e.booking_id=any(p_booking_ids)
           order by e.booking_id, e.event_seq desc) latest
    cross join lateral (select app_private.booking_event_status_json(latest.l) as j offset 0) st
    cross join lateral (
      select coalesce(bool_or(r.read_at is not null),false) any_read,
             coalesce(bool_or(r.delivered_at is not null),false) any_delivered,
             coalesce(jsonb_agg(jsonb_build_object('user_id',r.user_id,'event_id',r.event_id,
               'delivered_at',r.delivered_at,'read_at',r.read_at) order by r.created_at),'[]'::jsonb) per_account
        from app_private.booking_events p
        join app_private.booking_event_recipients r on r.event_id=p.event_id
       where p.tenant_id=(latest.l).tenant_id and p.entity=(latest.l).entity and p.booking_id=(latest.l).booking_id
         -- An addition and its cancellation are separate messages: a blue check
         -- on the first must not colour the second.
         and p.event_seq >= coalesce((select max(k.event_seq) from app_private.booking_events k
           where k.tenant_id=(latest.l).tenant_id and k.entity=(latest.l).entity
             and k.booking_id=(latest.l).booking_id and k.notify_kind in ('created','cancelled')),0)) h;
  return jsonb_build_object('events', result);
end $function$;

notify pgrst, 'reload schema';
