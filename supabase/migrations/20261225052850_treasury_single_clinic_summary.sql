-- Exact authorized single-clinic treasury receipts and assigned expenses.
-- This is NOT consolidated profit or a closing/opening balance. No global
-- expense allocation or frozen owner-level data are inferred.
begin;
set local lock_timeout='5s';
create or replace function public.treasury_single_clinic_summary(
  p_month text, p_clinic text
) returns jsonb
language plpgsql stable security definer set search_path=''
as $fn$
declare v_actor uuid := auth.uid(); v_tenant uuid; v_cl text[]; v_next text; v_result jsonb;
begin
  if v_actor is null then
    raise exception 'not_authenticated' using errcode='28000';
  end if;
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  v_cl := app_private.my_clinics();
  -- Never use this RPC as an owner report or choose from a multi-clinic grant.
  -- Actual authorization comes from the live server, not caller-supplied IDs.
  if v_tenant is null or v_cl is null or cardinality(v_cl) <> 1
    or p_clinic is null or btrim(p_clinic)='' or p_clinic is distinct from v_cl[1]
  then raise exception 'clinic_scope_required' using errcode='42501'; end if;
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'invalid_month' using errcode='22023';
  end if;
  v_next := app_private.m_next_month(p_month);
  with dated as materialized (
    select s.entity,s.id,s.payload p
    from public.sync_rows s
    where s.user_id=v_tenant and s.clinic_id=p_clinic
      and s.entity in ('records','prosthetics','expenses') and not s._deleted
      and (s.payload->>'date') collate "C" >= p_month collate "C"
      and (s.payload->>'date') collate "C" < v_next collate "C"
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
  ), rec as (
    select r.id,r.p,app_private.m_truthy(r.p->'isDebtPayment') as debt_pay,
      d.debt_type
    from dated r
    left join lateral (
      select d.payload->>'type' as debt_type
      from public.sync_rows d
      where d.user_id=v_tenant and d.entity='debts' and d.clinic_id=p_clinic
        and d.id=r.p->>'debtId'
        and jsonb_typeof(r.p->'debtId')='string'
        and app_private.m_truthy(r.p->'isDebtPayment')
        and not d._deleted
        and app_private.can_see_row(d.entity,d.id,d.clinic_id,d.payload)
    ) d on true
    where r.entity='records'
  ), analysis_income as (
    select r.id,r.p from dated r
      where r.entity='records'
        and r.p->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb)
        and (coalesce(app_private.m_ws(r.p->>'incomeDate'),'')='' or r.p->>'incomeDate'='null')
    union all
    select s.id,s.payload from public.sync_rows s
      where s.user_id=v_tenant and s.clinic_id=p_clinic
        and s.entity='records' and not s._deleted
        and s.payload->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb)
        and (s.payload->>'incomeDate') collate "C" >= p_month collate "C"
        and (s.payload->>'incomeDate') collate "C" < v_next collate "C"
        and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
  ), entry as (
    select 'clinic' kind, app_private.m_cash(p->'payment') cash,
      app_private.m_c(app_private.m_n0(p->'amount')) cents,
      not coalesce(jsonb_typeof(p->'clinic')='string' and p->>'clinic'=p_clinic,false) ambiguous
    from rec where (debt_pay and debt_type in ('regular','treatment','normal')) or (
      not debt_pay and not app_private.m_truthy(p->'isAnalysis')
      and coalesce(app_private.m_ws(p->>'service'),'') <> 'مراجعة'
      and not app_private.m_truthy(p->'isDebt') and not app_private.m_truthy(p->'isPros')
      and (p->>'payment') is distinct from 'دين')
    union all
    select 'pros',app_private.m_cash(p->'payment'),app_private.m_c(app_private.m_full(p)),
      not coalesce(jsonb_typeof(p->'clinic')='string' and p->>'clinic'=p_clinic,false)
    from rec where debt_pay and debt_type='prosthetic'
    union all
    select 'pros',app_private.m_cash(p->'payment'),app_private.m_c(app_private.m_n0(p->'total')),
      not coalesce(jsonb_typeof(p->'clinic')='string' and p->>'clinic'=p_clinic,false)
    from dated where entity='prosthetics' and not app_private.m_truthy(p->'isDebt')
    union all
    select 'anal',app_private.m_cash(p->'payment'),app_private.m_c(app_private.m_n0(p->'amount')),false
    from analysis_income where coalesce(id,'') not in ('','null')
    union all
    select 'exp',
      coalesce(app_private.m_ws(p->>'payment'),'')='' or app_private.m_cash(p->'payment'),
      app_private.m_c(app_private.m_exp_amt(p->'amount')),false
    from dated where entity='expenses'
  ), by_kind as (
    select kind,coalesce(sum(cents) filter(where cash),0) cash,
      coalesce(sum(cents) filter(where not cash),0) xfer
    from entry group by kind
  )
  -- If a linked debt is absent/inaccessible/ambiguous, its payment could be
  -- a gross prosthetic receipt. Never guess that it was a regular one.
  -- Likewise, a conflicting payload clinic or legacy expense amount is
  -- unavailable, not zero. No fact about a foreign clinic is disclosed.
  select case when
    exists(select 1 from rec where debt_pay and
      (debt_type is null or debt_type not in ('regular','treatment','normal','prosthetic')))
    or exists(select 1 from entry where ambiguous)
    or exists (
      select 1 from dated d where d.entity='expenses'
        and d.p ? 'amount' and jsonb_typeof(d.p->'amount') not in ('number','null')
        and not (
          jsonb_typeof(d.p->'amount')='string' and
          (app_private.m_ws(d.p->>'amount')='' or
           app_private.m_ws(d.p->>'amount') ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$')
        )
    ) then null else jsonb_build_object(
    'month',p_month,'version',1,'actor',v_actor,'tenant',v_tenant,
    'allScope',false,'clinic',p_clinic,'expenseScope','assigned_only',
    'clinicCash',coalesce((select cash from by_kind where kind='clinic'),0),
    'clinicXfer',coalesce((select xfer from by_kind where kind='clinic'),0),
    'prosCash',coalesce((select cash from by_kind where kind='pros'),0),
    'prosXfer',coalesce((select xfer from by_kind where kind='pros'),0),
    'analCash',coalesce((select cash from by_kind where kind='anal'),0),
    'analXfer',coalesce((select xfer from by_kind where kind='anal'),0),
    'expCash',coalesce((select cash from by_kind where kind='exp'),0),
    'expXfer',coalesce((select xfer from by_kind where kind='exp'),0),
    'clinics',jsonb_build_object(p_clinic,coalesce((select sum(cents) from entry where kind in ('clinic','pros')),0))
  ) end into v_result;
  return v_result;
end $fn$;
revoke all on function public.treasury_single_clinic_summary(text,text) from public,anon;
grant execute on function public.treasury_single_clinic_summary(text,text) to authenticated;
notify pgrst,'reload schema';
commit;
