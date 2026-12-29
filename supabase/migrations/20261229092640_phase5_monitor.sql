-- The monitor is the sole consumer of the R2 API credential.
create or replace function public.monitor_r2_config_v5()
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('account_id',value->'account_id','bucket',value->'bucket',
                            'api_token',value->'api_token')
  from app_private.config where key='r2'
$$;
revoke all on function public.monitor_r2_config_v5() from public,anon,authenticated;
grant execute on function public.monitor_r2_config_v5() to service_role;
notify pgrst,'reload schema';
