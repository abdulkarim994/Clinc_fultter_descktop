-- Rollback لـ 0127_bootstrap_window.sql — دالةٌ جديدةٌ فقط. العميلُ يرجع للسحب الكامل تلقائياً.
begin;
drop function if exists public.server_high_water();
drop function if exists public.bootstrap_window(date, integer, text, text, bigint, integer, date);
commit;
