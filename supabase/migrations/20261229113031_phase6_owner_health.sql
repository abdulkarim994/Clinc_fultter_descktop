-- Owner-only. The public invoker binds the private OID without opening the schema.
set local lock_timeout='3s';
create function clinic_rpc_v5.owner_health_v6() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare actor uuid := auth.uid();
begin
  perform clinic_rpc_v5.require_session();
  if actor is null or exists(select 1 from app_private.tenant_members where user_id=actor)
     or not exists(select 1 from auth.sessions where user_id=actor
       and id::text=auth.jwt()->>'session_id' and (not_after is null or not_after>now())) then
    raise insufficient_privilege;
  end if;
  return jsonb_build_object(
    'now',now(),
    'server_backup',(select jsonb_build_object('at',archived_at,'expires',expires_at,
        'checked',recovered_at,'includes_images',object_mirror,'format',format_version)
      from app_private.backup_checks order by archived_at desc,run_id desc limit 1),
    'sessions',(select coalesce(jsonb_agg(jsonb_build_object(
      'current',s.id::text=auth.jwt()->>'session_id',
      'platform',case when s.user_agent ilike '%Android%' then 'Android'
                     when s.user_agent ilike '%Windows%' then 'Windows'
                     when s.user_agent ilike '%iPhone%' then 'iOS'
                     else 'unknown' end,
      'seen',coalesce(s.refreshed_at,s.created_at)) order by s.created_at desc),'[]'::jsonb)
      from auth.sessions s where s.user_id=actor and (s.not_after is null or s.not_after>now())));
end $$;
revoke all on function clinic_rpc_v5.owner_health_v6() from public, anon, service_role;
grant execute on function clinic_rpc_v5.owner_health_v6() to authenticated;

create function public.owner_health_v6() returns jsonb
language sql stable security invoker set search_path=''
return clinic_rpc_v5.owner_health_v6();
revoke all on function public.owner_health_v6() from public, anon, service_role;
grant execute on function public.owner_health_v6() to authenticated;
