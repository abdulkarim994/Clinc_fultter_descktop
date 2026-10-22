-- Rollback لـ 0125 (+0125b) — لا بيانات. البناء 2416 لا يستعمل أيّاً منها.
-- (إسقاطُ فهرس الأب يُسقط فهارسَ الشرائح الملحقة. فهارس شرائح غير ملحقة (بقايا 0125b) تُسقط
--  بـ: select format('drop index concurrently if exists %I', c.relname) from pg_class c
--       where c.relname ~ '_(lpk|lpn|lpnm|ldl|lod|lund)_idx$' \gexec  — خارج معاملة.)
begin;
set local lock_timeout = '5s';
drop index if exists public.idx_sync_rows_live_undated;
drop index if exists public.idx_sync_rows_open_debts;
drop index if exists public.idx_sync_rows_live_debt_link;
drop index if exists public.idx_sync_rows_live_patients_name;
drop index if exists public.idx_sync_rows_live_patient_name;
drop index if exists public.idx_sync_rows_live_patient_key;
-- بعد إسقاط الفهرس (6) فقط:
drop function if exists public.debt_is_open(jsonb);
commit;
