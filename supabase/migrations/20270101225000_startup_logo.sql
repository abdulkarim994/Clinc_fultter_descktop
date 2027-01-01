-- Keep the existing session and projection checks as the only read path.
-- This endpoint only partitions a complete, single-page settings response.
set local lock_timeout='2s';
create or replace function public.startup_settings_v11(
  p_since date, p_hw bigint, p_limit integer, p_logo_only boolean
) returns jsonb language plpgsql stable security invoker set search_path='' as $$
declare
  page jsonb;
  rows_out jsonb;
  has_logo boolean;
begin
  page := public.bootstrap_window(p_since,1,null,null,p_hw,
                                  case when p_logo_only then 2000 else p_limit end,p_since);
  if page is null or page ? 'error' or jsonb_typeof(page->'rows') is distinct from 'array'
    then return page; end if;
  if not p_logo_only and (page #>> '{next,phase}') = '1' then
    return page || '{"deferred_logo":false}'::jsonb;
  end if;
  select coalesce(jsonb_agg(e order by ord) filter (
           where (coalesce(e->>'id','')='cfg:s:logo')=p_logo_only),'[]'::jsonb),
         coalesce(bool_or(e->>'id'='cfg:s:logo'),false)
    into rows_out,has_logo
    from jsonb_array_elements(page->'rows') with ordinality r(e,ord);
  return page || jsonb_build_object('rows',rows_out,'deferred_logo',has_logo and not p_logo_only);
end $$;
revoke all on function public.startup_settings_v11(date,bigint,integer,boolean) from public, anon;
grant execute on function public.startup_settings_v11(date,bigint,integer,boolean) to authenticated;

-- Do not transfer a second copy of the same image after window bootstrap.
-- Apply the exclusion AFTER the original limit. Keep all deletions.
create or replace function public.startup_tail_v11(p_count integer, p_logo_hlc text)
returns setof public.sync_rows language sql stable security invoker set search_path='' as $$
  select t.* from public.pull_tail(p_count) t
  where not (t.entity='settings' and t.id='cfg:s:logo' and t._deleted is false
             and coalesce(p_logo_hlc,'')<>'' and t._hlc is not distinct from p_logo_hlc)
  order by t.txid desc, t.server_seq desc
$$;
revoke all on function public.startup_tail_v11(integer,text) from public, anon;
grant execute on function public.startup_tail_v11(integer,text) to authenticated;
