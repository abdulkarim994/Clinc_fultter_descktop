-- rollback 04: removes the directory (derived data only; sync_rows untouched)
drop trigger if exists patient_directory_after_write on public.sync_rows;
drop function if exists public.list_patients_page(text,text,text,integer);
drop function if exists public.search_patients_page(text,text,integer,text,text,integer);
drop function if exists app_private.patient_directory_touch();
drop function if exists app_private.patient_key_of(text,text,jsonb);
drop table if exists app_private.patient_directory;
