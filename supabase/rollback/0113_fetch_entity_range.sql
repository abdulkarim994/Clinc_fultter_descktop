-- Rollback لـ 0113_fetch_entity_range.sql — يُسقط فقط دالة fetch_entity_range التي أعادتها 0113.
begin;
drop function if exists public.fetch_entity_range(text, text, text, text, text, integer);
commit;
