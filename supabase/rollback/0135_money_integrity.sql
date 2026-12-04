-- 0135 rollback: REPOSITORY pre-0135 v1 (compute/builder: 0134; get: 0131).
-- NOT the live-only optimized v2 definitions/ACLs; DO NOT blindly run in production.
-- Production requires separately approved live definitions/ACL backup, restored
-- staging tests and performance validation. This is not reconciliation/readiness.
-- Deliberately restores repository legacy permissions and integrity limitations.
-- Remove ONLY derived v3; preserve historical v1/deployed v2 rows unchanged.
-- Never modify/delete source rows or relabel snapshots. Clients must use raw data.
begin;
set local lock_timeout = '10s';

delete from public.money_month_snapshots where calc_version = 3;

-- Restore 0132 m_pct, retaining the 0133 search-path/ACL hardening. The shared
-- amount parser m_js was never changed. Remove the rate-only seam afterwards.
create or replace function app_private.m_pct(p jsonb, fb float8)
returns float8 language plpgsql immutable parallel safe
set search_path = public, app_private, pg_temp
as $$
declare s jsonb := p -> '_rateSnapshot'; v float8;
begin
  if jsonb_typeof(s) = 'object' then
    v := app_private.m_js(s -> 'doctorPct');
    if v <> 'NaN'::float8 and v <> 'Infinity'::float8 and v <> '-Infinity'::float8 then
      return least(greatest(v, 0), 100);
    end if;
  end if;
  if fb is null or fb = 'NaN'::float8 or abs(fb) = 'Infinity'::float8 then return 50; end if;
  return least(greatest(fb, 0), 100);
end
$$;
revoke all on function app_private.m_pct(jsonb, float8) from public, anon, authenticated;
drop function if exists app_private.m_rate_js(jsonb);

create or replace function public.compute_money_month(p_month text, p_doctor_pct numeric)
returns table (clinic_key text, month text, calc_version integer,
               fields jsonb, uses_fallback boolean, doctor_pct numeric)
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
set work_mem = '32MB'
as $fn$
declare
  v_uid     uuid := auth.uid();
  v_tenant  uuid;
  v_clinics text[];
  v_pct     float8;
  v_next    text;
  v_from01  text;
  v_next01  text;
