-- Exact counts at the same snapshot as the directory, with no extra writes
-- to hot aggregate rows during sync. PostgreSQL deduplicates equal index keys.
set local lock_timeout = '2s';
create index if not exists idx_sync_rows_live_clinic_count
  on public.sync_rows(user_id,clinic_id) where not _deleted and clinic_id is not null;
create index if not exists idx_sync_rows_live_panel_entities
  on public.sync_rows(user_id,entity) where not _deleted and entity in ('patients','xrays');

create or replace function public.admin_user_entity_counts(p_user uuid)
returns jsonb language plpgsql stable security definer
set search_path='' set jit=off as $$
declare result jsonb;
begin
  perform public._admin_guard();
  -- One ordered seek per distinct non-null clinic, independent of visits.
  with recursive clinics(id) as (
    (select s.clinic_id from public.sync_rows s
     where s.user_id=p_user and not s._deleted and s.clinic_id is not null
     order by s.clinic_id limit 1)
    union all
    select n.clinic_id from clinics c cross join lateral (
      select s.clinic_id from public.sync_rows s
       where s.user_id=p_user and not s._deleted and s.clinic_id>c.id
       order by s.clinic_id limit 1
    ) n
  )
  select jsonb_build_object('clinics',(select count(*) from clinics),
    'patients',count(*) filter(where entity='patients'),
    'xrays',count(*) filter(where entity='xrays'))
    into result from public.sync_rows
   where user_id=p_user and not _deleted and entity in ('patients','xrays');
  return result;
end $$;
revoke all on function public.admin_user_entity_counts(uuid) from public,anon;
grant execute on function public.admin_user_entity_counts(uuid) to authenticated,service_role;

create or replace function public.admin_users_page(p_limit integer,p_offset integer)
returns jsonb language plpgsql stable security definer set search_path='' set jit=off as $$
declare
  directory jsonb := app_private.panel_directory(p_limit,p_offset);
  enriched jsonb;
begin
  select jsonb_agg(j || jsonb_build_object('counts',
    public.admin_user_entity_counts((j->>'user_id')::uuid)) order by ord)
    into enriched from jsonb_array_elements(directory->'rows') with ordinality as t(j,ord);
  return jsonb_set(directory,'{rows}',coalesce(enriched,'[]'::jsonb));
end $$;
notify pgrst,'reload schema';
