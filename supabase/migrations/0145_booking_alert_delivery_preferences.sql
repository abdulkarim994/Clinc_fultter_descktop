-- Booking alert delivery acknowledgements, owner preferences and invalidations.
begin;
set local lock_timeout = '5s';

alter table app_private.booking_events
  add column booking_kind text not null default 'new'
    check (booking_kind in ('new','review')),
  add column booking_status text not null default 'scheduled'
    check (booking_status ~ '^[a-z_]{1,32}$'),
  add column auto_send boolean not null default true;

alter table app_private.booking_delivery_outbox
  add column received_at timestamptz;

create table app_private.booking_alert_preferences (
  tenant_id uuid primary key references auth.users(id) on delete cascade,
  auto_send boolean not null default true,
  updated_at timestamptz not null default now()
);
alter table app_private.booking_alert_preferences enable row level security;
revoke all on app_private.booking_alert_preferences from public, anon, authenticated;

create or replace function app_private.booking_alert_signature(p_entity text, p jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'patient_id',p->'patient_id','patient_name',p->'patient_name','name',p->'name',
    'phone',p->'phone','date',p->'date','time',p->'time',
    'clinic',p->'clinic','clinic_id',p->'clinic_id','service',p->'service',
    'service_id',p->'service_id','type',p->'type','notes',p->'notes',
    'status',p->'status','state',p->'state','period',p->'period',
    'durationMin',p->'durationMin','duration',p->'duration',
    'booking_kind',p->'booking_kind','followUp',p->'followUp',
    'follow_up',p->'follow_up',
    'est_manual',case when p_entity='queue_patients' then coalesce(p->'est_manual','0'::jsonb) end,
    'est_time',case when p_entity='queue_patients' and p->>'est_manual' in ('1','true') then p->'est_time' end
  ));
$$;

