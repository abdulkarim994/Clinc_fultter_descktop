-- Read-only. Run as project administrator. No command text or patient data.
select pg_database_size(current_database()) as database_bytes,
       current_setting('transaction_read_only') as current_session_read_only;

with recursive relations(root, rel) as (
  select oid, oid from pg_class where oid in (
    'public.sync_rows'::regclass, 'app_private.patient_directory'::regclass,
    'public.applied_ops'::regclass, 'net._http_response'::regclass,
    'cron.job_run_details'::regclass
  )
  union all
  select root, i.inhrelid from relations r join pg_inherits i on i.inhparent=r.rel
)
select root::regclass as relation,
       round(sum(pg_table_size(rel))/1048576,2) as table_mib,
       round(sum(pg_indexes_size(rel))/1048576,2) as indexes_mib
from relations group by root order by 2 desc;

select j.jobname, count(*) as runs,
       count(*) filter(where start_time > now()-interval '24 hours') as runs_last_day,
       sum(pg_column_size(r)) as row_bytes
from cron.job_run_details r left join cron.job j using(jobid)
group by j.jobname order by 2 desc;
select count(*) as responses, sum(pg_column_size(r)) as row_bytes
from net._http_response r;
