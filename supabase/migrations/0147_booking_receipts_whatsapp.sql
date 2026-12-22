-- ============================================================================
-- 0147 — إشعارات الحجز بسلوك واتساب (المرحلة 3). additive فقط: لا حذف ولا تعديل لبيانات موجودة.
-- القرار 2: ✓✓ عند وصول الإشعار لحساب واحد على الأقل وتبقى؛ استلام/قراءة مستقلان لكل حساب.
-- ملاحظة: لا يغيّر متى يُنشأ حدث (booking_alert_signature كما هي)؛ التثبيت (sticky) يتم في العرض.
-- ============================================================================
set local lock_timeout = '5s';

alter table app_private.booking_events
  add column if not exists notify_kind text not null default 'created'
    check (notify_kind in ('created','rescheduled','moved','cancelled','updated'));

create table if not exists app_private.booking_event_recipients (
  event_id      uuid not null references app_private.booking_events on delete cascade,
  user_id       uuid not null references auth.users(id) on delete cascade,
  tenant_id     uuid not null references auth.users(id) on delete cascade,
  created_at    timestamptz not null default now(),
  delivered_at  timestamptz,
  delivered_via text check (delivered_via in ('realtime','push','inbox','read')),
  read_at       timestamptz,
  primary key (event_id, user_id)
);
create index if not exists booking_event_recipients_user_created on app_private.booking_event_recipients(user_id, created_at);
create index if not exists booking_event_recipients_unread
  on app_private.booking_event_recipients(user_id, created_at) where read_at is null;
alter table app_private.booking_event_recipients enable row level security;
revoke all on app_private.booking_event_recipients from public, anon, authenticated;

-- ترحيل الحالة التاريخية (idempotent)
insert into app_private.booking_event_recipients(event_id,user_id,tenant_id,created_at,delivered_at,delivered_via,read_at)
select e.event_id, u, e.tenant_id, e.created_at,
       coalesce(
         (select min(r.read_at) from app_private.booking_receipts r where r.event_id=e.event_id and r.user_id=u),
         (select max(o.received_at) from app_private.booking_delivery_outbox o where o.event_id=e.event_id and o.recipient_id=u)),
       case when exists(select 1 from app_private.booking_receipts r where r.event_id=e.event_id and r.user_id=u) then 'read'
            when exists(select 1 from app_private.booking_delivery_outbox o where o.event_id=e.event_id and o.recipient_id=u and o.received_at is not null) then 'push' end,
       (select min(r.read_at) from app_private.booking_receipts r where r.event_id=e.event_id and r.user_id=u)
  from app_private.booking_events e, unnest(e.recipient_ids) u
on conflict do nothing;

-- مزامنة من المسارات القديمة (العميل الحالي يستعمل mark_booking_event_read / mark_booking_push_received_batch)
create or replace function app_private.booking_recipient_sync_from_receipt()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update app_private.booking_event_recipients
     set read_at = coalesce(read_at, new.read_at),
         delivered_at = coalesce(delivered_at, new.read_at),
         delivered_via = coalesce(delivered_via, 'read')
   where event_id = new.event_id and user_id = new.user_id and (read_at is null or delivered_at is null);
  return new;
end $$;
create or replace function app_private.booking_recipient_sync_from_outbox()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.received_at is not null then
    update app_private.booking_event_recipients
       set delivered_at = coalesce(delivered_at, new.received_at), delivered_via = coalesce(delivered_via,'push')
     where event_id = new.event_id and user_id = new.recipient_id and delivered_at is null;
  end if;
  return new;
end $$;
drop trigger if exists booking_recipient_sync_receipt on app_private.booking_receipts;
create trigger booking_recipient_sync_receipt after insert on app_private.booking_receipts
  for each row execute function app_private.booking_recipient_sync_from_receipt();
drop trigger if exists booking_recipient_sync_outbox on app_private.booking_delivery_outbox;
create trigger booking_recipient_sync_outbox after insert or update of received_at on app_private.booking_delivery_outbox
  for each row execute function app_private.booking_recipient_sync_from_outbox();
revoke all on function app_private.booking_recipient_sync_from_receipt(), app_private.booking_recipient_sync_from_outbox() from public, anon, authenticated;

-- الالتقاط: نفس شروط الإنشاء السابقة بالضبط + نوع الإشعار + صفوف المستلمين + بث لحظي (محمي بـ exception كي لا يفشل أي كتابة مزامنة)
create or replace function app_private.booking_alert_capture()
returns trigger language plpgsql security definer set search_path = '' as $$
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
end $$;

-- ---------------------------------------------------------------------------
-- 3) حالة الحدث المجمّعة (للمالك) — لا تعتمد على حالة FCM
-- ---------------------------------------------------------------------------
create or replace function app_private.booking_event_status_json(e app_private.booking_events, p_reader uuid default null)
returns jsonb language sql stable security definer set search_path = '' as $$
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
$$;
revoke all on function app_private.booking_event_status_json(app_private.booking_events,uuid) from public,anon,authenticated;

