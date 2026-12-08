-- Immutable booking alerts; private storage, session-bound RPCs and leased sender.
-- Accepted sync_rows writes run this trigger in the same apply_changes transaction.
begin;
set local lock_timeout = '5s';

create table app_private.booking_events (
  event_id uuid primary key default gen_random_uuid(),
  event_seq bigint generated always as identity unique,
  tenant_id uuid not null references auth.users(id) on delete cascade,
  entity text not null check (entity in ('appointments','queue_patients')),
  booking_id text not null,
  clinic_id text not null,
  revision bigint not null check (revision > 0),
  recipient_ids uuid[] not null,
  created_at timestamptz not null default now(),
  unique (tenant_id, entity, booking_id, revision)
);
create index booking_events_latest on app_private.booking_events(tenant_id, entity, booking_id, event_seq desc);
create index booking_events_recipients on app_private.booking_events using gin(recipient_ids);

create table app_private.booking_receipts (
  event_id uuid not null references app_private.booking_events on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  revision bigint not null,
  label text not null,
  read_at timestamptz not null default now(),
  primary key(event_id, user_id)
);
create table app_private.booking_delivery_outbox (
  outbox_id uuid primary key default gen_random_uuid(),
  event_id uuid not null references app_private.booking_events on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  generation integer not null default 0,
  state text not null default 'pending' check (state in ('pending','leased','sent','retry','failed')),
  attempts integer not null default 0,
  available_at timestamptz not null default now(),
  lease_until timestamptz,
  lease_token uuid,
  error_code text,
  created_at timestamptz not null default now(),
  completed_at timestamptz,
  unique(event_id, recipient_id, generation)
);
create index booking_outbox_claim on app_private.booking_delivery_outbox(available_at, created_at)
  where state in ('pending','retry','leased');
create table app_private.push_installations (
  installation_id text primary key check(length(installation_id) between 1 and 200),
  user_id uuid not null references auth.users(id) on delete cascade,
  tenant_id uuid not null references auth.users(id) on delete cascade,
  token text not null unique check(length(token) between 1 and 4096),
  platform text not null check(platform = 'android'),
  updated_at timestamptz not null default now()
);
create index push_installations_user on app_private.push_installations(user_id, tenant_id);

alter table app_private.booking_events enable row level security;
alter table app_private.booking_receipts enable row level security;
alter table app_private.booking_delivery_outbox enable row level security;
alter table app_private.push_installations enable row level security;
revoke all on app_private.booking_events, app_private.booking_receipts,
  app_private.booking_delivery_outbox, app_private.push_installations from public, anon, authenticated;

-- Only business fields participate. Queue estimates are meaningful when manual.
create function app_private.booking_alert_signature(p_entity text, p jsonb)
returns jsonb language sql immutable set search_path = '' as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'patient_id',p->'patient_id','patient_name',p->'patient_name','name',p->'name',
    'phone',p->'phone','date',p->'date','time',p->'time',
    'clinic',p->'clinic','clinic_id',p->'clinic_id','service',p->'service',
    'service_id',p->'service_id','type',p->'type','notes',p->'notes',
    'status',p->'status','state',p->'state','period',p->'period',
    'durationMin',p->'durationMin','duration',p->'duration',
    'est_manual',case when p_entity='queue_patients' then coalesce(p->'est_manual','0'::jsonb) end,
    'est_time',case when p_entity='queue_patients' and p->>'est_manual' in ('1','true') then p->'est_time' end
  ));
$$;

create function app_private.booking_alert_capture()
returns trigger language plpgsql security definer set search_path = '' as $$
declare recipients uuid[]; eid uuid;
begin
  -- auth.uid is the verified actor; members/admins never impersonate the owner.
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
  select coalesce(array_agg(m.user_id order by m.user_id),'{}'::uuid[]) into recipients
    from app_private.tenant_members m
    join app_private.member_clinics c on c.user_id=m.user_id and c.clinic_id=new.clinic_id
   where m.tenant_id=new.user_id and m.role='clinic' and m.active and m.revoked_at is null;
  insert into app_private.booking_events(tenant_id,entity,booking_id,clinic_id,revision,recipient_ids)
  values(new.user_id,new.entity,new.id,new.clinic_id,new.server_seq,recipients)
  on conflict(tenant_id,entity,booking_id,revision) do nothing returning event_id into eid;
  if eid is not null then
    insert into app_private.booking_delivery_outbox(event_id,recipient_id)
    select eid, u from unnest(recipients) u;
  end if;
  return new;
