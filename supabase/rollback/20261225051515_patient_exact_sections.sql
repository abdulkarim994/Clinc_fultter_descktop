begin;
drop function if exists public.fetch_patient_section_page(text,text,text,bigint,text,integer);
notify pgrst,'reload schema';
commit;
