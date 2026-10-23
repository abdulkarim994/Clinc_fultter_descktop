-- Rollback لـ 0128_money_month_snapshots.sql — كائناتٌ جديدةٌ فقط. العميل يرجع للجلب الخام.
begin;
drop function if exists public.upsert_money_snapshots(text, text, jsonb);
drop function if exists public.get_money_snapshots(text[]);
drop function if exists public.money_month_fingerprints(text[]);
drop function if exists public.money_month_fp(uuid, text);
drop table if exists public.money_month_snapshots;
commit;
