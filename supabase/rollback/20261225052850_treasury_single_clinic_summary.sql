begin;
drop function if exists public.treasury_single_clinic_summary(text,text);
notify pgrst,'reload schema';
commit;
