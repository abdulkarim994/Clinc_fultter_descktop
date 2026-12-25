-- Analysis income date can differ from the clinical date. Return only the
-- cross-month analysis rows required by the chosen month (including tombstones).
begin;
set local lock_timeout='5s';
create index if not exists idx_sync_rows_analysis_income_scope
  on public.sync_rows (user_id, ((payload->>'incomeDate') collate "C"), id)
  where entity='records'
    and payload->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb);

create or replace function public.fetch_money_analysis_income_month(
  p_month text, p_after_id text default null, p_limit integer default 200
) returns setof public.sync_rows
language plpgsql stable security definer set search_path=''
as $fn$
declare v_tenant uuid; v_next text;
begin
  if auth.uid() is null then
    raise exception 'not_authenticated' using errcode='28000';
  end if;
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    raise exception 'membership_revoked' using errcode='42501';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'invalid_month' using errcode='22023';
  end if;
  v_next := app_private.m_next_month(p_month);
  return query
    select m.* from public.sync_rows s
    cross join lateral (
      select r.* from public.member_sync_rows r
       where r.user_id=v_tenant and r.entity='records' and r.id=s.id
       offset 0
    ) m
    where s.user_id=v_tenant and s.entity='records'
      and s.payload->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb)
      and (s.payload->>'incomeDate') collate "C" >= p_month collate "C"
      and (s.payload->>'incomeDate') collate "C" < v_next collate "C"
      and not (coalesce(s.payload->>'date','') collate "C" >= p_month collate "C"
        and coalesce(s.payload->>'date','') collate "C" < v_next collate "C")
      and (p_after_id is null or s.id collate "C" > p_after_id collate "C")
    order by s.id collate "C"
    limit least(greatest(coalesce(p_limit,200),1),200);
end $fn$;
revoke all on function public.fetch_money_analysis_income_month(text,text,integer)
  from public,anon;
grant execute on function public.fetch_money_analysis_income_month(text,text,integer)
  to authenticated;
notify pgrst,'reload schema';
commit;
