-- One receipt chain per alert. Calendar refreshes never create new alerts.
set local lock_timeout='3s';
CREATE OR REPLACE FUNCTION app_private.booking_alert_capture()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  recipients uuid[]; eid uuid; seq bigint; send_automatically boolean;
  booking_kind_value text; booking_status_value text; kind text; u uuid; old_status text; new_status text;
begin
  if new.entity not in ('appointments','queue_patients') or auth.uid() is null
     or nullif(new.clinic_id,'') is null then return new; end if;
  -- Realtime is an invalidation only. A booking update is not a new alert.
  if tg_op='UPDATE' and old._deleted is not distinct from new._deleted
     and old.clinic_id is not distinct from new.clinic_id
     and old.payload->>'status' is not distinct from new.payload->>'status'
     and old.payload->>'state' is not distinct from new.payload->>'state'
     and app_private.booking_alert_signature(new.entity,old.payload)
         = app_private.booking_alert_signature(new.entity,new.payload) then return new; end if;

  if auth.uid() is distinct from new.user_id then
    begin
      perform realtime.send('{}'::jsonb,'booking_alert_changed',
        'owner-booking-alerts:'||new.user_id::text,true);
    exception when others then null; end;
    return new;
  end if;
  if exists(select 1 from app_private.tenant_members where user_id=auth.uid())
     or new.id like 'rec-%' or new.id like 'pros-%'
     or coalesce(new.payload->>'_src','') in ('rec','pros')
     or coalesce(new.payload->>'isBreak','0') not in ('0','false','')
     or coalesce(new.payload->>'is_break','false') not in ('0','false','') then
    return new;
  end if;
  new_status := case when new.entity='queue_patients' then coalesce(new.payload->>'state','waiting')
                     else coalesce(new.payload->>'status','pending') end;
  if not new._deleted and new.payload->>'date'=to_char(now() at time zone coalesce((
       select zone from app_private.clinic_close_zones where tenant_id=new.user_id
        and clinic_key in ('*','c:'||new.clinic_id) order by (clinic_key='*') limit 1
     ),'Africa/Tripoli'),'YYYY-MM-DD') then
    if tg_op='INSERT' and new_status in ('pending','upcoming','scheduled','waiting','new','confirmed','') then
      kind := 'created';
    elsif tg_op='UPDATE' and not old._deleted and new_status='cancelled'
       and coalesce(old.payload->>'state',old.payload->>'status','') <> 'cancelled' then
      kind := 'cancelled';
    end if;
  end if;
  select coalesce(array_agg(m.user_id order by m.user_id),'{}'::uuid[]) into recipients
    from app_private.tenant_members m
    join app_private.member_clinics c on c.user_id=m.user_id and c.clinic_id=new.clinic_id
   where m.tenant_id=new.user_id and m.role='clinic' and m.active and m.revoked_at is null;
  if cardinality(recipients)=0 then return new; end if;
  if kind is null then
    begin
      foreach u in array recipients loop
        perform realtime.send('{}'::jsonb,'booking_alert_new','clinic-inbox:'||u::text,true);
      end loop;
    exception when others then null; end;
    return new;
  end if;
  select coalesce(p.auto_send,true) into send_automatically
    from app_private.booking_alert_preferences p where p.tenant_id=new.user_id;
  send_automatically := coalesce(send_automatically,true);

  booking_kind_value := case
    when new.entity='queue_patients' and coalesce(new.payload->>'status','new')='review' then 'review'
    when new.entity='appointments' and lower(coalesce(new.payload->>'booking_kind',new.payload->>'followUp',
         new.payload->>'follow_up',new.payload->>'type','')) in ('1','true','review','follow_up') then 'review'
    else 'new' end;
  booking_status_value := case
    when new.entity='queue_patients' then case coalesce(new.payload->>'state','waiting') when 'done' then 'done' else 'waiting' end
    else case coalesce(new.payload->>'status','scheduled')
      when 'pending' then 'pending' when 'scheduled' then 'scheduled' when 'upcoming' then 'upcoming'
      when 'completed' then 'completed' when 'cancelled' then 'cancelled' when 'no_show' then 'no_show' else 'scheduled' end
  end;

  if kind='cancelled' then booking_status_value:='cancelled'; end if;
  insert into app_private.booking_events(tenant_id,entity,booking_id,clinic_id,revision,recipient_ids,
                                         booking_kind,booking_status,auto_send,notify_kind)
  values(new.user_id,new.entity,new.id,new.clinic_id,new.server_seq,recipients,
         booking_kind_value,booking_status_value,send_automatically,kind)
  on conflict(tenant_id,entity,booking_id,revision) do nothing
  returning event_id, event_seq into eid, seq;
  if eid is null then return new; end if;

  insert into app_private.booking_event_recipients(event_id,user_id,tenant_id)
  select eid, r, new.user_id from unnest(recipients) r on conflict do nothing;

  if send_automatically then
    insert into app_private.booking_delivery_outbox(event_id,recipient_id)
    select eid, r from unnest(recipients) r;
  end if;

  begin  -- بث لحظي لكل حساب عيادة (قناة خاصة): فشله لا يُفشل الكتابة
    foreach u in array recipients loop
      perform realtime.send(jsonb_build_object('event_id',eid,'event_seq',seq,'entity',new.entity,
        'booking_id',new.id,'clinic_id',new.clinic_id,'kind',kind),
        'booking_alert_new', 'clinic-inbox:'||u::text, true);
    end loop;
  exception when others then null;
  end;
  return new;
