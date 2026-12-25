-- Remove only the additive exact-ID endpoint. No patient records are touched.
begin;
drop function if exists public.fetch_patient_visit_sync_page(text,text,bigint,text,integer);
notify pgrst,'reload schema';
commit;
