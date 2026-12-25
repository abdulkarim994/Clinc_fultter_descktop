-- Disable the protocol without deleting historical mutation receipts.
-- Clients must retain their specialized pending queue, not fall back.
begin;
drop function if exists public.qa_patch_appointment_note_v1(integer,text,text,text,text,bigint,text,text,text,text);
drop function if exists public.qa_appointment_note_cas_capability_v1();
notify pgrst,'reload schema';
commit;
