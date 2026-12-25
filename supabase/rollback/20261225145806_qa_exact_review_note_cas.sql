-- Disable only the QA edit RPCs. Preserve existing records, private receipts,
-- and enrollment metadata; no historical or clinical text deletion.
begin;
drop function if exists public.qa_patch_exact_review_note_v1(integer,uuid,text,text,text,text,bigint,bigint,bigint,text,text,text,text);
drop function if exists public.qa_fetch_exact_review_note_v1(uuid,text,text,text);
drop function if exists app_private.qa_zero_review_payload_v1(jsonb);
drop function if exists app_private.qa_review_note_owner_v1(uuid);
notify pgrst,'reload schema';
commit;
