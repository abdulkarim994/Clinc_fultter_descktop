-- Preserve the public projection's columns, OID and access contract. Clients
-- may read only a tenant-filtered projection, never the base sync_rows table.
set local lock_timeout = '3s';
create or replace view app_private.clinic_projection_v1 with (security_barrier=true) as
select s.user_id,s.entity,s.id,
       case when (select app_private.my_clinics()) is null then coalesce(s.payload,'{}'::jsonb)
            else app_private.project_member_payload(s.entity,s.id,s.payload) end as payload,
       s.clinic_id,s._hlc,s._deleted,s._origin,s.server_seq,s.updated_at,s.txid
  from public.sync_rows s
 where s.user_id = (select app_private.my_tenant())
   and ((select app_private.my_clinics()) is null
        or app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload));
revoke all on app_private.clinic_projection_v1 from public,anon,authenticated;
grant select on app_private.clinic_projection_v1 to authenticated,service_role;

create or replace view public.member_sync_rows
with (security_invoker=true,security_barrier=true) as
select user_id,entity,id,payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid
from app_private.clinic_projection_v1;
revoke all on public.member_sync_rows from public,anon,authenticated;
grant select on public.member_sync_rows to authenticated;
alter function app_private.money_audit_immutable() set search_path = '';

-- R2 has tenant-wide keys. A clinic-only grant cannot safely scope a photo
-- by clinic. The worker obtains a fresh, session-bound decision on each
-- request, including thumbnails and deletes. No tenant argument is accepted.
create or replace function app_private.xray_access_v1()
returns jsonb language plpgsql stable security definer set search_path = '' as $fn$
declare
  actor uuid := auth.uid();
  tenant uuid := app_private.my_tenant();
  sid text := auth.jwt()->>'session_id';
  valid_plan boolean;
  enforced boolean;
begin
  if actor is null or tenant is null or sid is null
     or not exists (select from auth.sessions s where s.id=sid::uuid and s.user_id=actor
       and (s.not_after is null or s.not_after>now()))
     or app_private.my_clinics() is not null
     or not app_private.member_has_permission('xrays')
     or exists (select from public.subscriptions s where s.user_id in (actor,tenant)
                and s.status in ('frozen','banned')) then
    return jsonb_build_object('read',false,'write',false);
  end if;
  select coalesce((select (c.value->>'enforce')::boolean from app_private.config c
                   where c.key='gate'),false) into enforced;
  select exists(select from public.subscriptions s where s.user_id=tenant
                and s.status in ('trial','active')
                and (s.expires_at is null or s.expires_at>now())) into valid_plan;
  return jsonb_build_object('actor',actor,'tenant_id',tenant,'read',true,
                            'write',not enforced or valid_plan);
end $fn$;
revoke all on function app_private.xray_access_v1() from public,anon,authenticated;
grant execute on function app_private.xray_access_v1() to authenticated;
create or replace function public.xray_access_v1() returns jsonb
language sql stable security invoker set search_path = ''
as $$select app_private.xray_access_v1()$$;
revoke all on function public.xray_access_v1() from public,anon,authenticated;
grant execute on function public.xray_access_v1() to authenticated;
notify pgrst,'reload schema';
