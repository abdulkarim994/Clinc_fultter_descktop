-- rollback 03 (additive migration; table/column kept, they are harmless). Restores 0144 behaviour exactly.
drop trigger if exists booking_outbox_kick_sender on app_private.booking_delivery_outbox;
drop trigger if exists booking_recipient_owner_broadcast on app_private.booking_event_recipients;
drop trigger if exists booking_recipient_sync_receipt on app_private.booking_receipts;
drop trigger if exists booking_recipient_sync_outbox on app_private.booking_delivery_outbox;
drop policy if exists booking_alert_clinic_inbox_read on realtime.messages;
drop function if exists app_private.kick_booking_push_sender();
drop function if exists app_private.booking_recipient_owner_broadcast();
drop function if exists app_private.booking_recipient_sync_from_receipt();
drop function if exists app_private.booking_recipient_sync_from_outbox();
drop function if exists public.get_owner_booking_alerts_v2(text,text[]);
drop function if exists public.get_clinic_booking_inbox_v2(bigint,bigint,integer);
drop function if exists public.mark_booking_event_read_v2(uuid);
drop function if exists public.ack_booking_events_delivered(uuid[],text);
drop function if exists app_private.booking_event_status_json(app_private.booking_events,uuid);
CREATE OR REPLACE FUNCTION app_private.booking_alert_capture()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.claim_booking_push_outbox(p_limit integer DEFAULT 50, p_lease_seconds integer DEFAULT 120)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
$function$;

