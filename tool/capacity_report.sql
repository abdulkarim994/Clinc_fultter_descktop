-- Run as project administrator. Sizes only, without row bodies, path names,
-- tenant identifiers, credentials or free-form cron messages.
select checked_at, level, database_bytes, budget_bytes,
       round(100.0 * database_bytes / budget_bytes, 2) as percent_of_budget,
       object_count, object_bytes
from app_private.clinic_capacity;

-- Roll partition children up to the parent; count TOAST once, via pg_table_size.
with sizes as (
  select coalesce(pg_partition_root(relid), relid::regclass) as root,
         pg_table_size(relid) as data_bytes, pg_indexes_size(relid) as index_bytes
  from pg_stat_user_tables
)
select root::text as relation, sum(data_bytes) as data_bytes,
       sum(index_bytes) as index_bytes, sum(data_bytes + index_bytes) as bytes
from sizes
group by grouping sets ((root), ())
order by bytes desc limit 16;

select count(*) as xray_rows, sum(pg_column_size(payload)) as payload_bytes
from public.sync_rows where entity='xrays' and not _deleted;

select j.active, d.status, count(*) as runs, sum(octet_length(d.return_message)) as message_bytes
from cron.job_run_details d left join cron.job j using (jobid)
group by j.active, d.status order by message_bytes desc nulls last;
