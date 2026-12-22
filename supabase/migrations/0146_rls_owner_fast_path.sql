-- 02_rls_fast_path_owner (additive/reversible): policy + 2 views redefined with identical semantics.
drop policy if exists sync_rows_select on public.sync_rows;
create policy sync_rows_select on public.sync_rows
  for select to authenticated
  using (
    user_id = (select app_private.my_tenant())
    and (
      (select app_private.my_clinics()) is null
      or app_private.can_see_row(entity, id, clinic_id, payload)
    )
  );

create or replace view app_private.financial_sync_rows with (security_barrier = true) as
select s.user_id, s.entity, s.id, s.payload, s.clinic_id, s._hlc, s._deleted,
       s._origin, s.server_seq, s.updated_at, s.txid
  from public.sync_rows s
 where s.user_id = (select app_private.my_tenant())
   and (select app_private.member_has_permission('finance'))
   and (
     (select app_private.my_clinics()) is null
     or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload)
   );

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
