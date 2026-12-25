begin;
drop function if exists public.scoped_owner_day_activity_v1(text,date);
notify pgrst,'reload schema';
commit;
