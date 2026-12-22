-- يعيد دالة 0145 الأصلية (لا يمسّ البيانات؛ صفوف delivered_at المكتوبة تبقى صحيحة).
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
