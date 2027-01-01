-- Device-specific key. Never placed in an FCM payload, public view or logs.
set local lock_timeout='1s';
alter table app_private.push_installations add column if not exists notice_key text,
  add column if not exists notice_session uuid;
revoke all on app_private.push_installations from public,anon,authenticated;
create or replace function public.register_booking_device_v10(
  p_installation_id text,p_token text,p_notice_key text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; actor uuid:=auth.uid(); sid uuid:=(auth.jwt()->>'session_id')::uuid;
begin
  perform clinic_rpc_v5.require_session();
  if sid is null or actor is null or p_installation_id is null or p_installation_id !~ '^v10_[A-Za-z0-9_-]{16,180}$'
    or p_notice_key is null or p_notice_key !~ '^[A-Za-z0-9+/]{43}=$'
    or not exists(select 1 from auth.sessions s where s.user_id=actor and s.id=sid
       and (s.not_after is null or s.not_after>now()))
    or not exists(select 1 from app_private.tenant_members m where m.user_id=actor
       and m.role='clinic' and m.active and m.revoked_at is null) then
      return jsonb_build_object('error','invalid_registration'); end if;
  result:=clinic_rpc_v5.f3_register_push_installation(p_installation_id,p_token,'android');
  if result->>'ok'='true' then
    update app_private.push_installations set notice_key=p_notice_key,notice_session=sid
      where installation_id=p_installation_id and user_id=actor;
  end if;
  return result;
end $$;
revoke all on function public.register_booking_device_v10(text,text,text) from public,anon;
grant execute on function public.register_booking_device_v10(text,text,text) to authenticated;

CREATE OR REPLACE FUNCTION public.claim_booking_push_outbox(p_limit integer DEFAULT 50, p_lease_seconds integer DEFAULT 120)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare o app_private.booking_delivery_outbox; e app_private.booking_events; targets jsonb; info jsonb; zone_name text; claimed jsonb:='[]'; lease uuid;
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
    select s.payload into info from public.sync_rows s
      where s.user_id=e.tenant_id and s.entity=e.entity and s.id=e.booking_id
        and s.clinic_id=e.clinic_id and not s._deleted;
    select zone into zone_name from app_private.clinic_close_zones where tenant_id=e.tenant_id
      and clinic_key in ('*','c:'||e.clinic_id) order by (clinic_key='*') limit 1;
    if info is null or info->>'date' is distinct from
       to_char(now() at time zone coalesce(zone_name,'Africa/Tripoli'),'YYYY-MM-DD')
       or (e.notify_kind='cancelled') is distinct from
          (coalesce(case when e.entity='queue_patients' then info->>'state' else info->>'status' end,'')='cancelled')
       or coalesce(info->>'state',info->>'status','') in ('completed','done','no_show','archived')
       or (e.notify_kind<>'cancelled' and nullif(info->>'archivedOn','') is not null) then
      update app_private.booking_delivery_outbox set state='failed',error_code='not_needed',
        lease_token=null,lease_until=null where outbox_id=o.outbox_id;
      continue;
    end if;
    select coalesce(jsonb_agg(jsonb_build_object('installation_id',i.installation_id,'token',i.token)
        || case when left(i.installation_id,4)='v10_' then jsonb_build_object(
          'notice_key',i.notice_key,'notice',jsonb_build_object(
            'name',left(coalesce(nullif(btrim(info->>'patient_name'),''),info->>'name',''),72),
            'service',left(coalesce(info->>'service',''),96),
            'time',left(coalesce(nullif(info->>'time',''),info->>'est_time',''),8),
            'expires',extract(epoch from least(now()+interval '5 minutes',
               (date_trunc('day',now() at time zone coalesce(zone_name,'Africa/Tripoli'))+interval '1 day')
               at time zone coalesce(zone_name,'Africa/Tripoli')))::bigint))
        else '{}'::jsonb end),'[]') into targets
      from app_private.push_installations i where i.user_id=o.recipient_id and i.tenant_id=e.tenant_id
      and (left(i.installation_id,4)<>'v10_' or (i.notice_key is not null and exists(
         select 1 from auth.sessions a where a.id=i.notice_session and a.user_id=i.user_id
         and (a.not_after is null or a.not_after>now()))));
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
