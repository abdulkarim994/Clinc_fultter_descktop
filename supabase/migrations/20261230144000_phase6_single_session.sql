-- Owner-only. The public invoker binds the private OID without opening the schema.
set local lock_timeout='3s';
create or replace function clinic_rpc_v5.owner_health_v6() returns jsonb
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
      'target',case when s.id::text <> auth.jwt()->>'session_id'
        then encode(sha256(convert_to(s.id::text,'UTF8')),'hex') end,
      'current',s.id::text=auth.jwt()->>'session_id',
      'platform',case when s.user_agent ilike '%Android%' then 'Android'
                     when s.user_agent ilike '%Windows%' then 'Windows'
                     when s.user_agent ilike '%iPhone%' then 'iOS'
                     else 'unknown' end,
      'seen',coalesce(s.refreshed_at,s.created_at)) order by s.created_at desc),'[]'::jsonb)
      from auth.sessions s where s.user_id=actor and (s.not_after is null or s.not_after>now())));
end $$;

-- The token identifies only a row of this user. Never refresh, rotate or
-- terminate the current session, and never target a device by its label.
create function clinic_rpc_v5.end_other_session_v6(target text) returns boolean
language plpgsql volatile security definer set search_path='' as $$
declare actor uuid := auth.uid();
begin
  perform clinic_rpc_v5.require_session();
  if actor is null or target is null or target !~ '^[a-f0-9]{64}$'
     or exists(select 1 from app_private.tenant_members where user_id=actor)
     or not exists(select 1 from auth.sessions where user_id=actor
       and id::text=auth.jwt()->>'session_id' and (not_after is null or not_after>now())) then
    raise insufficient_privilege;
  end if;
  delete from auth.sessions s where s.user_id=actor
    and s.id::text <> auth.jwt()->>'session_id'
    and encode(sha256(convert_to(s.id::text,'UTF8')),'hex')=target;
  return found;
end $$;
revoke all on function clinic_rpc_v5.end_other_session_v6(text) from public, anon, service_role;
grant execute on function clinic_rpc_v5.end_other_session_v6(text) to authenticated;
create function public.end_other_session_v6(target text) returns boolean
language sql volatile security invoker set search_path=''
return clinic_rpc_v5.end_other_session_v6(target);
revoke all on function public.end_other_session_v6(text) from public, anon, service_role;
grant execute on function public.end_other_session_v6(text) to authenticated;
