begin;
drop function if exists public.list_thin_patients_owner_clinic_v2(text,text,text,integer);
drop function if exists public.scoped_calendar_week_page_v2(text,date,date,date,text,integer);
drop function if exists app_private.owner_selected_clinic_v2(text);
notify pgrst,'reload schema';
commit;
