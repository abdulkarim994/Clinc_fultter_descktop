-- Race FCM with a private foreground wake. The delivery id is identical on
-- both paths. A reconnect, ordinary sync or receipt never inserts an outbox row.
set local lock_timeout='3s';
create or replace function app_private.booking_tray_signal_v9()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  perform realtime.send(jsonb_build_object('event_id',new.event_id,
    'delivery_id',new.outbox_id), 'booking_tray_v9',
    'clinic-inbox:'||new.recipient_id::text,true);
  return new;
exception when others then
  -- Realtime is optional. Keep both the booking and durable FCM delivery.
  return new;
end $$;
revoke all on function app_private.booking_tray_signal_v9() from public,anon,authenticated;
create or replace trigger booking_tray_signal_v9
after insert on app_private.booking_delivery_outbox
for each row execute function app_private.booking_tray_signal_v9();
