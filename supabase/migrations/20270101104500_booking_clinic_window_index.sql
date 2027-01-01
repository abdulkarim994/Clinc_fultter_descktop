-- Bootstrap reads one entity for the assigned clinics. On a cold device the
-- previous month index read all of the tenant's appointments before filtering.
set local lock_timeout='350ms';
create index if not exists sync_rows_booking_clinic_window_v9
  on public.sync_rows (user_id, entity, clinic_id)
  where not _deleted and entity in ('appointments','queue_patients');
