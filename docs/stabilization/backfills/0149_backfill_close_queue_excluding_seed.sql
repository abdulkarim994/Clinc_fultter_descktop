with cand as (
  select s.user_id, substr(s.payload->>'date',1,7) m
    from public.sync_rows s
   where s.entity in ('records','prosthetics','expenses') and not s._deleted
     and substr(s.payload->>'date',1,7) ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
     and substr(s.payload->>'date',1,7) < to_char(now() at time zone 'Africa/Tripoli','YYYY-MM')
     and exists (select 1 from auth.users u where u.id = s.user_id)
     and not exists (select 1 from app_private.tenant_members tm where tm.user_id = s.user_id)
   group by 1,2),
seedm as (
  select z.user_id, substr(z.payload->>'date',1,7) m from public.sync_rows z
   where (z._origin='dSeed' or z.id like 't222-%') and z.entity in ('records','prosthetics','expenses','debts') group by 1,2)
insert into app_private.money_close_queue(tenant_id, month, reason)
select c.user_id, c.m, 'backfill' from cand c where not exists (select 1 from seedm sm where sm.user_id=c.user_id and sm.m=c.m)
on conflict do nothing
returning tenant_id, month
