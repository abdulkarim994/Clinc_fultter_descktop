-- Verified subset ONLY, not the daily ledger, its total or day close.
-- Owner + exactly one canonical clinic, positive cent-exact numeric rows
-- with known payment labels. Debt/analysis/prosthetics, ambiguous legacy
-- amounts/methods, refunds, unassigned/shared expenses excluded intentionally.
begin;
set local lock_timeout='3s';
create or replace function public.scoped_owner_day_finance_subset_v1(p_clinic text,p_day date)
returns jsonb
language plpgsql stable security definer set search_path=''
set datestyle='ISO, YMD'
as $fn$
declare
  v_actor uuid:=auth.uid();
  v_clinics jsonb;
  v_result jsonb;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  perform app_private.require_finance();
  if app_private.my_tenant() is distinct from v_actor or app_private.my_clinics() is not null then
    raise exception 'day_finance_scope_unavailable' using errcode='42501';
  end if;
  v_clinics:=public.clinic_names(v_actor);
  if p_clinic is null or btrim(p_clinic)='' or btrim(p_clinic)<>p_clinic
    or octet_length(p_clinic)>512 or jsonb_array_length(v_clinics) is distinct from 1
    or v_clinics->>0 is distinct from p_clinic then
    raise exception 'day_finance_scope_unavailable' using errcode='42501';
  end if;
  if p_day is null or not isfinite(p_day) or p_day < date '0001-01-01'
    or p_day > date '9999-12-31' then
    raise exception 'invalid_day_finance_date' using errcode='22023';
  end if;
  with candidates as materialized (
    -- Physical date branch, disjoint from explicit incomeDate branch.
    select s.entity,s.id,s.clinic_id,s.payload p
    from public.sync_rows s
    where s.user_id=v_actor and s.entity in ('records','expenses')
      and not s._deleted and s.clinic_id=p_clinic
      and (s.payload->>'date') collate "C"=p_day::text collate "C"
      and (s.entity='expenses' or not app_private.m_truthy(s.payload->'incomeDate'))
    union all
    select s.entity,s.id,s.clinic_id,s.payload
    from public.sync_rows s
    where s.user_id=v_actor and s.entity='records'
      and not s._deleted and s.clinic_id=p_clinic
      and (s.payload->>'incomeDate') collate "C"=p_day::text collate "C"
      and jsonb_typeof(s.payload->'incomeDate')='string'
  ), eligible as materialized (
    select entity,
      case when jsonb_typeof(p->'amount')='number' then (p->>'amount')::numeric end amount,
      app_private.m_ws(p->>'payment') method
    from candidates
    where app_private.can_see_row(entity,id,clinic_id,p)
      and jsonb_typeof(p->'payment')='string'
      and app_private.m_ws(p->>'payment') in ('نقد','نقدي','كاش','تحويل')
      and (entity='expenses' or (
        p->>'clinic'=p_clinic
        and jsonb_typeof(p->'clinic')='string'
        and not app_private.m_truthy(p->'isDebtPayment')
        and not app_private.m_truthy(p->'isDebt')
        and not app_private.m_truthy(p->'isAnalysis')
        and not app_private.m_truthy(p->'isPros')
        and coalesce(app_private.m_ws(p->>'service'),'') not in ('مراجعة','تركيبات')
      ))
      and (not app_private.m_truthy(p->'clinic') or p->>'clinic'=p_clinic)
  ), cents as (
    select entity,method,case when amount between 0 and 10000000000 then (amount*100)::bigint end n from eligible
    where amount>0 and amount<=10000000000 and amount*100=trunc(amount*100)
  )
  select jsonb_build_object('protocol',1,'actor',v_actor,'clinic',p_clinic,'day',p_day,
      'scope','positive_exact_cents_direct_records_and_assigned_expenses_only',
      'amounts',jsonb_build_object(
       'record_cash',coalesce(sum(n) filter(where entity='records' and method<>'تحويل'),0),
       'record_transfer',coalesce(sum(n) filter(where entity='records' and method='تحويل'),0),
       'expense_cash',coalesce(sum(n) filter(where entity='expenses' and method<>'تحويل'),0),
       'expense_transfer',coalesce(sum(n) filter(where entity='expenses' and method='تحويل'),0)))
    into v_result from cents;
  return v_result;
end;
$fn$;
revoke all on function public.scoped_owner_day_finance_subset_v1(text,date) from public,anon;
grant execute on function public.scoped_owner_day_finance_subset_v1(text,date) to authenticated;
notify pgrst,'reload schema';
commit;
