-- Rollback لـ 0112_search_debts.sql — يُسقط فقط الدالتين الجديدتين (search_debts و debt_safe_num).
begin;
drop function if exists public.search_debts(text, text, text, text, text, text, text, integer);
drop function if exists public.debt_safe_num(text);
commit;