end $function$
;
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
  select coalesce(jsonb_agg(app_private.booking_event_status_json(l)),'[]'::jsonb)
    into result from app_private.booking_events l
   where l.event_id in (select distinct on (e.booking_id) e.event_id from app_private.booking_events e
                         where e.tenant_id=auth.uid() and e.entity=p_entity and e.booking_id=any(p_booking_ids)
                         order by e.booking_id, e.event_seq desc);
  return jsonb_build_object('events', result);
end $function$
;
CREATE OR REPLACE FUNCTION public.claim_booking_push_outbox(p_limit integer DEFAULT 50, p_lease_seconds integer DEFAULT 120)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o app_private.booking_delivery_outbox; e app_private.booking_events; targets jsonb; claimed jsonb:='[]'; lease uuid;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise insufficient_privilege; end if;
  for o in select * from app_private.booking_delivery_outbox
    where (state in ('pending','retry') and available_at<=now()) or (state='leased' and lease_until<=now())
    order by available_at,created_at for update skip locked limit greatest(1,least(coalesce(p_limit,50),100)) loop
    select * into e from app_private.booking_events where event_id=o.event_id;
    if not app_private.booking_event_access(e,o.recipient_id)
       or exists(select 1 from app_private.booking_event_recipients r
                  where r.event_id=e.event_id and r.user_id=o.recipient_id
                    and r.read_at is not null)
       or exists(select 1 from app_private.booking_events n where n.tenant_id=e.tenant_id
                  and n.entity=e.entity and n.booking_id=e.booking_id and n.event_seq>e.event_seq) then
      update app_private.booking_delivery_outbox
         set state='failed', error_code='not_needed', lease_token=null, lease_until=null where outbox_id=o.outbox_id;
      continue;
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('installation_id',i.installation_id,'token',i.token)),'[]') into targets
      from app_private.push_installations i where i.user_id=o.recipient_id and i.tenant_id=e.tenant_id;
    if jsonb_array_length(targets)=0 then
      -- حساب Windows بلا FCM: يُسلَّم عبر Realtime؛ لا داعي لإعادة المحاولة كل 15 دقيقة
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
      'entity',e.entity,'installations',targets));
  end loop;
  return jsonb_build_object('jobs',claimed);
end;
$function$
;
-- Mark only the displayed event revisions. Re-check authorization per event.
create or replace function public.read_booking_batch_v9(p_events uuid[]) returns jsonb
 language plpgsql security invoker set search_path='' as $$
declare item uuid; receipt jsonb; ids uuid[]:='{}';
begin
 if cardinality(p_events)>100 then raise exception 'too_many_events'; end if;
 for item in select distinct unnest(p_events) loop
   receipt:=public.mark_booking_event_read_v2(item);
   if receipt->>'ok'='true' then ids:=array_append(ids,item); end if;
 end loop;
 return jsonb_build_object('read',ids);
end $$;
revoke all on function public.read_booking_batch_v9(uuid[]) from public,anon;
grant execute on function public.read_booking_batch_v9(uuid[]) to authenticated;
