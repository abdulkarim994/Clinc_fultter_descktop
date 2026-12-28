-- Read-only, aggregate verification for ONE owner. Bind the email as $1
-- using a parameterized query. Never put an account identifier in this file.
-- A missing, ambiguous, deleted or member account yields no financial totals.
with matched as materialized (
  select u.id from auth.users u
  where lower(u.email) = lower(btrim($1::text)) and u.deleted_at is null
), owner_scope as materialized (
  select id, app_private.money_center_live_from(id, now()) as live_from
  from matched m where (select count(*) from matched) = 1
    and not exists (select from app_private.tenant_members t where t.user_id = m.id)
), activity as materialized (
  select distinct o.id, d.month
  from owner_scope o join public.sync_rows s on s.user_id = o.id
  cross join lateral (values (substr(s.payload->>'date',1,7)),
                             (substr(s.payload->>'incomeDate',1,7))) d(month)
  where s.entity in ('records','expenses','prosthetics') and not s._deleted
    and d.month ~ '^[12][0-9]{3}-(0[1-9]|1[0-2])$' and d.month < o.live_from
), due as materialized (
  select * from activity a where app_private.money_verified_month_activity(a.id,a.month)
), periods as materialized (
  select c.tenant_id, c.month, c.doctor_pct, c.calc_version
  from owner_scope o join app_private.money_month_close c on c.tenant_id = o.id
  where c.clinic_key = '*'
), checks as (
  select p.month, q.* from periods p cross join lateral (
    select count(*) as rows_checked,
           count(*) filter (where s.fields is distinct from r.fields) as mismatches
    from (select clinic_key, fields from app_private.money_month_close
           where tenant_id = p.tenant_id and month = p.month) s
    full join app_private.money_month_decimal(p.tenant_id,p.month,p.doctor_pct) r
      using (clinic_key)
  ) q where p.calc_version = 3
)
select (select count(*) from matched) as account_matches,
       exists(select from owner_scope) as owner_confirmed,
       (select count(*) from due) as due_periods,
       (select count(*) from due d where not exists (
          select from periods p where p.tenant_id = d.id and p.month = d.month
       )) as missing_periods,
       (select count(*) from periods where calc_version is distinct from 3) as older_versions,
       count(*) as periods_checked, sum(rows_checked) as rows_checked,
       sum(mismatches) as mismatches,
       (select count(*) from app_private.money_close_queue q join owner_scope o
          on q.tenant_id = o.id) as pending
from checks;