begin
  if v_uid is null then
    raise exception 'compute_money_month: not authenticated' using errcode = '28000';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'compute_money_month: bad month format' using errcode = '22023';
  end if;
  if p_doctor_pct is null or p_doctor_pct < 0 or p_doctor_pct > 100 then
    raise exception 'compute_money_month: bad doctor pct' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return;
  end if;
  v_clinics := app_private.my_clinics();
  v_pct     := p_doctor_pct::float8;
  v_next    := app_private.m_next_month(p_month);
  v_from01  := p_month || '-01';
  v_next01  := v_next || '-01';

  return query
  with
  exp_agg as (
    select app_private.m_c(coalesce(sum(app_private.m_exp_amt(s.payload -> 'amount')), 0)) as v_exp
      from public.sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'expenses'
       and not s._deleted
       and (s.payload ->> 'date') >= v_from01 collate "C"
       and (s.payload ->> 'date') <  v_next01 collate "C"
  ),
  rec_date as materialized (
    select s.id,
           s.payload as p,
           (s.payload ->> 'date') as dstr,
           case when jsonb_typeof(s.payload -> 'clinic') = 'string' then s.payload ->> 'clinic' end as clinic
      from public.sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'records'
       and not s._deleted
       and (s.payload ->> 'date') >= p_month collate "C"
       and (s.payload ->> 'date') <  v_next collate "C"
  ),
  rec_inc as materialized (
    select s.payload as p
      from public.sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'records'
       and not s._deleted
       and (s.payload ->> 'incomeDate') >= p_month collate "C"
       and (s.payload ->> 'incomeDate') <  v_next collate "C"
       and not ((s.payload ->> 'date') >= p_month collate "C"
                and (s.payload ->> 'date') < v_next collate "C")
  ),
  pros_date as materialized (
    select s.payload as p,
           case when jsonb_typeof(s.payload -> 'clinic') = 'string' then s.payload ->> 'clinic' end as clinic
      from public.sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'prosthetics'
       and not s._deleted
       and (s.payload ->> 'date') >= p_month collate "C"
       and (s.payload ->> 'date') <  v_next collate "C"
  ),
  pros_debts as materialized (
    select d.id
      from public.sync_rows d
     where d.user_id = v_tenant
       and d.entity = 'debts'
       and not d._deleted
       and d.id = any (array(
             select distinct (rd.p ->> 'debtId')
               from rec_date rd
              where app_private.m_truthy(rd.p -> 'isDebtPayment')
                and app_private.m_truthy(rd.p -> 'debtId')
                and jsonb_typeof(rd.p -> 'debtId') = 'string'
           ))
       and (d.payload ->> 'type') = 'prosthetic'
  ),
  ana_agg as (
    select coalesce(sum(app_private.m_c(app_private.m_n0(x.p -> 'amount'))), 0) as v_ana
      from (
        select rd.p from rec_date rd
        union all
        select ri.p from rec_inc ri
      ) x
     where (x.p -> 'isAnalysis' in ('true'::jsonb, '1'::jsonb, '"1"'::jsonb, '"true"'::jsonb))
       and left(case when (x.p ->> 'incomeDate') is not null
                          and app_private.m_ws(x.p ->> 'incomeDate') <> ''
                          and (x.p ->> 'incomeDate') <> 'null'
                     then x.p ->> 'incomeDate'
                     else coalesce(x.p ->> 'date', '') end, 7) = p_month
  ),
  snap_miss as (
    select (
      exists (
        select 1 from rec_date rd
         where not (jsonb_typeof(rd.p -> '_rateSnapshot') = 'object'
                    and app_private.m_js(rd.p -> '_rateSnapshot' -> 'doctorPct')
                        not in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8))
      )
      or exists (
        select 1 from pros_date pd
         where not (jsonb_typeof(pd.p -> '_rateSnapshot') = 'object'
                    and app_private.m_js(pd.p -> '_rateSnapshot' -> 'doctorPct')
                        not in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8))
      )
      or exists (
        select 1 from rec_inc ri
         where app_private.m_truthy(ri.p -> 'isAnalysis')
           and not (jsonb_typeof(ri.p -> '_rateSnapshot') = 'object'
                    and app_private.m_js(ri.p -> '_rateSnapshot' -> 'doctorPct')
                        not in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8))
      )
    ) as struct_uses
  ),
  rc as (
    select rr.clinic,
           app_private.m_cash(rr.p -> 'payment') as cash,
           app_private.m_truthy(rr.p -> 'isAnalysis') as an,
           (app_private.m_ws(coalesce(rr.p ->> 'service', 'null')) = 'مراجعة') as doc_only,
           app_private.m_truthy(rr.p -> 'isDebt') as is_debt,
           app_private.m_truthy(rr.p -> 'isPros') as is_pros,
           app_private.m_truthy(rr.p -> 'isDebtPayment') as is_dp,
           (jsonb_typeof(rr.p -> 'payment') = 'string' and (rr.p ->> 'payment') = 'دين') as pay_lit,
           (app_private.m_truthy(rr.p -> 'isDebtPayment')
            and app_private.m_truthy(rr.p -> 'debtId')
            and jsonb_typeof(rr.p -> 'debtId') = 'string'
            and pd_ref.id is not null) as pd,
           app_private.m_n0(rr.p -> 'amount') as amt_f,
           rr.p as p
      from rec_date rr
      left join pros_debts pd_ref on pd_ref.id = (rr.p ->> 'debtId')
  ),
  rf as (
    select c.clinic, c.cash, c.amt_f,
           app_private.m_c(c.amt_f) as amt_c,
           app_private.m_c(c.amt_f * (app_private.m_pct(c.p, v_pct) / 100)) as share_c,
           case when c.pd then app_private.m_c(app_private.m_full(c.p)) else 0::bigint end as full_c,
           case when c.pd then app_private.m_c(app_private.m_pay_lab(c.p, v_pct)) else 0::bigint end as pdlab_c,
           case when c.pd then app_private.m_c(app_private.m_pay_clin(c.p, v_pct)) else 0::bigint end as pdclin_c,
           case when c.pd then app_private.m_c(app_private.m_pd_doc(c.p)) else 0::bigint end as pddoc_c,
           case when c.pd then app_private.m_pd_doc(c.p) else 0::float8 end as pddoc_f,
           case when c.pd then app_private.m_c(app_private.m_pay_lab(c.p, 0))    else 0::bigint end as pdlab_0,
           case when c.pd then app_private.m_c(app_private.m_pay_clin(c.p, 0))   else 0::bigint end as pdclin_0,
           case when c.pd then app_private.m_c(app_private.m_pay_lab(c.p, 100))  else 0::bigint end as pdlab_100,
           case when c.pd then app_private.m_c(app_private.m_pay_clin(c.p, 100)) else 0::bigint end as pdclin_100,
           (not c.an and not c.doc_only and not c.is_debt and not c.is_pros
              and not c.is_dp and not c.pay_lit) as fa,
           (c.is_dp and not c.pd) as fb,
           c.pd as fc,
           c.an as fd,
           (not c.an and not c.is_debt and not c.is_pros and not c.is_dp and not c.pay_lit) as fe
      from rc c
  ),
  pp as materialized (
    select pd.clinic,
           app_private.m_cash(pd.p -> 'payment') as cash,
           app_private.m_truthy(pd.p -> 'isDebt') as is_debt,
           app_private.m_n0(pd.p -> 'total') as tot_f,
           app_private.m_c(app_private.m_n0(pd.p -> 'total')) as tot_c,
           app_private.m_c(app_private.m_n0(pd.p -> 'labValue')) as lab_c,
           app_private.m_c(app_private.m_n0(pd.p -> 'clinicShare')) as clin_c,
           app_private.m_n0(pd.p -> 'doctorShare') as doc_f,
           app_private.m_c(app_private.m_n0(pd.p -> 'doctorShare')) as doc_c
      from pros_date pd
  ),
  grps as (
    select '*'::text as g, null::text as cl
    union all
    select 'c:' || n, n from (
      select clinic as n from rec_date where clinic is not null and clinic <> ''
      union
      select clinic from pp where clinic is not null and clinic <> '') names
  ),
  ra as (
    select g.g,
      count(*) filter (where f.fa) as rec_count,
      coalesce(sum(f.amt_c) filter (where (f.fa or f.fb) and f.cash), 0) as cash_c,
      coalesce(sum(f.amt_c) filter (where (f.fa or f.fb) and not f.cash), 0) as xfer_c,
      coalesce(sum(f.share_c) filter (where f.fa or f.fb), 0) as share_raw_c,
      coalesce(sum(f.full_c) filter (where f.fc), 0) as pd_full_c,
      coalesce(sum(f.pdlab_c) filter (where f.fc), 0) as pd_lab_c,
      coalesce(sum(f.pdclin_c) filter (where f.fc), 0) as pd_clin_c,
      coalesce(sum(f.pdlab_0) filter (where f.fc), 0) as pd_lab_0,
      coalesce(sum(f.pdclin_0) filter (where f.fc), 0) as pd_clin_0,
      coalesce(sum(f.pdlab_100) filter (where f.fc), 0) as pd_lab_100,
      coalesce(sum(f.pdclin_100) filter (where f.fc), 0) as pd_clin_100,
      coalesce(sum(f.pddoc_c) filter (where f.fc), 0) as pd_doc_c,
      coalesce(sum(f.pddoc_f) filter (where f.fc and f.cash), 0) as pd_doc_cash_f,
      coalesce(sum(f.pddoc_f) filter (where f.fc and not f.cash), 0) as pd_doc_xfer_f,
      coalesce(sum(f.amt_f) filter (where f.fa and f.cash), 0) as a_cash_f,
      coalesce(sum(f.amt_f) filter (where f.fb and f.cash), 0) as b_cash_f,
      coalesce(sum(f.amt_f) filter (where f.fa and not f.cash), 0) as a_xfer_f,
      coalesce(sum(f.amt_f) filter (where f.fb and not f.cash), 0) as b_xfer_f,
      coalesce(sum(f.amt_f) filter (where f.fc), 0) as pd_amt_f,
      coalesce(sum(f.amt_c) filter (where f.fb and f.cash), 0) as b_cash_c,
      coalesce(sum(f.amt_c) filter (where f.fb and not f.cash), 0) as b_xfer_c,
      count(*) filter (where f.fb) as b_count,
      count(*) filter (where f.fc) as c_count,
      coalesce(sum(f.amt_c) filter (where f.fe and f.cash), 0) as e_cash_c,
      coalesce(sum(f.amt_c) filter (where f.fe and not f.cash), 0) as e_xfer_c,
      coalesce(sum(f.amt_c) filter (where f.fd and f.cash), 0) as an_cash_c,
      coalesce(sum(f.amt_c) filter (where f.fd and not f.cash), 0) as an_xfer_c
    from grps g
    left join rf f on (g.cl is null or f.clinic = g.cl)
    group by g.g
  ),
  pa as (
    select g.g,
      count(p.cash) as pros_count,
      coalesce(sum(p.tot_c) filter (where not p.is_debt), 0) as nd_total_c,
      coalesce(sum(p.lab_c) filter (where not p.is_debt), 0) as nd_lab_c,
      coalesce(sum(p.clin_c) filter (where not p.is_debt), 0) as nd_clin_c,
      coalesce(sum(p.doc_c) filter (where not p.is_debt), 0) as nd_doc_c,
      coalesce(sum(p.doc_f) filter (where not p.is_debt and p.cash), 0) as nd_doc_cash_f,
      coalesce(sum(p.doc_f) filter (where not p.is_debt and not p.cash), 0) as nd_doc_xfer_f,
      coalesce(sum(p.tot_f) filter (where not p.is_debt), 0) as nd_total_f
    from grps g
    left join pp p on (g.cl is null or p.clinic = g.cl)
    group by g.g
  ),
  probe as (
    select (
      sm.struct_uses
      or exists (
        select 1 from ra a
         where a.pd_lab_0 is distinct from a.pd_lab_100
            or a.pd_clin_0 is distinct from a.pd_clin_100
      )
    ) as uses_fb
    from snap_miss sm
  ),
  d1 as (
    select a.g,
      a.rec_count, a.cash_c, a.xfer_c,
      (a.cash_c + a.xfer_c) as total_c,
      (case when a.share_raw_c >= 0 then div(a.share_raw_c + 50, 100)
            else -div(-a.share_raw_c + 50, 100) end) as doc_rec,
      (b.nd_total_c + a.pd_full_c) as pros_rev_c,
      (b.nd_lab_c + a.pd_lab_c) as lab_c,
      (b.nd_clin_c + a.pd_clin_c) as pros_clin_c,
      b.pros_count,
      (b.nd_doc_cash_f + a.pd_doc_cash_f) as pcash_f,
      (b.nd_doc_xfer_f + a.pd_doc_xfer_f) as pxfer_f,
      (b.nd_doc_c + a.pd_doc_c) as t_prosdoc_c,
      (a.e_cash_c + a.b_cash_c) as yt_cash_c,
      (a.e_xfer_c + a.b_xfer_c) as yt_xfer_c,
      a.an_cash_c, a.an_xfer_c,
      (a.a_cash_f + a.b_cash_f) as arch_cash_f,
      (a.a_xfer_f + a.b_xfer_f) as arch_xfer_f,
      (b.nd_total_f + a.pd_amt_f) as arch_ptotal_f,
      (a.rec_count + a.b_count + a.c_count + b.pros_count) as any_cnt
    from ra a join pa b using (g)
  ),
  d2 as (
    select d1.*,
           (d1.pcash_f + d1.pxfer_f) as pdoc_f,
           (d1.total_c - d1.doc_rec * 100) as rec_clin_c
      from d1
  ),
  d3 as (
    select d2.*,
           (d2.total_c + d2.pros_rev_c) as grand_c,
           (d2.doc_rec::float8 + d2.pdoc_f) as doctor_f,
           (d2.rec_clin_c + d2.pros_clin_c) as clinic_c
      from d2
  ),
  main_row as (
    select '*'::text as ck,
      jsonb_build_object(
        'report/recCount', t.rec_count,
        'report/recCash', t.cash_c,
        'report/recXfer', t.xfer_c,
        'report/recTotal', t.total_c,
        'report/recDoctor', t.doc_rec * 100,
        'report/recClinic', t.rec_clin_c,
        'report/prosCount', t.pros_count,
        'report/prosRevenue', t.pros_rev_c,
        'report/prosLabCost', t.lab_c,
        'report/prosProfit', t.pros_rev_c - t.lab_c,
        'report/prosDoctor', app_private.m_c(t.pdoc_f),
        'report/prosClinic', t.pros_clin_c,
        'report/doctorTotal', app_private.m_c(t.doctor_f),
        'report/clinicTotal', t.clinic_c,
        'report/grandTotal', t.grand_c,
        'treasury/cash', t.cash_c,
        'treasury/xfer', t.xfer_c,
        'treasury/prosDoc', t.t_prosdoc_c,
        'treasury/prosPaid', t.pros_rev_c,
        'treasury/grand', t.cash_c + t.xfer_c + t.pros_rev_c,
        'analyses/total', t.an_cash_c + t.an_xfer_c,
        'analyses/cash', t.an_cash_c,
        'analyses/transfer', t.an_xfer_c,
        'archive/cash', app_private.m_c(t.arch_cash_f),
        'archive/xfer', app_private.m_c(t.arch_xfer_f),
        'archive/prosDoc', app_private.m_c(t.pdoc_f),
        'archive/prosTotal', app_private.m_c(t.arch_ptotal_f),
        'archive/total', app_private.m_c(t.arch_cash_f + t.arch_xfer_f + t.arch_ptotal_f),
        'archive/inMem', case when t.any_cnt > 0 then 1 else 0 end,
        'yt/cash', t.yt_cash_c,
        'yt/xfer', t.yt_xfer_c,
        'yt/prosDoc', app_private.m_c(t.pdoc_f),
        'yt/prosCash', app_private.m_c(t.pcash_f),
        'yt/prosXfer', app_private.m_c(t.pxfer_f),
        'yr/analyses', (select v_ana from ana_agg),
        'exp/total', (select v_exp from exp_agg)) as fields
      from d3 t where t.g = '*'
  ),
  clinic_rows as (
    select substr(t.g, 3) as nm, t.grand_c, t.doctor_f, t.clinic_c, t.lab_c
      from d3 t
     where t.g <> '*'
       and (t.grand_c <> 0 or t.doctor_f <> 0 or t.clinic_c <> 0)
  ),
  clinic_ord as (
    select c.*, (row_number() over (order by c.grand_c desc, c.nm collate "C" asc) - 1) as ord
      from clinic_rows c
  ),
  out_rows as (
    select m.ck as clinic_key, m.fields from main_row m
    union all
    select 'c:' || o.nm as clinic_key,
           jsonb_build_object('revenue', o.grand_c,
                              'doctor', app_private.m_c(o.doctor_f),
                              'clinicShare', o.clinic_c,
                              'lab', o.lab_c,
                              'ord', o.ord) as fields
      from clinic_ord o
  )
  select o.clinic_key, p_month, 1, o.fields, pr.uses_fb, p_doctor_pct
    from out_rows o
   cross join probe pr
   where v_clinics is null
      or (o.clinic_key like 'c:%' and substr(o.clinic_key, 3) = any (v_clinics));
