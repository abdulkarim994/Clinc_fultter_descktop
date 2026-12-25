-- Version probe for an account-wide, authenticated financial view.
-- Positive revisions are immutable closes, zero denotes verified emptiness,
-- -1 requires a fresh read (live, pending, or a missing historical close).
create or replace function public.clinic_period_versions(p_months text[])
returns table(period text, version_no integer)
language plpgsql stable security definer set search_path='' as $$
declare t uuid := app_private.my_tenant();
begin
  perform app_private.require_finance();
  if auth.uid() is null or t is null or app_private.my_clinics() is not null then
    raise exception 'finance scope required' using errcode='42501';
  end if;
  if cardinality(p_months) not between 1 and 12 then
    raise exception 'invalid period count' using errcode='22023';
  end if;
  return query
  select m,case
    when exists(select 1 from app_private.money_close_queue q where q.tenant_id=t and q.month=m)
      or exists(select 1 from app_private.money_month_reopen r
         where r.tenant_id=t and r.month=m and r.status in ('open','closing','verification_failed')) then -1
    when c.revision is not null then c.revision
    when app_private.money_has_activity(t,m) then -1
    else 0 end
  from unnest(p_months) as requested(m)
  left join app_private.money_month_close c on c.tenant_id=t and c.month=m and c.clinic_key='*'
  where m ~ '^[1-9][0-9]{3}-(0[1-9]|1[0-2])$';
end $$;
revoke all on function public.clinic_period_versions(text[]) from public,anon;
grant execute on function public.clinic_period_versions(text[]) to authenticated;
notify pgrst,'reload schema';
