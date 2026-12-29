-- Admin list metadata is independent of the size of the clinical archive.
set local lock_timeout = '3s';

CREATE OR REPLACE FUNCTION app_private.panel_directory(p_limit integer, p_offset integer)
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

  with page as materialized (
    select id, email, full_name, created_at from public.profiles
    order by created_at, id limit v_limit offset v_offset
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
         where d.user_id = pr.id and d.revoked = false) as device_count
    from page pr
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
revoke all on function app_private.panel_directory(integer,integer) from public, anon;
grant execute on function app_private.panel_directory(integer,integer) to authenticated, service_role;
create or replace function public.admin_panel_directory(p_limit integer, p_offset integer)
returns jsonb language sql stable security invoker set search_path = ''
as $$select app_private.panel_directory(p_limit,p_offset)$$;
revoke all on function public.admin_panel_directory(integer,integer) from public, anon;
grant execute on function public.admin_panel_directory(integer,integer) to authenticated, service_role;

-- Preserve the full response for deployed clients. Group within each
-- clinic first, including null clinics in patient/image counts only.
create or replace function public.admin_users_page(p_limit integer, p_offset integer)
returns jsonb language plpgsql stable security definer set search_path = '' set jit = off
as $body$
declare
  -- panel_directory calls _admin_guard before reading any user data.
  directory jsonb := app_private.panel_directory(p_limit, p_offset);
  enriched jsonb;
begin
  if jsonb_array_length(directory->'rows') = 0 then return directory; end if;
  with page as materialized (
    select (j->>'user_id')::uuid as id, j, ord
    from jsonb_array_elements(directory->'rows') with ordinality as rows(j,ord)
  ), by_clinic as (
    select sr.user_id, sr.clinic_id,
           count(*) filter (where sr.entity = 'patients') as patients,
           count(*) filter (where sr.entity = 'xrays') as xrays
      from public.sync_rows sr join page p on p.id = sr.user_id
     where not sr._deleted
     group by sr.user_id, sr.clinic_id
  ), totals as (
    select user_id, count(clinic_id) as clinics,
           sum(patients)::bigint as patients, sum(xrays)::bigint as xrays
      from by_clinic group by user_id
  )
  select jsonb_agg(page.j || jsonb_build_object('counts',jsonb_build_object(
      'clinics',coalesce(t.clinics,0),
      'patients',coalesce(t.patients,0),
      'xrays',coalesce(t.xrays,0)
    )) order by page.ord) into enriched
    from page left join totals t on page.id=t.user_id;
  return jsonb_set(directory,'{rows}',enriched);
end
$body$;
notify pgrst, 'reload schema';
