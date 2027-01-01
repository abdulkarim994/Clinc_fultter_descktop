-- Resolve current membership once per page, not two permission checks and
-- three separate lookups across every sync partition for every booking.
set local lock_timeout='1s';
create or replace function app_private.booking_rows_v10(
  p_ids uuid[] default null, p_since timestamptz default null)
returns table(ev app_private.booking_events, recipient app_private.booking_event_recipients, booking jsonb)
language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=auth.uid(); tenant uuid; assigned text[];
begin
  select m.tenant_id,array_agg(c.clinic_id) into tenant,assigned
    from app_private.tenant_members m join app_private.member_clinics c on c.user_id=m.user_id
    where m.user_id=actor and m.role='clinic' and m.active and m.revoked_at is null
    group by m.tenant_id;
  if tenant is null then return; end if;
  return query
    select e,r,s.payload
    from app_private.booking_event_recipients r
    join app_private.booking_events e on e.event_id=r.event_id
    join lateral (
      select b.payload,b.clinic_id from public.sync_rows b
       where b.user_id=tenant and b.entity=e.entity and b.id=e.booking_id and not b._deleted
       limit 1
    ) s on s.clinic_id=any(assigned)
    where r.user_id=actor and r.tenant_id=tenant and e.tenant_id=tenant
      and actor=any(e.recipient_ids) and e.clinic_id=any(assigned)
      and (p_ids is null or e.event_id=any(p_ids))
      and (p_since is null or e.created_at>=p_since);
end $$;
revoke all on function app_private.booking_rows_v10(uuid[],timestamptz) from public,anon,authenticated;

-- Keep pagination, the exact unread count and the masked legacy response.
create or replace function clinic_rpc_v5.f3_get_clinic_booking_inbox_v2(
  p_before_seq bigint default null,p_after_seq bigint default null,p_limit integer default 30)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=auth.uid(); response jsonb;
begin
  if actor is null then return jsonb_build_object('error','not_authenticated'); end if;
  if not exists(select 1 from app_private.tenant_members where user_id=actor and role='clinic' and active and revoked_at is null)
    then return jsonb_build_object('error','membership_revoked'); end if;
  with allowed as materialized (select * from app_private.booking_rows_v10()),
  page as (
    select * from allowed where (p_before_seq is null or (ev).event_seq<p_before_seq)
      and (p_after_seq is null or (ev).event_seq>p_after_seq)
      order by (ev).event_seq desc limit greatest(1,least(coalesce(p_limit,30),100)))
  select jsonb_build_object(
    'unread',(select count(*) from allowed where (recipient).read_at is null),
    'events',coalesce(jsonb_agg(
      app_private.booking_event_status_json(ev,actor) || jsonb_build_object(
        'my_delivered_at',(recipient).delivered_at,'my_read_at',(recipient).read_at,
        'booking',app_private.project_member_payload((ev).entity,(ev).booking_id,booking))
      order by (ev).event_seq desc),'[]'::jsonb)) into response from page;
  return response;
end $$;

-- The calendar needs event identities, not medical details, names or history.
create or replace function public.booking_signals_v10()
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare response jsonb;
begin
  perform clinic_rpc_v5.require_session();
  with active as (
    select distinct on ((ev).entity,(ev).booking_id) ev,recipient,booking->>'date' as day
    from app_private.booking_rows_v10(null,now()-interval '48 hours')
    order by (ev).entity,(ev).booking_id,(ev).event_seq desc)
  select jsonb_build_object('events',coalesce(jsonb_agg(jsonb_build_object(
    'event_id',(ev).event_id,'event_seq',(ev).event_seq,'entity',(ev).entity,
    'booking_id',(ev).booking_id,'clinic_id',(ev).clinic_id,'revision',(ev).revision,
    'booking_status',(ev).booking_status,'notify_kind',(ev).notify_kind,
    'auto_send',(ev).auto_send,'my_read_at',(recipient).read_at,
    'booking',jsonb_build_object('date',day))
    order by (ev).event_seq desc),'[]'::jsonb)) into response from active;
  return response;
end $$;
revoke all on function public.booking_signals_v10() from public,anon;
grant execute on function public.booking_signals_v10() to authenticated;

-- One transaction per visible page. Replays return the original read, do
-- not re-broadcast, and cannot read a newer cancellation with an old id.
create or replace function public.read_booking_batch_v9(p_events uuid[])
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); acked uuid[]; lbl text;
begin
  perform clinic_rpc_v5.require_session();
  if cardinality(p_events)>100 then raise exception 'too_many_events'; end if;
  if coalesce(cardinality(p_events),0)=0 then return '{"read":[]}'::jsonb; end if;
  select coalesce(nullif(m.label,''),u.email,'') into lbl
    from app_private.tenant_members m join auth.users u on u.id=m.user_id where u.id=actor;
  with visible as materialized (
    select (ev).event_id id, (ev).revision revision from app_private.booking_rows_v10(p_events)
  ), changed as (
    update app_private.booking_event_recipients r
      set read_at=now(),delivered_at=coalesce(r.delivered_at,now()),
          delivered_via=coalesce(r.delivered_via,'read')
      from visible v where r.event_id=v.id and r.user_id=actor and r.read_at is null
      returning r.event_id,v.revision
  ), saved as (
    insert into app_private.booking_receipts(event_id,user_id,revision,label)
      select event_id,actor,revision,coalesce(lbl,'') from changed on conflict do nothing
  )
  select coalesce(array_agg(id),'{}'::uuid[]) into acked from visible;
  return jsonb_build_object('read',acked);
end $$;
revoke all on function public.read_booking_batch_v9(uuid[]) from public,anon;
grant execute on function public.read_booking_batch_v9(uuid[]) to authenticated;
