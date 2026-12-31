-- Undo (B). Redeploy the previous booking-push-sender first; apps fall back to
-- the visible notification. Cancellation events stay in the table as history.
set local lock_timeout = '3s';
drop function public.ack_booking_push(uuid,text);
drop function public.register_push_installation(text,text,text[],text);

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
    and s.entity=e.entity and s.id=e.booking_id and not s._deleted;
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
                'booking', app_private.project_payload_v1((v.e).entity, (v.e).booking_id, v.payload,
                  v_scope.clinics, v_scope.records, v_scope.finance)) as j
      from (select e.event_seq, e, r.delivered_at, r.read_at, s.payload
              from app_private.booking_event_recipients r
              join app_private.booking_events e on e.event_id = r.event_id
              join public.sync_rows s on s.user_id = v_scope.tenant and s.entity = e.entity
                and s.id = e.booking_id and not s._deleted and s.clinic_id = any(v_scope.clinics)
             where r.user_id = uid and e.tenant_id = v_scope.tenant and uid = any(e.recipient_ids)
               and e.clinic_id = any(v_scope.clinics)
               and (p_before_seq is null or e.event_seq < p_before_seq)
               and (p_after_seq  is null or e.event_seq > p_after_seq)
             order by e.event_seq desc
             limit lim) v) x;
  select count(*) into unread_count
    from app_private.booking_event_recipients r
    join app_private.booking_events e on e.event_id = r.event_id
    join public.sync_rows s on s.user_id = v_scope.tenant and s.entity = e.entity
      and s.id = e.booking_id and not s._deleted and s.clinic_id = any(v_scope.clinics)
   where r.user_id = uid and r.read_at is null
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
       where p.tenant_id=(latest.l).tenant_id and p.entity=(latest.l).entity and p.booking_id=(latest.l).booking_id) h;
  return jsonb_build_object('events', result);
end $function$;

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
     or auth.uid() is distinct from new.user_id
     or exists(select 1 from app_private.tenant_members where user_id=auth.uid() and tenant_id=new.user_id)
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

  if tg_op='INSERT' or old._deleted then kind := 'created';
  elsif old.clinic_id is distinct from new.clinic_id then kind := 'moved';
  elsif (old.payload->>'date') is distinct from (new.payload->>'date')
     or (old.payload->>'time') is distinct from (new.payload->>'time') then kind := 'rescheduled';
  else
    new_status := coalesce(new.payload->>'status', new.payload->>'state', '');
    old_status := coalesce(old.payload->>'status', old.payload->>'state', '');
    kind := case when new_status = 'cancelled' and old_status is distinct from 'cancelled' then 'cancelled' else 'updated' end;
  end if;

  select coalesce(array_agg(m.user_id order by m.user_id),'{}'::uuid[]) into recipients
    from app_private.tenant_members m
    join app_private.member_clinics c on c.user_id=m.user_id and c.clinic_id=new.clinic_id
   where m.tenant_id=new.user_id and m.role='clinic' and m.active and m.revoked_at is null;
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
end $function$;

CREATE OR REPLACE FUNCTION app_private.booking_event_access(e app_private.booking_events, p_uid uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select p_uid is not null and (p_uid=e.tenant_id and not exists(
   select 1 from app_private.tenant_members where user_id=p_uid and tenant_id=e.tenant_id)
   or p_uid=any(e.recipient_ids) and exists(
     select 1 from app_private.tenant_members m
     join app_private.member_clinics c on c.user_id=m.user_id and c.clinic_id=e.clinic_id
     where m.user_id=p_uid and m.tenant_id=e.tenant_id and m.role='clinic'
       and m.active and m.revoked_at is null
       and exists (select 1 from public.sync_rows s
         join app_private.member_clinics current_clinic
           on current_clinic.user_id=p_uid and current_clinic.clinic_id=s.clinic_id
         where s.user_id=e.tenant_id and s.entity=e.entity and s.id=e.booking_id
           and not s._deleted)));
$function$;

CREATE OR REPLACE FUNCTION clinic_rpc_v5.f3_register_push_installation(p_installation_id text, p_token text, p_platform text DEFAULT 'android'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare tenant uuid:=app_private.my_tenant();
begin
  if auth.uid() is null then return jsonb_build_object('error','not_authenticated'); end if;
  if tenant is null then return jsonb_build_object('error','membership_revoked'); end if;
  if p_installation_id is null or length(trim(p_installation_id)) not between 1 and 200
     or p_token is null or length(trim(p_token)) not between 1 and 4096 or p_platform is distinct from 'android' then
    return jsonb_build_object('error','invalid_request'); end if;
  -- Rebinding is allowed only while registering the token possessed by this installation.
  delete from app_private.push_installations where token=p_token and installation_id<>p_installation_id;
  insert into app_private.push_installations(installation_id,user_id,tenant_id,token,platform)
    values(p_installation_id,auth.uid(),tenant,p_token,p_platform)
    on conflict(installation_id) do update set user_id=excluded.user_id,tenant_id=excluded.tenant_id,
      token=excluded.token,platform=excluded.platform,updated_at=now();
  return jsonb_build_object('ok',true);
end;
$function$;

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
                    and (r.delivered_at is not null or r.read_at is not null))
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
$function$;

drop function clinic_rpc_v5.f4_register_push_installation(text,text,text[],text);
drop function app_private.push_installation_live(app_private.push_installations);
drop function app_private.booking_event_booking(app_private.booking_events);
drop function app_private.booking_public_kind(text);
drop function app_private.booking_alert_facts(text,jsonb);
drop function app_private.booking_alert_kind(text,public.sync_rows,public.sync_rows);
drop table app_private.booking_push_secrets;
alter table app_private.push_installations drop column capabilities, drop column session_id;
alter table app_private.booking_events drop column snapshot;
notify pgrst, 'reload schema';
