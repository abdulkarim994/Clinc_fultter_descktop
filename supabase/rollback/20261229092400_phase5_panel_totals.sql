set local lock_timeout = '2s';
drop index if exists public.idx_sync_rows_live_panel_entities;
drop index if exists public.idx_sync_rows_live_clinic_count;
create or replace function public.admin_user_entity_counts(p_user uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$ declare v_out jsonb; begin   perform public._admin_guard();   v_out := (
  select jsonb_build_object(
    'clinics',  (select count(distinct clinic_id) from public.sync_rows
                   where user_id = p_user and clinic_id is not null and _deleted = false),
    'patients', (select count(*) from public.sync_rows
                   where user_id = p_user and entity = 'patients' and _deleted = false),
    'xrays',    (select count(*) from public.sync_rows
                   where user_id = p_user and entity = 'xrays' and _deleted = false)
  )); return v_out; end; $$;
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