-- ---------------------------------------------------------------------------
-- 4) RPCs للعميل
-- ---------------------------------------------------------------------------
-- 4.1 تأكيد التسليم: يُستدعى فور وصول الحدث لشاشة/قائمة الإشعارات على أي منصة
create or replace function public.ack_booking_events_delivered(p_event_ids uuid[], p_via text default 'realtime')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare acked jsonb;
begin
  if auth.uid() is null then return jsonb_build_object('error','not_authenticated'); end if;
  if cardinality(coalesce(p_event_ids,'{}'))>200 then return jsonb_build_object('error','too_many_events'); end if;
  if p_via not in ('realtime','push','inbox') then p_via := 'inbox'; end if;
  with upd as (
    update app_private.booking_event_recipients r
       set delivered_at = now(), delivered_via = p_via
      from app_private.booking_events e
     where e.event_id = r.event_id
       and r.event_id = any(p_event_ids)
       and r.user_id = auth.uid()
       and r.delivered_at is null
       and app_private.booking_event_access(e, auth.uid())
    returning r.event_id)
  select coalesce(jsonb_agg(event_id),'[]') into acked from upd;
  -- توافق: يملأ received_at في صندوق الدفع أيضاً
  update app_private.booking_delivery_outbox o set received_at = coalesce(o.received_at, now())
   where o.event_id = any(p_event_ids) and o.recipient_id = auth.uid();
  return jsonb_build_object('ok',true,'acked',acked);
end;
$$;

-- 4.2 القراءة: تضع read_at وتضمن delivered_at (القراءة تستلزم التسليم)
create or replace function public.mark_booking_event_read_v2(p_event_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare e app_private.booking_events; r app_private.booking_event_recipients; lbl text;
begin
  select * into e from app_private.booking_events where event_id=p_event_id;
  if not found or not app_private.booking_event_access(e,auth.uid()) or not(auth.uid()=any(e.recipient_ids)) then
    return jsonb_build_object('error','event_unavailable'); end if;
  update app_private.booking_event_recipients
     set read_at = coalesce(read_at, now()),
         delivered_at = coalesce(delivered_at, now()),
         delivered_via = coalesce(delivered_via, 'read')
   where event_id = e.event_id and user_id = auth.uid()
  returning * into r;
  -- توافق مع booking_receipts (تستخدمها دوال 0144 الحالية)
  select coalesce(nullif(m.label,''),u.email,'') into lbl
    from app_private.tenant_members m join auth.users u on u.id=m.user_id where m.user_id=auth.uid();
  insert into app_private.booking_receipts(event_id,user_id,revision,label)
  values(e.event_id,auth.uid(),e.revision,coalesce(lbl,'')) on conflict do nothing;
  return jsonb_build_object('ok',true,'event_id',e.event_id,'read_at',r.read_at,'delivered_at',r.delivered_at);
end;
$$;

-- 4.3 صندوق العيادة مع حالتي (مُسلَّم/مقروء) + ملخص الحجز لعرض القائمة دون نداء لكل عنصر
create or replace function public.get_clinic_booking_inbox_v2(
  p_before_seq bigint default null, p_after_seq bigint default null, p_limit integer default 30)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare lim integer := greatest(1, least(coalesce(p_limit,30),100)); result jsonb;
begin
  if auth.uid() is null then return jsonb_build_object('error','not_authenticated'); end if;
  if not exists(select 1 from app_private.tenant_members where user_id=auth.uid() and role='clinic' and active and revoked_at is null) then
    return jsonb_build_object('error','membership_revoked'); end if;
  select coalesce(jsonb_agg(x.j order by x.event_seq desc),'[]') into result from (
    select e.event_seq,
           app_private.booking_event_status_json(e, auth.uid())
           || jsonb_build_object(
                'my_delivered_at', r.delivered_at, 'my_read_at', r.read_at,
                'booking', (select app_private.project_member_payload(e.entity,e.booking_id,s.payload)
                              from public.sync_rows s
                             where s.user_id=e.tenant_id and s.entity=e.entity and s.id=e.booking_id and not s._deleted)
              ) as j
      from app_private.booking_event_recipients r
      join app_private.booking_events e on e.event_id = r.event_id
     where r.user_id = auth.uid()
       and (p_before_seq is null or e.event_seq < p_before_seq)
       and (p_after_seq  is null or e.event_seq > p_after_seq)
       and app_private.booking_event_access(e, auth.uid())
     order by e.event_seq desc
     limit lim) x;
  return jsonb_build_object('events', result,
    'unread', (select count(*) from app_private.booking_event_recipients r2
                 join app_private.booking_events e2 using(event_id)
                where r2.user_id=auth.uid() and r2.read_at is null
                  and app_private.booking_event_access(e2, auth.uid())));
end;
$$;

-- 4.4 حالة المالك لكل حجز (✓✓ تثبت): أعلى حالة بلغها أي حدث للحجز عبر تاريخه؛ حالة كل حساب تبقى مستقلة
create or replace function public.get_owner_booking_alerts_v2(p_entity text, p_booking_ids text[])
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare result jsonb;
begin
  if auth.uid() is null or exists(select 1 from app_private.tenant_members where user_id=auth.uid()) then
    return jsonb_build_object('error','forbidden_not_owner'); end if;
  if p_entity not in ('appointments','queue_patients') or cardinality(p_booking_ids)>500 then
    return jsonb_build_object('error','invalid_request'); end if;
  select coalesce(jsonb_agg(
           app_private.booking_event_status_json(l)
           || jsonb_build_object(
                'status', case when h.any_read then 'read' when h.any_delivered then 'delivered'
                               else app_private.booking_event_status_json(l)->>'status' end,
                'sticky_from_previous', (h.any_read or h.any_delivered)
                      and (app_private.booking_event_status_json(l)->>'status') in ('sent','delivered'),
                'history_recipients', h.per_account)),'[]'::jsonb)
    into result
    from app_private.booking_events l
    cross join lateral (
      select coalesce(bool_or(r.read_at is not null),false) any_read,
             coalesce(bool_or(r.delivered_at is not null),false) any_delivered,
             coalesce(jsonb_agg(jsonb_build_object('user_id',r.user_id,'event_id',r.event_id,
               'delivered_at',r.delivered_at,'read_at',r.read_at) order by r.created_at),'[]'::jsonb) per_account
        from app_private.booking_events p
        join app_private.booking_event_recipients r on r.event_id=p.event_id
       where p.tenant_id=l.tenant_id and p.entity=l.entity and p.booking_id=l.booking_id) h
   where l.event_id in (select distinct on (e.booking_id) e.event_id from app_private.booking_events e
                         where e.tenant_id=auth.uid() and e.entity=p_entity and e.booking_id=any(p_booking_ids)
                         order by e.booking_id, e.event_seq desc);
  return jsonb_build_object('events', result);
end $$;

revoke all on function public.ack_booking_events_delivered(uuid[],text), public.mark_booking_event_read_v2(uuid),
  public.get_clinic_booking_inbox_v2(bigint,bigint,integer), public.get_owner_booking_alerts_v2(text,text[]) from public, anon;
grant execute on function public.ack_booking_events_delivered(uuid[],text), public.mark_booking_event_read_v2(uuid),
  public.get_clinic_booking_inbox_v2(bigint,bigint,integer), public.get_owner_booking_alerts_v2(text,text[]) to authenticated;

-- 5) بث لحظي للمالك عند تغيّر التسليم/القراءة لأي حساب
create or replace function app_private.booking_recipient_owner_broadcast()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op='UPDATE' and old.delivered_at is not distinct from new.delivered_at
     and old.read_at is not distinct from new.read_at then return new; end if;
  begin perform app_private.broadcast_booking_owner_change(new.event_id); exception when others then null; end;
  return new;
