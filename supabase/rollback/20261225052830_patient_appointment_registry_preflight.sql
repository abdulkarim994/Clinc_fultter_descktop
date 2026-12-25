-- Removes only the read-only QA preflight API; no patient data changes.
begin;
drop function if exists public.fetch_patient_appointment_registry(text,text);
notify pgrst,'reload schema';
commit;