end;
$$;
create trigger booking_alert_after_accept after insert or update on public.sync_rows
  for each row execute function app_private.booking_alert_capture();

-- Checks both original event scope and current booking scope. No JWT role/clinic claims.
create function app_private.booking_event_access(e app_private.booking_events, p_uid uuid)
returns boolean language sql stable security definer set search_path = '' as $$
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
$$;

create function app_private.booking_event_json(e app_private.booking_events, p_reader uuid default null)
returns jsonb language sql stable security definer set search_path = '' as $$
 select jsonb_build_object('event_id',e.event_id,'entity',e.entity,'booking_id',e.booking_id,
   'clinic_id',e.clinic_id,'revision',e.revision,'created_at',e.created_at,
   'read_by',coalesce((select jsonb_agg(to_jsonb(r) order by r.read_at,r.user_id)
     from app_private.booking_receipts r where r.event_id=e.event_id
       and (p_reader is null or r.user_id=p_reader)),'[]'::jsonb),
   'delivery_state',coalesce((select o.state from app_private.booking_delivery_outbox o
     where o.event_id=e.event_id and (p_reader is null or o.recipient_id=p_reader)
     order by o.generation desc, o.created_at desc, o.outbox_id limit 1),'no_token'));
$$;

create function public.get_clinic_booking_inbox(p_after text default null, p_limit integer default 50)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare lim integer:=greatest(1,least(coalesce(p_limit,50),100)); result jsonb; cursor_value bigint;
begin
  if auth.uid() is null then return jsonb_build_object('error','not_authenticated'); end if;
  if not exists(select 1 from app_private.tenant_members where user_id=auth.uid() and role='clinic' and active and revoked_at is null) then
    return jsonb_build_object('error','membership_revoked'); end if;
  if p_after is not null and (p_after !~ '^[0-9]{1,18}$') then
    return jsonb_build_object('error','invalid_cursor'); end if;
  with page as (
    select e.* from app_private.booking_events e
     where auth.uid()=any(e.recipient_ids) and app_private.booking_event_access(e,auth.uid())
       and (p_after is null or e.event_seq<p_after::bigint)
     order by e.event_seq desc limit lim
  ) select coalesce(jsonb_agg(app_private.booking_event_json(page,auth.uid()) order by event_seq desc),'[]'::jsonb),
      case when count(*)=lim then min(event_seq) end into result,cursor_value from page;
  return jsonb_build_object('events',result,'next_cursor',cursor_value::text);
end;
$$;

