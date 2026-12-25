begin;
drop function if exists public.treasury_month_summary(text);
notify pgrst,'reload schema';
commit;
