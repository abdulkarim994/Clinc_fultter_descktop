-- Additive endpoint only; rollback removes no patient or clinical data.
begin;
drop function if exists public.selective_cache_revision_proof(uuid,text,jsonb);
commit;
