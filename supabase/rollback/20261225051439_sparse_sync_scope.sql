-- Disable CLINIC_EXPERIMENTAL_SPARSE_SYNC in clients before this rollback.
-- Removes only the additive scoped RPC. No patient data, cursors, or legacy
-- functions are changed; a sparse client fails closed when the RPC is absent.
drop function if exists public.pull_sparse_scope_v1(
  bigint,bigint,bigint,bigint,integer,text,text);
