-- Run only against a disposable migrated local/staging database.
-- Transactional witness: rollback the additive function, check compatibility,
-- then roll the entire witness back. No clinical data is inserted or removed.
\set ON_ERROR_STOP on
begin;
do $$
begin
  if to_regprocedure('public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text)') is null
    or to_regprocedure('app_private.sparse_control_setting_allowed(text,jsonb,boolean)') is null
    or to_regprocedure('public.pull_changes_v2(bigint,bigint,bigint,bigint,integer)') is null
  then raise exception 'expected sparse and legacy pull functions before rollback'; end if;
end
$$;
\ir ../rollback/20261225051439_sparse_sync_scope.sql
\ir ../rollback/20261225051439_sparse_sync_scope.sql
do $$
begin
  if to_regprocedure('public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text)') is not null
    or to_regprocedure('app_private.sparse_control_setting_allowed(text,jsonb,boolean)') is not null
    or to_regprocedure('public.pull_changes_v2(bigint,bigint,bigint,bigint,integer)') is null
    or to_regclass('public.sync_rows') is null
  then raise exception 'rollback removed unrelated compatibility surface or did not remove sparse function'; end if;
end
$$;
rollback;
