-- Read-only deployment check. Run as migration owner, after phase5_rpc.
-- A new definer, an unexpected public grant, or a replaced facade fails it.
begin read only;
do $check$
declare
  private_ns oid := 'clinic_rpc_v5'::regnamespace;
  gate oid := 'clinic_rpc_v5.require_session()'::regprocedure;
  n integer;
begin
  if has_schema_privilege('authenticated',private_ns,'USAGE,CREATE') or
     has_schema_privilege('anon',private_ns,'USAGE,CREATE') then
    raise exception 'Implementation schema must remain private';
  end if;
  if exists(select from pg_proc p where p.pronamespace='public'::regnamespace
      and p.prosecdef and (has_function_privilege('anon',p.oid,'execute')
        or has_function_privilege('authenticated',p.oid,'execute'))) then
    raise exception 'A privileged function is directly executable through the public API';
  end if;
  select count(*) into n from pg_proc i
    join pg_proc p on p.pronamespace='public'::regnamespace
      and i.proname='f'||p.pronargs||'_'||p.proname and p.proargtypes=i.proargtypes
    where i.pronamespace=private_ns and not p.prosecdef
      and pg_get_function_arguments(p.oid)=pg_get_function_arguments(i.oid)
      and pg_get_function_result(p.oid)=pg_get_function_result(i.oid)
      and p.provolatile=i.provolatile
      and has_function_privilege('authenticated',p.oid,'execute')
      and not has_function_privilege('anon',p.oid,'execute')
      and not has_function_privilege('anon',i.oid,'execute')
      and exists(select from pg_depend d where d.classid='pg_proc'::regclass
        and d.objid=p.oid and d.refclassid='pg_proc'::regclass and d.refobjid=gate)
      and exists(select from pg_depend d where d.classid='pg_proc'::regclass
        and d.objid=p.oid and d.refclassid='pg_proc'::regclass and d.refobjid=i.oid);
  if n<>160 or n<>(select count(*) from pg_proc where pronamespace=private_ns and oid<>gate) then
    raise exception 'Unexpected number of session-bound RPCs: %', n;
  end if;
  if not has_function_privilege('service_role','public.monitor_r2_config_v5()','execute')
     or has_table_privilege('authenticated','public.sync_rows','select,insert,update,delete')
     or not has_table_privilege('authenticated','public.member_sync_rows','select') then
    raise exception 'Unexpected service or sync privileges';
  end if;
end $check$;
select 'ok' as phase5_rpc_contract;
rollback;
