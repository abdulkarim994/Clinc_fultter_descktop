set local lock_timeout='3s';
set local search_path=pg_catalog;
do $restore$
declare f record; source text; orig text; prefix text;
begin
  for f in select oid,proname from pg_proc
    where pronamespace='clinic_rpc_v5'::regnamespace and proname ~ '^f[0-9]+_'
  loop
    orig := regexp_replace(f.proname,'^f[0-9]+_','');
    source := pg_get_functiondef(f.oid);
    prefix := 'CREATE OR REPLACE FUNCTION clinic_rpc_v5.'||f.proname||'(';
    if not starts_with(source,prefix) then raise exception 'Invalid definition %',orig; end if;
    execute format('create or replace function public.%I(',orig)||substr(source,length(prefix)+1);
    execute format('drop function %s',f.oid::regprocedure);
  end loop;
end $restore$;
grant execute on function
  public.clinic_readonly_set(uuid),
  public.clinics_enforcement_on(),
  public.clinics_guard(uuid,integer),
  public.effective_features(uuid),
  public.license_allows_sync(uuid),
  public.sync_profile_from_auth()
to authenticated;
create or replace view public.member_sync_rows
with (security_invoker=true,security_barrier=true) as
select user_id,entity,id,payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid
from app_private.clinic_projection_v1;
drop function clinic_rpc_v5.require_session();
drop function app_private.client_session_v5();
drop schema clinic_rpc_v5;
set local search_path=public,extensions;
notify pgrst,'reload schema';
