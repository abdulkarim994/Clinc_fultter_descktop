-- Replace unbounded debt-history downloads on a missing monthly link.
-- No data is rewritten. Indexes cover exact ids (existing PK) and linked
-- prosthetics. Tombstones are intentionally included for normal sync merge.
begin;
set local lock_timeout = '5s';

create index if not exists idx_sync_rows_debts_prosthetic_ref
  on public.sync_rows (user_id, (payload->>'prostheticId'), id)
  where entity='debts';

create or replace function public.fetch_money_debt_references(
  p_debt_ids text[], p_prosthetic_ids text[],
  p_after_id text default null, p_limit integer default 200
) returns setof public.sync_rows
language plpgsql stable security definer set search_path = ''
as $fn$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(p_limit,200),1),200);
begin
  if auth.uid() is null then
    raise exception 'not_authenticated' using errcode='28000';
  end if;
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    raise exception 'membership_revoked' using errcode='42501';
  end if;
  if coalesce(cardinality(p_debt_ids),0) +
      coalesce(cardinality(p_prosthetic_ids),0) > 100 then
    raise exception 'debt_reference_batch_exceeded' using errcode='22023';
  end if;
  -- Restrict candidate keys before invoking the projection. The existing
  -- member_sync_rows view enforces can_see_row + project_member_payload;
  -- preserve both, and apply LIMIT only to rows visible to this caller.
  return query
    with candidate as (
      select s.id from public.sync_rows s
       where s.user_id=v_tenant and s.entity='debts'
         and s.id=any(coalesce(p_debt_ids,'{}'::text[]))
         and (p_after_id is null or s.id collate "C" > p_after_id collate "C")
      union
      select s.id from public.sync_rows s
       where s.user_id=v_tenant and s.entity='debts'
         and s.payload->>'prostheticId'=any(coalesce(p_prosthetic_ids,'{}'::text[]))
         and (p_after_id is null or s.id collate "C" > p_after_id collate "C")
    )
    select m.* from candidate k
    cross join lateral (
      select r.* from public.member_sync_rows r
       where r.user_id=v_tenant and r.entity='debts' and r.id=k.id
       offset 0
    ) m
    order by m.id collate "C"
    limit v_limit;
end $fn$;

revoke all on function public.fetch_money_debt_references(text[],text[],text,integer)
  from public, anon;
grant execute on function public.fetch_money_debt_references(text[],text[],text,integer)
  to authenticated;
notify pgrst, 'reload schema';
commit;
