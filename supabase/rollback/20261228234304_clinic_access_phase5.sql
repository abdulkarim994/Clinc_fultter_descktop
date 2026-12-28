-- Restore the 0146 view before removing its dependency. Restore the prior
-- worker first. No user data is changed.
set local lock_timeout = '3s';
create or replace view public.member_sync_rows with (security_barrier = true) as
select s.user_id, s.entity, s.id,
       case when (select app_private.my_clinics()) is null then coalesce(s.payload,'{}'::jsonb)
            else app_private.project_member_payload(s.entity, s.id, s.payload) end as payload,
       s.clinic_id, s._hlc, s._deleted, s._origin, s.server_seq, s.updated_at, s.txid
  from public.sync_rows s
 where s.user_id = (select app_private.my_tenant())
   and (
     (select app_private.my_clinics()) is null
     or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload)
   );
alter view public.member_sync_rows reset (security_invoker);
drop view if exists app_private.clinic_projection_v1;
drop function if exists public.xray_access_v1();
drop function if exists app_private.xray_access_v1();
notify pgrst,'reload schema';
