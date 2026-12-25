-- Selected-clinic, owner-only read RPCs. Reuses the exact configured-clinic
-- guard from 20261225134000. No cross-clinic aggregate, writes, enrollment,
-- cache certification, or full ledger/net/close. Existing v1 contracts stay.
begin;
set local lock_timeout='3s';

create or replace function public.scoped_owner_day_activity_v2(p_clinic text,p_day date)
returns jsonb
language plpgsql stable security definer set search_path=''
set datestyle='ISO, YMD'
as $fn$
declare
  v_actor uuid:=auth.uid();
  v_appts bigint;
  v_records bigint;
  v_pros bigint;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if not app_private.owner_selected_clinic_v2(p_clinic) then
    raise exception 'day_activity_scope_unavailable' using errcode='42501';
  end if;
  if p_day is null or not isfinite(p_day) or p_day < date '0001-01-01'
      or p_day > date '9999-12-31' then
    raise exception 'invalid_day_activity_date' using errcode='22023';
  end if;
  -- The existing tenant/entity/live/date expression index bounds source
  -- reads to the requested day; all scope checks precede aggregation. Exact
  -- canonical clinic only; no inferred/unassigned/name-based coverage.
  select count(*) filter(where s.entity='appointments'),
         count(*) filter(where s.entity='records'),
         count(*) filter(where s.entity='prosthetics')
  into v_appts,v_records,v_pros
  from public.sync_rows s
  where s.user_id=v_actor and s.entity in ('appointments','records','prosthetics')
    and s.clinic_id=p_clinic and not s._deleted
    and (s.payload->>'date') collate "C"=p_day::text collate "C"
    and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload);
  return jsonb_build_object('protocol',1,'actor',v_actor,'clinic',p_clinic,'day',p_day,
    'scope','exact_assigned_live_rows_only','counts',jsonb_build_object(
      'appointment_rows',v_appts,'record_rows',v_records,'prosthetic_rows',v_pros));
end;
$fn$;
revoke all on function public.scoped_owner_day_activity_v2(text,date) from public,anon;
grant execute on function public.scoped_owner_day_activity_v2(text,date) to authenticated;

create or replace function public.scoped_owner_day_finance_subset_v2(p_clinic text,p_day date)
returns jsonb
language plpgsql stable security definer set search_path=''
set datestyle='ISO, YMD'
as $fn$
declare
  v_actor uuid:=auth.uid();
  v_result jsonb;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  perform app_private.require_finance();
  if not app_private.owner_selected_clinic_v2(p_clinic) then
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
revoke all on function public.scoped_owner_day_finance_subset_v2(text,date) from public,anon;
grant execute on function public.scoped_owner_day_finance_subset_v2(text,date) to authenticated;
notify pgrst,'reload schema';
commit;
