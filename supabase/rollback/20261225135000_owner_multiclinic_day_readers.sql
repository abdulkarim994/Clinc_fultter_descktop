-- Roll back only the additive v2 endpoints; leave v1 and shared clinic guard.
begin;
set local lock_timeout='3s';
drop function if exists public.scoped_owner_day_activity_v2(text,date);
drop function if exists public.scoped_owner_day_finance_subset_v2(text,date);
notify pgrst,'reload schema';
commit;