end
$fn$;
revoke all on function public.compute_money_month(text, numeric) from public, anon;
grant execute on function public.compute_money_month(text, numeric) to authenticated;

create or replace function public.get_money_snapshots(p_months text[])
returns table (clinic_key text, month text, calc_version integer,
               fields jsonb, uses_fallback boolean, doctor_pct numeric)
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_uid     uuid := auth.uid();
  v_tenant  uuid;
  v_clinics text[];
  m         text;
  v_fp      text;
begin
  if v_uid is null then
    raise exception 'get_money_snapshots: not authenticated' using errcode = '28000';
  end if;
  if p_months is null or coalesce(array_length(p_months, 1), 0) = 0 then
    return;
  end if;
  if array_length(p_months, 1) > 36 then
    raise exception 'get_money_snapshots: too many months' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_months) u(x) where u.x is null or u.x !~ '^[0-9]{4}-[0-9]{2}$') then
    raise exception 'get_money_snapshots: bad month format' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return;
  end if;
  v_clinics := app_private.my_clinics();
  for m in select distinct s0.month
             from public.money_month_snapshots s0
            where s0.user_id = v_tenant
              and s0.month = any (p_months)
              and (v_clinics is null
                   or (s0.clinic_key like 'c:%'
                       and substr(s0.clinic_key, 3) = any (v_clinics)))
            order by 1 loop
    select f.fp into v_fp from public.money_month_fp(v_tenant, m) f;
    return query
      select s.clinic_key, s.month, s.calc_version, s.fields, s.uses_fallback, s.doctor_pct
        from public.money_month_snapshots s
       where s.user_id = v_tenant
         and s.month = m
         and s.fp = v_fp
         and (v_clinics is null
              or (s.clinic_key like 'c:%'
                  and substr(s.clinic_key, 3) = any (v_clinics)));
  end loop;
