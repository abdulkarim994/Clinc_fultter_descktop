-- Disable the protocol without deleting historical mutation receipts.
-- Clients must retain their specialized pending queue, not fall back.
begin;
drop function if exists public.qa_patch_appointment_note_v1(integer,text,text,text,text,bigint,text,text,text,text);
drop function if exists public.qa_appointment_note_cas_capability_v1();
-- Retain enrollment records for operator review, but never automatically
-- reactivate an old temporary grant if the protocol is later reinstalled.
update app_private.qa_appointment_note_cas_enrollment set enabled=false where enabled;
notify pgrst,'reload schema';
commit;