end $$;
drop trigger if exists booking_recipient_owner_broadcast on app_private.booking_event_recipients;
create trigger booking_recipient_owner_broadcast after update of delivered_at, read_at on app_private.booking_event_recipients
  for each row execute function app_private.booking_recipient_owner_broadcast();
revoke all on function app_private.booking_recipient_owner_broadcast() from public,anon,authenticated;

drop policy if exists booking_alert_clinic_inbox_read on realtime.messages;
create policy booking_alert_clinic_inbox_read on realtime.messages
  for select to authenticated
  using (extension='broadcast' and topic='clinic-inbox:'||(select auth.uid())::text);

-- 6) الدفع: لا تُلغِ مستلماً لأن حساباً آخر قرأ؛ تخطَّ فقط من استلم/قرأ هو نفسه
create or replace function public.claim_booking_push_outbox(p_limit integer default 50, p_lease_seconds integer default 120)
returns jsonb language plpgsql security definer set search_path = '' as $$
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
$$;

-- إطلاق فوري للمرسل (cron كل 30ث يبقى مكنسة احتياطية)
create or replace function app_private.kick_booking_push_sender()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  begin
  perform net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name='booking_push_url') || '/functions/v1/booking-push-sender',
    headers := jsonb_build_object(
      'Content-Type','application/json',
      'Authorization','Bearer '||(select decrypted_secret from vault.decrypted_secrets where name='booking_push_service_role'),
      'apikey',(select decrypted_secret from vault.decrypted_secrets where name='booking_push_apikey'),
      'x-booking-push-secret',(select decrypted_secret from vault.decrypted_secrets where name='booking_push_worker_secret')),
    body := '{}'::jsonb, timeout_milliseconds := 20000);
  exception when others then null;  -- لا يفشل إدراج الصندوق
  end;
  return null;
end; $$;
drop trigger if exists booking_outbox_kick_sender on app_private.booking_delivery_outbox;
create trigger booking_outbox_kick_sender
  after insert on app_private.booking_delivery_outbox
  for each statement execute function app_private.kick_booking_push_sender();
revoke all on function app_private.kick_booking_push_sender() from public,anon,authenticated;

