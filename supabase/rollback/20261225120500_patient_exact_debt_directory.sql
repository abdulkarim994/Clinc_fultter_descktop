begin;
drop function if exists public.list_patients_exact_debt_v1(text,text[],text,text,integer);
notify pgrst,'reload schema';
commit;
