-- ROLLBACK لـ0122 — الأصل حرفيّاً من pg_policies (قراءة 2026-10-22). لا تُطبَّق إلا للتراجع.
drop policy if exists sync_rows_select on public.sync_rows;
create policy sync_rows_select on public.sync_rows
  as permissive for select to public
  using ((user_id = ( SELECT auth.uid() AS uid)));

drop policy if exists sync_rows_insert on public.sync_rows;
create policy sync_rows_insert on public.sync_rows
  as permissive for insert to public
  with check ((user_id = ( SELECT auth.uid() AS uid)));

drop policy if exists sync_rows_update on public.sync_rows;
create policy sync_rows_update on public.sync_rows
  as permissive for update to public
  using ((user_id = ( SELECT auth.uid() AS uid)))
  with check ((user_id = ( SELECT auth.uid() AS uid)));

drop policy if exists applied_ops_rw on public.applied_ops;
create policy applied_ops_rw on public.applied_ops
  as permissive for all to public
  using ((user_id = ( SELECT auth.uid() AS uid)))
  with check ((user_id = ( SELECT auth.uid() AS uid)));
