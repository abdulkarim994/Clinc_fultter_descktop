set local lock_timeout='3s';

-- Preserve partial evidence. Older code must never infer "zero" from null.
alter table app_private.backup_checks
  drop constraint backup_checks_recovery_evidence,
  add constraint backup_checks_check1 check (
    (recovered_at is null and elapsed_ms is null and unresolved_links is null)
    or (recovered_at is not null and recovered_at>=archived_at and elapsed_ms is not null and unresolved_links is not null)
  ) not valid;
