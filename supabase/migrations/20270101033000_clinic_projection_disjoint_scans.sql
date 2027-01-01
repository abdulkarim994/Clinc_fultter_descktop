-- Disjoint index scans avoid a tenant-wide OR scan, including on cold caches.
-- Keep the permission gate and masked payload inside the security barrier.
-- Narrow the candidate set before invoking per-row SECURITY DEFINER functions.
set local lock_timeout='3s';
create or replace view app_private.clinic_projection_v1 with (security_barrier=true) as
 select user_id,entity,id,coalesce(payload,'{}'::jsonb) as payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid
 from public.sync_rows s
 where user_id=(select app_private.my_tenant()) and (select app_private.my_clinics()) is null
 union all
 select user_id,entity,id,app_private.project_member_payload(entity,id,payload),clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid
 from public.sync_rows s
 where user_id=(select app_private.my_tenant()) and (select app_private.my_clinics()) is not null
 and s.entity in ('settings','patients')
 and case when s.entity in ('settings','patients') then app_private.can_see_row(entity,id,clinic_id,payload) else false end
 union all
 select user_id,entity,id,app_private.project_member_payload(entity,id,payload),clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid
 from public.sync_rows s
 where user_id=(select app_private.my_tenant()) and (select app_private.my_clinics()) is not null
 and s.entity not in ('settings','patients') and s.clinic_id=any((select app_private.my_clinics())::text[])
 and case when s.entity not in ('settings','patients') and s.clinic_id=any((select app_private.my_clinics())::text[]) then app_private.can_see_row(entity,id,clinic_id,payload) else false end;
