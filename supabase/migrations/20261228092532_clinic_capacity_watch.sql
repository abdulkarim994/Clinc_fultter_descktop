-- Operational metadata only. One current reading, no patient or user identifiers.
-- 500 decimal MB is a conservative Free-plan threshold, independent of the
-- physical disk, WAL and the organisation-wide Storage allowance.
create table if not exists app_private.clinic_capacity (
  singleton boolean primary key default true check (singleton),
  budget_bytes bigint not null default 500000000 check (budget_bytes > 0),
  database_bytes bigint,
  object_bytes bigint,
  object_count bigint,
  level smallint check (level in (0,70,85,95)),
  checked_at timestamptz
);
alter table app_private.clinic_capacity enable row level security;
revoke all on app_private.clinic_capacity from public, anon, authenticated, service_role;
insert into app_private.clinic_capacity(singleton) values (true) on conflict do nothing;

create or replace function app_private.check_clinic_capacity()
returns void language plpgsql security invoker set search_path = '' as $$
declare
  used bigint;
  budget bigint;
  previous smallint;
  severity smallint;
  total_objects bigint;
  bytes bigint;
begin
  select budget_bytes, level into strict budget, previous
    from app_private.clinic_capacity where singleton for update;
  used := pg_database_size(current_database());
  severity := case
    when used >= budget * 0.95 then 95
    when used >= budget * 0.85 then 85
    when used >= budget * 0.70 then 70
    else 0 end;
  select count(*), coalesce(sum(case when (metadata->>'size') ~ '^[0-9]{1,18}$'
    then (metadata->>'size')::bigint end), 0)
    into total_objects, bytes from storage.objects;
  update app_private.clinic_capacity
    set database_bytes=used, object_count=total_objects, object_bytes=bytes,
        level=severity, checked_at=clock_timestamp() where singleton;
  if severity > coalesce(previous, 0) then
    raise warning 'Clinic database capacity crossed % percent (% of % bytes)', severity, used, budget;
  end if;
end;
$$;
revoke all on function app_private.check_clinic_capacity() from public, anon, authenticated, service_role;
select app_private.check_clinic_capacity();
-- Named job is updated in place by pg_cron on reapplication by the same owner.
select cron.schedule('clinic-capacity-daily', '17 2 * * *',
                     'select app_private.check_clinic_capacity()');
