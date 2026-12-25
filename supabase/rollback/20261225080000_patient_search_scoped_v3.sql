begin;
drop function if exists public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[]);
drop function if exists app_private.patient_search_live_clinic_v3(uuid,text,text,text[]);
notify pgrst,'reload schema';
commit;