end;
$fn$;
revoke all on function public.get_money_snapshots(text[]) from public, anon;
grant execute on function public.get_money_snapshots(text[]) to authenticated;

create or replace function public.build_money_snapshots(p_limit integer default 24)
returns integer
language plpgsql
volatile
security definer
set search_path = public, app_private, pg_temp
set work_mem = '32MB'
set statement_timeout = 0
as $fn$
declare
  r          record;
  v_cfg      jsonb;
  v_rates_on boolean;
  v_pct      numeric;
  v_fp       text;
  v_built    integer := 0;
  v_cur      text := to_char((now() at time zone 'utc'), 'YYYY-MM');
begin
  if p_limit is null or p_limit < 1 then
    p_limit := 24;
  end if;

  for r in
    select x.user_id, x.month
      from (
        select s.user_id, substr(s.payload ->> 'date', 1, 7) as month
          from public.sync_rows s
         where s.entity in ('records', 'prosthetics', 'expenses')
           and not s._deleted
           and substr(s.payload ->> 'date', 1, 7) ~ '^[0-9]{4}-[0-9]{2}$'
        union
        select s.user_id, substr(s.payload ->> 'incomeDate', 1, 7)
          from public.sync_rows s
         where s.entity = 'records'
           and not s._deleted
           and substr(s.payload ->> 'incomeDate', 1, 7) ~ '^[0-9]{4}-[0-9]{2}$'
      ) x
     where x.month < v_cur
       and exists (select 1 from auth.users u where u.id = x.user_id)
     order by x.month desc, x.user_id
  loop
    exit when v_built >= p_limit;

    begin
    select s.payload -> 'value' into v_cfg
      from public.sync_rows s
     where s.user_id = r.user_id and s.entity = 'settings' and s.id = 'app.config';

    v_rates_on := case
      when v_cfg is null then false
      when v_cfg ? 'ratesEnabled' then (v_cfg -> 'ratesEnabled') = 'true'::jsonb
      when (v_cfg -> 'doctorPct' is not null and v_cfg -> 'doctorPct' <> 'null'::jsonb)
        or (jsonb_typeof(v_cfg -> 'clinicRates') = 'object'
            and jsonb_typeof(v_cfg -> 'clinicRates' -> 'clinics') = 'object'
            and v_cfg -> 'clinicRates' -> 'clinics' <> '{}'::jsonb) then true
      else false
    end;

    if not v_rates_on then
      v_pct := 0;
    else
      v_pct := case
        when (v_cfg ->> 'doctorPct') ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$'
          then least(greatest((v_cfg ->> 'doctorPct')::numeric, 0), 100)
        else 50
      end;
    end if;

    select f.fp into v_fp from public.money_month_fp(r.user_id, r.month) f;
    if exists (
      select 1
        from public.money_month_snapshots s
       where s.user_id = r.user_id
         and s.month = r.month
         and s.clinic_key = '*'
         and s.fp = v_fp
         and s.calc_version = 1
         and s.doctor_pct is not distinct from v_pct
    ) then
      continue;
    end if;

    perform set_config(
      'request.jwt.claims',
      json_build_object('sub', r.user_id::text, 'role', 'authenticated')::text,
      true);

    insert into public.money_month_snapshots as t
           (user_id, clinic_key, month, calc_version, fields, uses_fallback,
            doctor_pct, fp, built_at, built_by)
    select r.user_id, c.clinic_key, r.month, c.calc_version, c.fields,
           c.uses_fallback, c.doctor_pct, v_fp, now(), null
      from public.compute_money_month(r.month, v_pct) c
    on conflict (user_id, clinic_key, month) do update
       set calc_version  = excluded.calc_version,
           fields        = excluded.fields,
           uses_fallback = excluded.uses_fallback,
           doctor_pct    = excluded.doctor_pct,
           fp            = excluded.fp,
           built_at      = now(),
           built_by      = excluded.built_by;

    v_built := v_built + 1;
    exception when others then
      raise warning 'build_money_snapshots(% %): %', r.user_id, r.month, sqlerrm;
    end;
  end loop;
  return v_built;
end
$fn$;
revoke all on function public.build_money_snapshots(integer) from public, anon, authenticated;
revoke all on function public.upsert_money_snapshots(text, text, jsonb) from public, anon;
grant execute on function public.upsert_money_snapshots(text, text, jsonb) to authenticated;
revoke all on table public.money_month_snapshots from public, anon, authenticated;

commit;
