begin;
drop function if exists public.scoped_calendar_week_page_v1(text,date,date,date,text,integer);
notify pgrst,'reload schema';
commit;
