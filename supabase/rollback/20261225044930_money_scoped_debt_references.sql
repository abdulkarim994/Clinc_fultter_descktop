begin;
set local lock_timeout = '5s';
drop function if exists public.fetch_money_debt_references(text[],text[],text,integer);
drop index if exists public.idx_sync_rows_debts_prosthetic_ref;
notify pgrst, 'reload schema';
commit;
