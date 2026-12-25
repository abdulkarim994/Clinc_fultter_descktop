begin;
drop function if exists public.fetch_patient_exact_view_summary(text,text);
drop function if exists app_private.patient_exact_cents(jsonb);
notify pgrst,'reload schema';
commit;
