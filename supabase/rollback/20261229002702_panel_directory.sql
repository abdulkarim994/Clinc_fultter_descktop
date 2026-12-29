set local lock_timeout = '3s';

CREATE OR REPLACE FUNCTION public.admin_users_page(p_limit integer, p_offset integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET jit TO 'off'
AS $function$
declare
  v_email  text := public._admin_guard();  -- raises unless admin
  v_limit  int  := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_offset int  := greatest(coalesce(p_offset, 0), 0);
  v_total  int;
  v_rows   jsonb;
begin
  select count(*) into v_total from public.profiles;

  -- Materialize only the requested profiles. Scan the partitions once for
  -- this page instead of doing three partitioned aggregates per profile.
  with page as materialized (
    select id, email, full_name, created_at from public.profiles
    order by created_at, id limit v_limit offset v_offset
  ), totals as (
    select sr.user_id,
           count(distinct sr.clinic_id) as clinics,
           count(*) filter (where sr.entity = 'patients') as patients,
           count(*) filter (where sr.entity = 'xrays') as xrays
      from public.sync_rows sr join page p on p.id = sr.user_id
     where not sr._deleted and
           (sr.clinic_id is not null or sr.entity in ('patients', 'xrays'))
     group by sr.user_id
  )
  select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at, t.user_id), '[]'::jsonb)
    into v_rows
  from (
    select
      pr.id                                   as user_id,
      pr.email,
      pr.full_name,
      pr.created_at,
      jsonb_build_object(
        'last_login',  up.last_login,
        'last_seen',   up.last_seen,
        'last_ip',     up.last_ip,
        'app_version', up.app_version,
        'platform',    up.platform
      )                                        as presence,
      jsonb_build_object(
        'status',        s.status,
        'plan_code',     pl.code,
        'expires_at',    s.expires_at,
        'trial',         s.trial,
        'features',      case when s.user_id is null then '{}'::jsonb
          else coalesce(pl.features, '{}'::jsonb)
            || coalesce(s.features, '{}'::jsonb)
            || coalesce(s.limits_override, '{}'::jsonb) end,
        'session_epoch', s.session_epoch
      )                                        as subscription,
      jsonb_build_object(
        'used_bytes',  coalesce(su.used_bytes, 0),
        'quota_bytes', su.quota_bytes,
        'file_count',  coalesce(su.file_count, 0)
      )                                        as storage,
      (select count(*) from public.devices d
         where d.user_id = pr.id and d.revoked = false)   as device_count,
      jsonb_build_object(
        'clinics', coalesce(totals.clinics, 0),
        'patients', coalesce(totals.patients, 0),
        'xrays', coalesce(totals.xrays, 0)
      ) as counts
    from page pr
    left join totals on totals.user_id = pr.id
    left join public.user_presence up on up.user_id = pr.id
    left join public.subscriptions s  on s.user_id  = pr.id
    left join public.plans pl         on pl.id      = s.plan_id
    left join public.storage_usage su on su.user_id = pr.id
  ) t;

  return jsonb_build_object(
    'total',  v_total,
    'limit',  v_limit,
    'offset', v_offset,
    'rows',   v_rows
  );
end;
$function$
;

drop function if exists public.admin_panel_directory(integer,integer);
drop function if exists app_private.panel_directory(integer,integer);
notify pgrst, 'reload schema';