create or replace function app_private.booking_event_json(
  e app_private.booking_events,
  p_reader uuid default null
)
returns jsonb language sql stable security definer set search_path = '' as $$
 select jsonb_build_object(
   'event_id',e.event_id,'entity',e.entity,'booking_id',e.booking_id,
   'clinic_id',e.clinic_id,'revision',e.revision,'created_at',e.created_at,
   'booking_kind',e.booking_kind,'booking_status',e.booking_status,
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
$$;

create or replace function app_private.booking_alert_capture()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  recipients uuid[];
  eid uuid;
  send_automatically boolean;
  booking_kind_value text;
  booking_status_value text;
begin
  if new.entity not in ('appointments','queue_patients') or auth.uid() is null
     or auth.uid() is distinct from new.user_id
     or exists(select 1 from app_private.tenant_members
       where user_id=auth.uid() and tenant_id=new.user_id)
     or nullif(new.clinic_id,'') is null or new._deleted
     or new.id like 'rec-%' or new.id like 'pros-%'
     or coalesce(new.payload->>'_src','') in ('rec','pros')
     or coalesce(new.payload->>'isBreak','0') not in ('0','false','')
     or coalesce(new.payload->>'is_break','false') not in ('0','false','') then
    return new;
  end if;

  if tg_op='UPDATE' and old._deleted is not true
     and old.clinic_id is not distinct from new.clinic_id
     and app_private.booking_alert_signature(new.entity,old.payload)
         = app_private.booking_alert_signature(new.entity,new.payload) then
    return new;
  end if;

  select coalesce(array_agg(m.user_id order by m.user_id),'{}'::uuid[])
    into recipients
    from app_private.tenant_members m
    join app_private.member_clinics c
      on c.user_id=m.user_id and c.clinic_id=new.clinic_id
   where m.tenant_id=new.user_id and m.role='clinic'
     and m.active and m.revoked_at is null;

  select coalesce(p.auto_send,true) into send_automatically
    from app_private.booking_alert_preferences p
   where p.tenant_id=new.user_id;
  send_automatically := coalesce(send_automatically,true);

  booking_kind_value := case
    when new.entity='queue_patients'
      and coalesce(new.payload->>'status','new')='review' then 'review'
    when new.entity='appointments' and lower(coalesce(
      new.payload->>'booking_kind',new.payload->>'followUp',
      new.payload->>'follow_up',new.payload->>'type',''
    )) in ('1','true','review','follow_up') then 'review'
    else 'new'
  end;
  booking_status_value := case
    when new.entity='queue_patients' then
      case coalesce(new.payload->>'state','waiting')
        when 'done' then 'done'
        when 'waiting' then 'waiting'
        else 'waiting'
      end
    else case coalesce(new.payload->>'status','scheduled')
      when 'pending' then 'pending'
      when 'scheduled' then 'scheduled'
      when 'upcoming' then 'upcoming'
      when 'completed' then 'completed'
      when 'cancelled' then 'cancelled'
      when 'no_show' then 'no_show'
      else 'scheduled'
    end
  end;

  insert into app_private.booking_events(
    tenant_id,entity,booking_id,clinic_id,revision,recipient_ids,
    booking_kind,booking_status,auto_send
  ) values(
    new.user_id,new.entity,new.id,new.clinic_id,new.server_seq,recipients,
    booking_kind_value,booking_status_value,send_automatically
  ) on conflict(tenant_id,entity,booking_id,revision) do nothing
    returning event_id into eid;

  if eid is not null and send_automatically then
    insert into app_private.booking_delivery_outbox(event_id,recipient_id)
    select eid, u from unnest(recipients) u;
  end if;
  return new;
end;
$$;

create or replace function public.get_booking_alert_preferences()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or exists(
    select 1 from app_private.tenant_members where user_id=auth.uid()
  ) then
    return jsonb_build_object('error','forbidden_not_owner');
  end if;
  return jsonb_build_object('auto_send',coalesce((
    select auto_send from app_private.booking_alert_preferences
     where tenant_id=auth.uid()
  ),true));
end;
$$;

create or replace function public.set_booking_alert_auto_send(p_enabled boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or exists(
    select 1 from app_private.tenant_members where user_id=auth.uid()
  ) then
    return jsonb_build_object('error','forbidden_not_owner');
  end if;
  insert into app_private.booking_alert_preferences(tenant_id,auto_send)
    values(auth.uid(),coalesce(p_enabled,true))
  on conflict(tenant_id) do update
    set auto_send=excluded.auto_send,updated_at=now();
  return jsonb_build_object('ok',true,'auto_send',coalesce(p_enabled,true));
end;
$$;

create or replace function public.mark_booking_push_received(
  p_event_id uuid,
  p_delivery_id uuid default null
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  e app_private.booking_events;
  received timestamptz;
begin
  select * into e from app_private.booking_events where event_id=p_event_id;
  if not found or not (auth.uid()=any(e.recipient_ids))
     or not app_private.booking_event_access(e,auth.uid()) then
    return jsonb_build_object('error','event_unavailable');
  end if;
  update app_private.booking_delivery_outbox o
     set received_at=coalesce(o.received_at,now())
   where o.event_id=e.event_id and o.recipient_id=auth.uid()
     and o.state='sent'
     and (p_delivery_id is null or o.outbox_id=p_delivery_id)
     and o.generation=(
       select max(latest.generation) from app_private.booking_delivery_outbox latest
        where latest.event_id=e.event_id and latest.recipient_id=auth.uid()
     )
  returning o.received_at into received;
  if received is null then return jsonb_build_object('ok',true,'received',false); end if;
  return jsonb_build_object('ok',true,'received',true,'received_at',received);
end;
$$;

create or replace function public.mark_booking_push_received_batch(
  p_event_ids uuid[]
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare confirmed jsonb;
begin
  if auth.uid() is null then
    return jsonb_build_object('error','not_authenticated');
  end if;
  if cardinality(coalesce(p_event_ids,'{}'::uuid[]))>100 then
    return jsonb_build_object('error','too_many_events','max_events',100);
  end if;
  with updated as (
    update app_private.booking_delivery_outbox o
       set received_at=now()
      from app_private.booking_events e
     where e.event_id=o.event_id
       and e.event_id=any(coalesce(p_event_ids,'{}'::uuid[]))
       and auth.uid()=any(e.recipient_ids)
       and app_private.booking_event_access(e,auth.uid())
       and o.recipient_id=auth.uid()
       and o.state='sent' and o.received_at is null
       and o.generation=(
         select max(latest.generation)
           from app_private.booking_delivery_outbox latest
          where latest.event_id=e.event_id and latest.recipient_id=auth.uid()
       )
    returning o.event_id
  ), confirmed_ids as (
    select event_id from updated
    union
    select distinct o.event_id
      from app_private.booking_delivery_outbox o
      join app_private.booking_events e on e.event_id=o.event_id
     where o.event_id=any(coalesce(p_event_ids,'{}'::uuid[]))
       and auth.uid()=any(e.recipient_ids)
       and app_private.booking_event_access(e,auth.uid())
       and o.recipient_id=auth.uid()
       and o.state='sent' and o.received_at is not null
       and o.generation=(
         select max(latest.generation)
           from app_private.booking_delivery_outbox latest
          where latest.event_id=e.event_id and latest.recipient_id=auth.uid()
       )
  )
  -- Return all currently confirmed IDs, including acknowledgements already
  -- recorded by an earlier call, so retries are idempotent for the client.
  select coalesce(jsonb_agg(event_id::text order by event_id),'[]'::jsonb)
    into confirmed from confirmed_ids;
  return jsonb_build_object('received_event_ids',confirmed);
end;
$$;

create or replace function public.claim_booking_push_outbox(
  p_limit integer default 50,
  p_lease_seconds integer default 120
)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  o app_private.booking_delivery_outbox;
  e app_private.booking_events;
  targets jsonb;
  claimed jsonb:='[]';
  lease uuid;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise insufficient_privilege; end if;
  for o in select * from app_private.booking_delivery_outbox
    where (state in ('pending','retry') and available_at<=now())
       or (state='leased' and lease_until<=now())
    order by available_at,created_at for update skip locked
    limit greatest(1,least(coalesce(p_limit,50),100)) loop
    select * into e from app_private.booking_events where event_id=o.event_id;
    if not app_private.booking_event_access(e,o.recipient_id)
       or exists(select 1 from app_private.booking_receipts where event_id=e.event_id)
       or exists(select 1 from app_private.booking_events n where n.tenant_id=e.tenant_id
          and n.entity=e.entity and n.booking_id=e.booking_id and n.event_seq>e.event_seq) then
      update app_private.booking_delivery_outbox
        set state='failed',error_code='event_inactive',lease_token=null,lease_until=null
       where outbox_id=o.outbox_id;
      continue;
    end if;
    select coalesce(jsonb_agg(jsonb_build_object(
      'installation_id',i.installation_id,'token',i.token
    )),'[]') into targets
      from app_private.push_installations i
     where i.user_id=o.recipient_id and i.tenant_id=e.tenant_id;
    if jsonb_array_length(targets)=0 then
      update app_private.booking_delivery_outbox
        set state='retry',error_code='no_token',available_at=now()+interval '15 minutes',
            lease_token=null,lease_until=null
       where outbox_id=o.outbox_id;
      continue;
    end if;
    lease:=gen_random_uuid();
    update app_private.booking_delivery_outbox
       set state='leased',attempts=attempts+1,lease_token=lease,
           lease_until=now()+make_interval(secs=>greatest(30,least(coalesce(p_lease_seconds,120),600))),
           error_code=null
     where outbox_id=o.outbox_id;
    claimed:=claimed||jsonb_build_array(jsonb_build_object(
      'outbox_id',o.outbox_id,'event_id',e.event_id,'lease_token',lease,
      'attempt',o.attempts+1,'booking_kind',e.booking_kind,
      'booking_status',e.booking_status,'entity',e.entity,'installations',targets
    ));
  end loop;
  return jsonb_build_object('jobs',claimed);
end;
$$;

create or replace function app_private.broadcast_booking_owner_change(p_event_id uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare e app_private.booking_events;
begin
  select * into e from app_private.booking_events where event_id=p_event_id;
  if not found then return; end if;
  perform realtime.send(
    jsonb_build_object('entity',e.entity,'booking_id',e.booking_id),
    'booking_alert_changed',
    'owner-booking-alerts:'||e.tenant_id::text,
    true
  );
end;
$$;

create or replace function app_private.broadcast_booking_owner_change_trigger()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  perform app_private.broadcast_booking_owner_change(new.event_id);
  return new;
end;
$$;

create trigger booking_alert_event_owner_broadcast
  after insert on app_private.booking_events
  for each row execute function app_private.broadcast_booking_owner_change_trigger();
create trigger booking_alert_receipt_owner_broadcast
  after insert on app_private.booking_receipts
  for each row execute function app_private.broadcast_booking_owner_change_trigger();
create trigger booking_alert_outbox_owner_broadcast
  after insert or update of state,received_at on app_private.booking_delivery_outbox
  for each row execute function app_private.broadcast_booking_owner_change_trigger();

drop policy if exists booking_alert_owner_broadcast_read on realtime.messages;
create policy booking_alert_owner_broadcast_read
  on realtime.messages for select to authenticated
  using (
    extension='broadcast'
    and topic='owner-booking-alerts:'||(select auth.uid())::text
  );

revoke all on function app_private.broadcast_booking_owner_change(uuid),
  app_private.broadcast_booking_owner_change_trigger() from public,anon,authenticated;
revoke all on function public.get_booking_alert_preferences(),
  public.set_booking_alert_auto_send(boolean),
  public.mark_booking_push_received(uuid,uuid),
  public.mark_booking_push_received_batch(uuid[]) from public,anon;
grant execute on function public.get_booking_alert_preferences(),
  public.set_booking_alert_auto_send(boolean),
  public.mark_booking_push_received(uuid,uuid),
  public.mark_booking_push_received_batch(uuid[]) to authenticated;

commit;
