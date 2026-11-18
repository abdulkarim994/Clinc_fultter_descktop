-- Rollback لـ 0114_scale_indexes.sql — يُسقط فقط الفهرس الذي أنشأته 0114 (يُسقط فهارس الشرائح الملحقة معه).
begin;
set local lock_timeout = '10s';
drop index if exists public.idx_sync_rows_user_entity_date;
commit;
