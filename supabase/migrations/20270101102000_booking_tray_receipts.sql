-- Older clients submitted their whole inbox on every refresh. Keep the RPC
-- compatible but never record a passive fetch as a system notification.
set local lock_timeout='3s';
create or replace function clinic_rpc_v5.f2_ack_booking_events_delivered(
  p_event_ids uuid[], p_via text default 'realtime')
returns jsonb language plpgsql security definer set search_path='' as $$
declare acked uuid[];
begin
  if auth.uid() is null then return jsonb_build_object('error','not_authenticated'); end if;
  if cardinality(p_event_ids)>200 then return jsonb_build_object('error','too_many_events'); end if;
  if p_via is null or p_via not in ('realtime','push') then
    return jsonb_build_object('ok',true,'acked','[]'::jsonb);
  end if;
  select coalesce(array_agg(r.event_id),'{}'::uuid[]) into acked
    from app_private.booking_event_recipients r
    join app_private.booking_events e on e.event_id=r.event_id
   where r.user_id=auth.uid() and r.event_id=any(p_event_ids)
     and app_private.booking_event_access(e,auth.uid())
     and exists (select 1 from app_private.booking_delivery_outbox o
                  where o.event_id=e.event_id and o.recipient_id=auth.uid());
  update app_private.booking_event_recipients r
     set delivered_at=now(),delivered_via=p_via
   where r.user_id=auth.uid() and r.event_id=any(acked) and r.delivered_at is null;
  -- An account-level receipt cannot identify a particular FCM resend.
  return jsonb_build_object('ok',true,'acked',acked);
end $$;

create or replace function clinic_rpc_v5.f2_mark_booking_push_received(
  p_event_id uuid, p_delivery_id uuid default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare e app_private.booking_events; received timestamptz;
begin
  select * into e from app_private.booking_events where event_id=p_event_id;
  if not found or auth.uid() is null or not (auth.uid()=any(e.recipient_ids))
     or not app_private.booking_event_access(e,auth.uid()) then
    return jsonb_build_object('error','event_unavailable');
  end if;
  if not exists(select 1 from app_private.booking_delivery_outbox o
      where o.outbox_id=p_delivery_id and o.event_id=p_event_id and o.recipient_id=auth.uid()) then
    return jsonb_build_object('ok',true,'received',false);
  end if;
  -- Realtime or the device can report before the worker finishes sending.
  -- Restrict the receipt to this attempt. Never advance a newer resend.
  update app_private.booking_delivery_outbox o set received_at=now()
   where o.outbox_id=p_delivery_id and o.event_id=e.event_id
     and o.recipient_id=auth.uid() and o.received_at is null;
  update app_private.booking_event_recipients r
     set delivered_at=now(),delivered_via='push'
   where r.event_id=e.event_id and r.user_id=auth.uid() and r.delivered_at is null;
  select r.delivered_at into received from app_private.booking_event_recipients r
   where r.event_id=e.event_id and r.user_id=auth.uid();
  return jsonb_build_object('ok',true,'received',received is not null,'received_at',received);
end $$;
