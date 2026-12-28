-- Read-only, aggregate output only. Compare all v3 keys at the stored rate.
with periods as materialized (
 select c.tenant_id,c.month,c.doctor_pct from app_private.money_month_close c where c.clinic_key='*' and c.calc_version=3
), check_fields as (
 select p.month, q.* from periods p cross join lateral (
 select count(*) as rows_checked, count(*) filter (where s.fields is distinct from r.fields) as mismatches
 from (select clinic_key,fields from app_private.money_month_close where tenant_id=p.tenant_id and month=p.month) s
 full join app_private.money_month_decimal(p.tenant_id,p.month,p.doctor_pct) r using(clinic_key)
 ) q
)
select count(*) as periods, sum(rows_checked) as rows_checked, sum(mismatches) as mismatches from check_fields;

-- Count apparent gaps separately. Do not infer an owner from identifiers.
-- Group first, then look up time zones only once per account and month.
with missing as materialized (
select s.user_id, d.m, bool_or(s._origin='dSeed' or s.id like 't222-%') seeded, bool_or(coalesce(s._origin,'')<>'dSeed' and s.id not like 't222-%') as other
from public.sync_rows s
cross join lateral (values (substr(s.payload->>'date',1,7)),(substr(s.payload->>'incomeDate',1,7))) d(m)
where s.entity in ('records','expenses','prosthetics') and not s._deleted and d.m ~ '^[12][0-9]{3}-(0[1-9]|1[0-2])$'
and not exists(select 1 from app_private.money_month_close c where c.tenant_id=s.user_id and c.month=d.m and c.clinic_key='*')
group by s.user_id,d.m) select coalesce(seeded,false) as seeded, other, exists(select 1 from app_private.tenant_members t where t.user_id=missing.user_id) as member,exists(select from auth.users u where u.id=missing.user_id) valid_owner,app_private.money_verified_month_activity(user_id,m) verified,count(*) as months from missing where other and m<app_private.money_center_live_from(user_id,now()) group by 1,2,3,4,5;
