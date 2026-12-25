begin;
drop function if exists public.diagnose_patient_legacy_identity_v1(text,text,text,integer);
drop index if exists public.idx_sync_rows_legacy_diag_key;
drop index if exists public.idx_sync_rows_legacy_diag_name;
notify pgrst,'reload schema';
commit;
