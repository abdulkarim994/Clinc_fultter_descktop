-- Selected-month treasury gross receipts, not the doctor's profit share.
-- Returns only cent totals and clinic totals, not raw financial/patient rows.
begin;
set local lock_timeout='5s';
create or replace function public.treasury_month_summary(p_month text)
returns jsonb
language plpgsql stable security definer set search_path=''
as $fn$
declare v_tenant uuid; v_next text; v_all boolean; v_result jsonb;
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
  v_all := app_private.my_clinics() is null;
  -- The client owner-only parser is not an authorization boundary.
  -- A restricted member or delegated admin must never get this report's
  -- unscoped/frozen-account values or infer other clinic labels.
  if v_tenant is distinct from auth.uid() or not v_all then
    raise exception 'treasury_owner_scope_required' using errcode='42501';
  end if;
  with dated as materialized (
    select s.entity,s.id,s.payload p
    from public.sync_rows s
    where s.user_id=v_tenant and s.entity in ('records','prosthetics','expenses')
      and not s._deleted
      and (s.payload->>'date') collate "C" >= p_month collate "C"
      and (s.payload->>'date') collate "C" < v_next collate "C"
      and (v_all or app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload))
  ), rec as (
    select r.id,r.p,
      app_private.m_truthy(r.p->'isDebtPayment') as debt_pay,
      exists (
        select 1 from public.sync_rows d
        where d.user_id=v_tenant and d.entity='debts'
          and d.id=r.p->>'debtId'
          and jsonb_typeof(r.p->'debtId')='string'
          and app_private.m_truthy(r.p->'debtId')
          and not d._deleted and d.payload->>'type'='prosthetic'
          and (v_all or app_private.can_see_row(d.entity,d.id,d.clinic_id,d.payload))
      ) as pros_link
    from dated r where r.entity='records'
  ), analysis_income as (
    select r.id,r.p from dated r
      where r.entity='records'
        and r.p->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb)
        and (coalesce(app_private.m_ws(r.p->>'incomeDate'),'')='' or r.p->>'incomeDate'='null')
    union all
    select s.id,s.payload from public.sync_rows s
      where s.user_id=v_tenant and s.entity='records' and not s._deleted
        and s.payload->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb)
        and (s.payload->>'incomeDate') collate "C" >= p_month collate "C"
        and (s.payload->>'incomeDate') collate "C" < v_next collate "C"
        and (v_all or app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload))
  ), entry as (
    select 'clinic' kind, case when jsonb_typeof(p->'clinic')='string' then p->>'clinic' end clinic, app_private.m_cash(p->'payment') cash,
      app_private.m_c(app_private.m_n0(p->'amount')) cents
    from rec where (debt_pay and not pros_link) or (
      not debt_pay and not app_private.m_truthy(p->'isAnalysis')
      and coalesce(app_private.m_ws(p->>'service'),'') <> 'مراجعة'
      and not app_private.m_truthy(p->'isDebt') and not app_private.m_truthy(p->'isPros')
      and (p->>'payment') is distinct from 'دين')
    union all
    select 'pros',case when jsonb_typeof(p->'clinic')='string' then p->>'clinic' end,app_private.m_cash(p->'payment'),
      app_private.m_c(app_private.m_full(p)) from rec where debt_pay and pros_link
    union all
    select 'pros',case when jsonb_typeof(p->'clinic')='string' then p->>'clinic' end,app_private.m_cash(p->'payment'),
      app_private.m_c(app_private.m_n0(p->'total'))
    from dated where entity='prosthetics' and not app_private.m_truthy(p->'isDebt')
    union all
    select 'anal',null,app_private.m_cash(p->'payment'),app_private.m_c(app_private.m_n0(p->'amount'))
    from analysis_income where coalesce(id,'') not in ('','null')
    union all
    select 'exp',null,
      coalesce(app_private.m_ws(p->>'payment'),'')='' or app_private.m_cash(p->'payment'),
      app_private.m_c(app_private.m_exp_amt(p->'amount'))
    from dated where entity='expenses'
  ), by_kind as (
    select kind,coalesce(sum(cents) filter(where cash),0) cash,
      coalesce(sum(cents) filter(where not cash),0) xfer
    from entry group by kind
  ), by_clinic as (
    select clinic,sum(cents) cents from entry
    where kind in ('clinic','pros') and clinic is not null group by clinic
  )
  -- Legacy nonnumeric expense strings can be coerced by SQLite differently
  -- from PostgreSQL. Refuse the summary instead of silently declaring zero.
  select case when exists (
    select 1 from dated d where d.entity='expenses'
      and d.p ? 'amount' and jsonb_typeof(d.p->'amount') not in ('number','null')
      and not (
        jsonb_typeof(d.p->'amount')='string' and
        (app_private.m_ws(d.p->>'amount')='' or
         app_private.m_ws(d.p->>'amount') ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$')
      )
  ) then null else jsonb_build_object(
    'month',p_month,'version',1,
    'actor',auth.uid(),'tenant',v_tenant,'allScope',v_all,
    'clinicCash',coalesce((select cash from by_kind where kind='clinic'),0),
    'clinicXfer',coalesce((select xfer from by_kind where kind='clinic'),0),
    'prosCash',coalesce((select cash from by_kind where kind='pros'),0),
    'prosXfer',coalesce((select xfer from by_kind where kind='pros'),0),
    'analCash',coalesce((select cash from by_kind where kind='anal'),0),
    'analXfer',coalesce((select xfer from by_kind where kind='anal'),0),
    'expCash',coalesce((select cash from by_kind where kind='exp'),0),
    'expXfer',coalesce((select xfer from by_kind where kind='exp'),0),
    'clinics',coalesce((select jsonb_object_agg(clinic,cents) from by_clinic),'{}'::jsonb)
  ) end into v_result;
  return v_result;
end $fn$;
revoke all on function public.treasury_month_summary(text) from public,anon;
grant execute on function public.treasury_month_summary(text) to authenticated;
notify pgrst,'reload schema';
commit;
