begin;
set local lock_timeout='5s';
drop function if exists public.fetch_money_analysis_income_month(text,text,integer);
drop index if exists public.idx_sync_rows_analysis_income_scope;
notify pgrst,'reload schema';
commit;