create function public.get_booking_event_details(p_event_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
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
$$;

create function public.mark_booking_event_read(p_event_id uuid, p_revision bigint)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare e app_private.booking_events; receipt app_private.booking_receipts; reader_label text;
begin
  -- Shared lock serializes receipts with the owner's resend decision.
  select * into e from app_private.booking_events where event_id=p_event_id for update;
  if not found or not app_private.booking_event_access(e,auth.uid()) or not(auth.uid()=any(e.recipient_ids)) then
    return jsonb_build_object('error','event_unavailable'); end if;
  -- A receipt is written only after the current booking still exists; the
  -- historical event's clinic/recipient snapshot remains stable for a move.
  if not exists (select 1 from public.sync_rows s where s.user_id=e.tenant_id
    and s.entity=e.entity and s.id=e.booking_id and not s._deleted) then
    return jsonb_build_object('error','event_unavailable'); end if;
  if p_revision is distinct from e.revision then return jsonb_build_object('error','revision_mismatch'); end if;
  select coalesce(nullif(m.label,''),u.email,'') into reader_label
    from app_private.tenant_members m join auth.users u on u.id=m.user_id where m.user_id=auth.uid();
  insert into app_private.booking_receipts(event_id,user_id,revision,label)
    values(e.event_id,auth.uid(),e.revision,coalesce(reader_label,'')) on conflict do nothing;
  select * into receipt from app_private.booking_receipts where event_id=e.event_id and user_id=auth.uid();
  return to_jsonb(receipt);
end;
$$;

create function public.get_owner_booking_alerts(p_entity text, p_booking_ids text[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare result jsonb;
begin
  if auth.uid() is null or exists(select 1 from app_private.tenant_members where user_id=auth.uid()) then
    return jsonb_build_object('error','forbidden_not_owner'); end if;
  if p_entity not in ('appointments','queue_patients') or cardinality(p_booking_ids)>500 then
    return jsonb_build_object('error','invalid_request'); end if;
  select coalesce(jsonb_agg(app_private.booking_event_json(latest)),'[]'::jsonb) into result from (
    select distinct on (booking_id) e.* from app_private.booking_events e
    where tenant_id=auth.uid() and entity=p_entity and booking_id=any(p_booking_ids)
    order by booking_id,event_seq desc) latest;
  return jsonb_build_object('events',result);
end;
$$;

create function public.resend_booking_event(p_event_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare e app_private.booking_events; last_attempt timestamptz; next_generation integer; inserted integer;
begin
  if auth.uid() is null or exists(select 1 from app_private.tenant_members where user_id=auth.uid()) then
    return jsonb_build_object('error','forbidden_not_owner'); end if;
  select * into e from app_private.booking_events where event_id=p_event_id and tenant_id=auth.uid() for update;
  if not found then return jsonb_build_object('error','event_unavailable'); end if;
  if exists(select 1 from app_private.booking_events newer where newer.tenant_id=e.tenant_id
    and newer.entity=e.entity and newer.booking_id=e.booking_id and newer.event_seq>e.event_seq) then
    return jsonb_build_object('error','event_unavailable'); end if;
  if exists(select 1 from app_private.booking_receipts where event_id=e.event_id) then
    return jsonb_build_object('error','already_read'); end if;
  select max(created_at),coalesce(max(generation),-1)+1 into last_attempt,next_generation
    from app_private.booking_delivery_outbox where event_id=e.event_id;
  if last_attempt>now()-interval '60 seconds' then
    return jsonb_build_object('error','resend_cooldown','retry_after_seconds',
      greatest(1,ceil(extract(epoch from last_attempt+interval '60 seconds'-now()))::integer)); end if;
  -- One pending attempt per recipient; invalidate an old lease before resending.
  update app_private.booking_delivery_outbox set state='failed',error_code='superseded',lease_token=null,lease_until=null
    where event_id=e.event_id and state in ('pending','retry','leased');
  insert into app_private.booking_delivery_outbox(event_id,recipient_id,generation)
  select e.event_id,u,next_generation from unnest(e.recipient_ids) u
    where app_private.booking_event_access(e,u);
  get diagnostics inserted=row_count;
  if inserted=0 then return jsonb_build_object('error','no_active_recipients'); end if;
  return jsonb_build_object('ok',true,'attempts_added',inserted);
end;
$$;

create function public.register_push_installation(p_installation_id text,p_token text,p_platform text default 'android')
returns jsonb language plpgsql security definer set search_path = '' as $$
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
$$;
create function public.unregister_push_installation(p_installation_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then return jsonb_build_object('error','not_authenticated'); end if;
  -- Revoked members can still remove their own token on logout.
  delete from app_private.push_installations where installation_id=p_installation_id and user_id=auth.uid();
  return jsonb_build_object('ok',true);
end;
$$;

-- The Edge sender uses only these service-role RPCs. Payload has opaque event ID
-- and installation tokens, never booking/clinical content. Leases survive crashes.
create function public.claim_booking_push_outbox(p_limit integer default 50,p_lease_seconds integer default 120)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o app_private.booking_delivery_outbox; e app_private.booking_events; targets jsonb; claimed jsonb:='[]'; lease uuid;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise insufficient_privilege; end if;
  for o in select * from app_private.booking_delivery_outbox
    where (state in ('pending','retry') and available_at<=now()) or (state='leased' and lease_until<=now())
    order by available_at,created_at for update skip locked limit greatest(1,least(coalesce(p_limit,50),100)) loop
    select * into e from app_private.booking_events where event_id=o.event_id;
    if not app_private.booking_event_access(e,o.recipient_id)
       or exists(select 1 from app_private.booking_receipts where event_id=e.event_id)
       or exists(select 1 from app_private.booking_events n where n.tenant_id=e.tenant_id
          and n.entity=e.entity and n.booking_id=e.booking_id and n.event_seq>e.event_seq) then
      update app_private.booking_delivery_outbox set state='failed',error_code='event_inactive',lease_token=null,lease_until=null where outbox_id=o.outbox_id;
      continue;
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('installation_id',i.installation_id,'token',i.token)),'[]') into targets
      from app_private.push_installations i where i.user_id=o.recipient_id and i.tenant_id=e.tenant_id;
    if jsonb_array_length(targets)=0 then
      update app_private.booking_delivery_outbox set state='retry',error_code='no_token',available_at=now()+interval '15 minutes',lease_token=null,lease_until=null where outbox_id=o.outbox_id;
      continue;
    end if;
    lease:=gen_random_uuid();
    update app_private.booking_delivery_outbox set state='leased',attempts=attempts+1,lease_token=lease,
      lease_until=now()+make_interval(secs=>greatest(30,least(coalesce(p_lease_seconds,120),600))),error_code=null where outbox_id=o.outbox_id;
    claimed:=claimed||jsonb_build_array(jsonb_build_object('outbox_id',o.outbox_id,'event_id',e.event_id,
      'lease_token',lease,'attempt',o.attempts+1,'installations',targets));
  end loop;
  return jsonb_build_object('jobs',claimed);
end;
$$;

create function public.complete_booking_push_outbox(p_outbox_id uuid,p_lease_token uuid,p_state text,
  p_error_code text default null,p_invalid_tokens text[] default '{}')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o app_private.booking_delivery_outbox;
begin
  if coalesce(auth.role(),'')<>'service_role' then raise insufficient_privilege; end if;
  if p_state not in ('sent','retry','failed') or p_state is null then
    return jsonb_build_object('error','invalid_state'); end if;
  select * into o from app_private.booking_delivery_outbox where outbox_id=p_outbox_id for update;
  if not found or o.state<>'leased' or o.lease_token is distinct from p_lease_token or o.lease_until<=now() then
    return jsonb_build_object('error','stale_lease'); end if;
  delete from app_private.push_installations where user_id=o.recipient_id and token=any(p_invalid_tokens);
  update app_private.booking_delivery_outbox set state=case when p_state='retry' and o.attempts>=8 then 'failed' else p_state end,
    lease_token=null,lease_until=null,completed_at=case when p_state='sent' then now() end,
    error_code=case when p_error_code ~ '^[a-z0-9_/-]{1,80}$' then p_error_code else null end,
    available_at=now()+make_interval(secs=>least(3600,30*power(2,least(o.attempts,7))::integer))
    where outbox_id=o.outbox_id;
  return jsonb_build_object('ok',true);
end;
$$;

-- Revoke default PUBLIC function execute, including helper functions.
revoke all on function app_private.booking_alert_signature(text,jsonb),app_private.booking_alert_capture(),
  app_private.booking_event_access(app_private.booking_events,uuid),
  app_private.booking_event_json(app_private.booking_events,uuid) from public,anon,authenticated;
revoke all on function public.get_clinic_booking_inbox(text,integer),public.get_booking_event_details(uuid),
  public.mark_booking_event_read(uuid,bigint),public.get_owner_booking_alerts(text,text[]),
  public.resend_booking_event(uuid),public.register_push_installation(text,text,text),
  public.unregister_push_installation(text) from public,anon;
grant execute on function public.get_clinic_booking_inbox(text,integer),public.get_booking_event_details(uuid),
  public.mark_booking_event_read(uuid,bigint),public.get_owner_booking_alerts(text,text[]),
  public.resend_booking_event(uuid),public.register_push_installation(text,text,text),
  public.unregister_push_installation(text) to authenticated;
revoke all on function public.claim_booking_push_outbox(integer,integer),
  public.complete_booking_push_outbox(uuid,uuid,text,text,text[]) from public,anon,authenticated;
grant execute on function public.claim_booking_push_outbox(integer,integer),
  public.complete_booking_push_outbox(uuid,uuid,text,text,text[]) to service_role;
commit;
