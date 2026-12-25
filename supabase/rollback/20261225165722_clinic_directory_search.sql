drop function if exists public.clinic_history_page(text,text,bigint,text);
drop function if exists public.clinic_directory_search(text,integer,text,text,integer,text);
notify pgrst,'reload schema';
