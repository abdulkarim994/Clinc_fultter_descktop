-- Remove callable QA protocol, preserving all actual notes and enrollment.
begin;
drop function if exists public.fetch_exact_clinical_notes_v1(uuid,text,text,timestamptz,text,integer);
drop function if exists public.qa_append_exact_clinical_note_v1(integer,uuid,text,text,text,bigint,text);
drop function if exists public.qa_exact_clinical_note_capability_v1(uuid);
drop function if exists app_private.exact_clinical_note_owner_v1(uuid);
notify pgrst,'reload schema';
commit;
