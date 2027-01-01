-- A delayed delivery may arrive after a move, cancellation, read or midnight.
-- Keep archived details accessible to an authorized tap, but mute stale posts.
set local lock_timeout='3s';
create or replace function clinic_rpc_v5.f1_get_booking_event_details(p_event_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  e app_private.booking_events;
  booking jsonb;
  current_clinic text;
  clinic_zone text;
  today date;
  eligible boolean;
begin
  select * into e from app_private.booking_events where event_id=p_event_id;
  if not found or not app_private.booking_event_access(e,auth.uid()) then
    return jsonb_build_object('error','event_unavailable'); end if;
  select s.payload,s.clinic_id into booking,current_clinic
    from public.sync_rows s where s.user_id=e.tenant_id
      and s.entity=e.entity and s.id=e.booking_id and not s._deleted;
  if booking is null then return jsonb_build_object('error','event_unavailable'); end if;
  select zone into clinic_zone from app_private.clinic_close_zones
    where tenant_id=e.tenant_id and clinic_key in ('*','c:'||e.clinic_id)
    order by (clinic_key='*') limit 1;
  clinic_zone := coalesce(clinic_zone,'Africa/Tripoli');
  today := (now() at time zone clinic_zone)::date;
  eligible := e.clinic_id=current_clinic
    and e.notify_kind in ('created','cancelled')
    and booking->>'date'=to_char(today,'YYYY-MM-DD')
    and (e.created_at at time zone clinic_zone)::date=today
    and (e.notify_kind='cancelled' or nullif(booking->>'archivedOn','') is null)
    and not exists (select 1 from app_private.booking_events n
      where n.tenant_id=e.tenant_id and n.entity=e.entity
        and n.booking_id=e.booking_id and n.event_seq>e.event_seq)
    and exists (select 1 from app_private.booking_event_recipients r
      where r.event_id=e.event_id and r.user_id=auth.uid() and r.read_at is null);
  return jsonb_build_object('event',app_private.booking_event_json(e,
    case when auth.uid()=e.tenant_id then null else auth.uid() end),
    'tray_eligible',coalesce(eligible,false),
    'booking',app_private.project_member_payload(e.entity,e.booking_id,booking));
end;
$$;
