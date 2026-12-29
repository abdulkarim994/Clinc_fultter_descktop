set local lock_timeout='3s';

-- A runner may finish recovery but fail to publish its private metrics. A
-- verified timestamp and duration do not imply zero dangling references.
alter table app_private.backup_checks
  drop constraint backup_checks_check1,
  add constraint backup_checks_recovery_evidence check (
    (recovered_at is null and elapsed_ms is null and unresolved_links is null)
    or (recovered_at is not null and recovered_at>=archived_at and elapsed_ms is not null)
  );
