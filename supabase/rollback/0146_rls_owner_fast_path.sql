-- rollback 02: restore the exact previous definitions (captured live 2026-12-22 before apply)
drop policy if exists sync_rows_select on public.sync_rows;
create policy sync_rows_select on public.sync_rows
  for select to authenticated
  using ((user_id = (select app_private.my_tenant() as my_tenant)) and app_private.can_see_row(entity, id, clinic_id, payload));

create or replace view app_private.financial_sync_rows with (security_barrier = true) as
select user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin, server_seq, updated_at, txid
  from public.sync_rows s
 where user_id = (select app_private.my_tenant() as my_tenant)
   and app_private.member_has_permission('finance'::text)
   and app_private.can_see_row(entity, id, clinic_id, payload);

create or replace view public.member_sync_rows with (security_barrier = true) as
select user_id, entity, id,
       app_private.project_member_payload(entity, id, payload) as payload,
       clinic_id, _hlc, _deleted, _origin, server_seq, updated_at, txid
  from public.sync_rows s
 where user_id = (select app_private.my_tenant() as my_tenant)
   and app_private.can_see_row(entity, id, clinic_id, payload);
