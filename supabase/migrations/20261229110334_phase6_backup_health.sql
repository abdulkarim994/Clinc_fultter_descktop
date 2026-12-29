set local lock_timeout='3s';

-- Written only by the management job after a successful artifact upload or
-- recovery drill. No credentials, object keys, account IDs or medical data.
create table if not exists app_private.backup_checks (
  run_id bigint primary key check (run_id>0),
  archived_at timestamptz not null,
  expires_at timestamptz not null check (expires_at>archived_at),
  recovered_at timestamptz,
  elapsed_ms integer check (elapsed_ms>=0),
  format_version smallint not null check (format_version in (1,2)),
  object_mirror boolean not null default false,
  unresolved_links integer check (unresolved_links>=0),
  check ((recovered_at is null and elapsed_ms is null and unresolved_links is null)
    or (recovered_at is not null and recovered_at>=archived_at and elapsed_ms is not null and unresolved_links is not null))
);
alter table app_private.backup_checks enable row level security;
revoke all on app_private.backup_checks from public,anon,authenticated,service_role;

create function app_private.backup_health_v6()
returns jsonb language sql stable security invoker set search_path='' as $$
  select jsonb_build_object(
    'latest', (select jsonb_build_object('at',archived_at,'expires_at',expires_at,
       'format',format_version,'objects',object_mirror,'checked',recovered_at is not null)
       from app_private.backup_checks order by archived_at desc,run_id desc limit 1),
    'drill', (select jsonb_build_object('at',recovered_at,'source_at',archived_at,
       'elapsed_ms',elapsed_ms,'unresolved_links',unresolved_links,'objects',object_mirror)
       from app_private.backup_checks where recovered_at is not null
       order by recovered_at desc,run_id desc limit 1),
    'now',now())
$$;
revoke all on function app_private.backup_health_v6() from public,anon,authenticated,service_role;

-- Preserve the session-bound public wrapper, its OID and the admin check.
do $patch$
declare original text := pg_get_functiondef('clinic_rpc_v5.f0_admin_monitor_snapshot()'::regprocedure);
begin
  if strpos(original,'public._admin_guard()')=0 or strpos(original,'return v_res;')=0 then
    raise exception 'Monitor contract changed';
  end if;
  execute replace(original,'return v_res;',
    'return v_res || jsonb_build_object(''backup'',app_private.backup_health_v6());');
end $patch$;

-- A scheduled management connection has no auth.uid(). Keep the app's
-- admin-only RPC unchanged and expose just two counters to this job.
create function app_private.admin_errors_digest_v6()
returns table(total bigint,kinds bigint)
language sql stable security invoker set search_path='' as $$
  select count(*),count(distinct type) from public.client_errors
  where at >= now()-interval '24 hours'
$$;
revoke all on function app_private.admin_errors_digest_v6() from public,anon,authenticated,service_role;
