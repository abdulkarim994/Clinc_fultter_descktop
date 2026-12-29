set local lock_timeout='3s';
do $patch$
declare original text := pg_get_functiondef('clinic_rpc_v5.f0_admin_monitor_snapshot()'::regprocedure);
begin
  if strpos(original,'app_private.backup_health_v6()')=0 then
    raise exception 'Monitor contract changed';
  end if;
  execute replace(original,
    'return v_res || jsonb_build_object(''backup'',app_private.backup_health_v6());','return v_res;');
end $patch$;
drop function app_private.backup_health_v6();
-- Keep the restricted recovery history in case the panel must be rolled back.
drop function app_private.admin_errors_digest_v6();
