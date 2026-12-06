-- 0138 — reconcile deployed money v2 with app calculation/provenance v3.
-- Retains the deployed optimization: aggregate overall and per clinic in one
-- grouped pass, without joining every source row to every clinic.
-- 0135 semantics are retained, including rate probes and per-row rounding.
-- Historical v1/deployed v2 are NOT relabelled. Source rows are never changed.
-- Rollback: supabase/rollback/0138_money_v3_compat.sql
begin;
set local lock_timeout = '10s';

-- v2 already exists in deployed SQL with legacy write/download permissions.
-- After this revocation, built_by IS NULL + calc_version=3 denotes server output.
-- Keep the legacy RPC definition for compatibility/rollback, not client execution.
revoke all on function public.upsert_money_snapshots(text, text, jsonb)
  from public, anon, authenticated;
revoke all on table public.money_month_snapshots from public, anon, authenticated;

-- Rate-only seam: keep m_js's accepted syntax/coercion and all amount callers.
-- PostgreSQL rejects float input that overflows OR rounds down to zero; Dart
-- returns a nonfinite value OR finite zero respectively. Only retry the range
-- error, using exact numeric magnitude to distinguish those two cases.
create or replace function app_private.m_rate_js(j jsonb)
returns float8 language plpgsql immutable parallel safe
set search_path = public, app_private, pg_temp
as $$
declare t text;
begin
  return app_private.m_js(j);
exception when numeric_value_out_of_range then
  -- m_js has already validated string syntax (or received a JSON number).
  t := app_private.m_ws(j #>> '{}');
  t := translate(t, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
  t := replace(replace(replace(t, '٫', '.'), '٬', ''), '،', '');
  if abs(t::numeric) < 1 then return 0; end if;
  return 'NaN'::float8;
end
$$;
revoke all on function app_private.m_rate_js(jsonb) from public, anon, authenticated;

-- Same effectiveDoctorPct rules as 0132, only the rate conversion is protected.
-- Rollback explicitly restores m_pct before removing m_rate_js.
create or replace function app_private.m_pct(p jsonb, fb float8)
returns float8 language plpgsql immutable parallel safe
set search_path = public, app_private, pg_temp
as $$
declare s jsonb := p -> '_rateSnapshot'; v float8;
begin
  if jsonb_typeof(s) = 'object' then
    v := app_private.m_rate_js(s -> 'doctorPct');
    if v <> 'NaN'::float8 and v <> 'Infinity'::float8 and v <> '-Infinity'::float8 then
      return least(greatest(v, 0), 100);
    end if;
  end if;
  if fb is null or fb = 'NaN'::float8 or abs(fb) = 'Infinity'::float8 then return 50; end if;
  return least(greatest(fb, 0), 100);
end
$$;
revoke all on function app_private.m_pct(jsonb, float8) from public, anon, authenticated;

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
    -- SQLite monthExpenseTotals sums ROUND(amount*100) per row, not ROUND(SUM).
    select coalesce(sum(app_private.m_c(app_private.m_exp_amt(s.payload -> 'amount'))), 0) as v_exp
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
  rc as materialized (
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
           rr.p as p,
           case when jsonb_typeof(rr.p -> '_rateSnapshot') = 'object'
                then app_private.m_rate_js(rr.p -> '_rateSnapshot' -> 'doctorPct') end as snap_pct
      from rec_date rr
      left join pros_debts pd_ref on pd_ref.id = (rr.p ->> 'debtId')
  ),
  snap_miss as (
    -- Reuse the parsed record rate; absence differs from frozen null/zero.
    select (exists (
      select 1 from rc c where not c.an
       and (c.snap_pct is null or c.snap_pct in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8))
    ) or exists (
      select 1 from pros_date p
       where not app_private.m_truthy(p.p -> 'isAnalysis')
         and (jsonb_typeof(p.p -> '_rateSnapshot') = 'object'
              and app_private.m_rate_js(p.p -> '_rateSnapshot' -> 'doctorPct')
                  not in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8)) is not true
    )) as struct_uses
  ),
  rf as (
    select c.clinic, c.cash, c.amt_f,
           app_private.m_c(c.amt_f) as amt_c,
            -- shareCents(toCents(amount), pct): round base BEFORE the percentage.
            app_private.m_round(app_private.m_c(c.amt_f)::float8 * (case when c.snap_pct is null or c.snap_pct in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8) then v_pct else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_c,
            app_private.m_round(app_private.m_c(c.amt_f)::float8 * (case when c.snap_pct is null or c.snap_pct in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8) then 0 else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_0,
            app_private.m_round(app_private.m_c(c.amt_f)::float8 * (case when c.snap_pct is null or c.snap_pct in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8) then 100 else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_100,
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
  ra as (
    select case when grouping(f.clinic)=1 then '*' else 'c:' || f.clinic end as g,
      count(*) filter (where f.fa) as rec_count,
      coalesce(sum(f.amt_c) filter (where (f.fa or f.fb) and f.cash), 0) as cash_c,
      coalesce(sum(f.amt_c) filter (where (f.fa or f.fb) and not f.cash), 0) as xfer_c,
       coalesce(sum(f.share_c) filter (where f.fa or f.fb), 0) as share_raw_c,
       coalesce(sum(f.share_0) filter (where f.fa or f.fb), 0) as share_raw_0,
       coalesce(sum(f.share_100) filter (where f.fa or f.fb), 0) as share_raw_100,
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
    from rf f
    group by grouping sets ((), (f.clinic))
    having grouping(f.clinic)=1 or (f.clinic is not null and f.clinic <> '')
  ),
  pa as (
    select case when grouping(p.clinic)=1 then '*' else 'c:' || p.clinic end as g,
      count(p.cash) as pros_count,
      coalesce(sum(p.tot_c) filter (where not p.is_debt), 0) as nd_total_c,
      coalesce(sum(p.lab_c) filter (where not p.is_debt), 0) as nd_lab_c,
      coalesce(sum(p.clin_c) filter (where not p.is_debt), 0) as nd_clin_c,
      coalesce(sum(p.doc_c) filter (where not p.is_debt), 0) as nd_doc_c,
      coalesce(sum(p.doc_f) filter (where not p.is_debt and p.cash), 0) as nd_doc_cash_f,
      coalesce(sum(p.doc_f) filter (where not p.is_debt and not p.cash), 0) as nd_doc_xfer_f,
      coalesce(sum(p.tot_f) filter (where not p.is_debt), 0) as nd_total_f
    from pp p
    group by grouping sets ((), (p.clinic))
    having grouping(p.clinic)=1 or (p.clinic is not null and p.clinic <> '')
  ),
  probe as (
    select (
      sm.struct_uses
      or exists (
        select 1 from ra a
         where a.pd_lab_0 is distinct from a.pd_lab_100
            or a.pd_clin_0 is distinct from a.pd_clin_100
            -- Truthy analyses skip the structural check but regular debt pays
            -- still contribute shares. Compare FINAL whole units per group.
            or (case when a.share_raw_0 >= 0 then div(a.share_raw_0 + 50, 100)
                     else -div(-a.share_raw_0 + 50, 100) end)
               is distinct from
               (case when a.share_raw_100 >= 0 then div(a.share_raw_100 + 50, 100)
                     else -div(-a.share_raw_100 + 50, 100) end)
      )
    ) as uses_fb
    from snap_miss sm
  ),
  d1 as (
    select coalesce(a.g, b.g) as g,
      coalesce(a.rec_count, 0) as rec_count, coalesce(a.cash_c, 0) as cash_c, coalesce(a.xfer_c, 0) as xfer_c,
      (coalesce(a.cash_c, 0) + coalesce(a.xfer_c, 0)) as total_c,
      -- Preserve historical whole-unit doctor rounding, independently per group.
      (case when coalesce(a.share_raw_c, 0) >= 0 then div(coalesce(a.share_raw_c, 0) + 50, 100)
            else -div(-coalesce(a.share_raw_c, 0) + 50, 100) end) as doc_rec,
      (coalesce(b.nd_total_c, 0) + coalesce(a.pd_full_c, 0)) as pros_rev_c,
      (coalesce(b.nd_lab_c, 0) + coalesce(a.pd_lab_c, 0)) as lab_c,
      (coalesce(b.nd_clin_c, 0) + coalesce(a.pd_clin_c, 0)) as pros_clin_c,
      coalesce(b.pros_count, 0) as pros_count,
      (coalesce(b.nd_doc_cash_f, 0) + coalesce(a.pd_doc_cash_f, 0)) as pcash_f,
      (coalesce(b.nd_doc_xfer_f, 0) + coalesce(a.pd_doc_xfer_f, 0)) as pxfer_f,
      (coalesce(b.nd_doc_c, 0) + coalesce(a.pd_doc_c, 0)) as t_prosdoc_c,
      (coalesce(a.e_cash_c, 0) + coalesce(a.b_cash_c, 0)) as yt_cash_c,
      (coalesce(a.e_xfer_c, 0) + coalesce(a.b_xfer_c, 0)) as yt_xfer_c,
      coalesce(a.an_cash_c, 0) as an_cash_c, coalesce(a.an_xfer_c, 0) as an_xfer_c,
      (coalesce(a.a_cash_f, 0) + coalesce(a.b_cash_f, 0)) as arch_cash_f,
      (coalesce(a.a_xfer_f, 0) + coalesce(a.b_xfer_f, 0)) as arch_xfer_f,
      (coalesce(b.nd_total_f, 0) + coalesce(a.pd_amt_f, 0)) as arch_ptotal_f,
      (coalesce(a.rec_count, 0) + coalesce(a.b_count, 0) + coalesce(a.c_count, 0) + coalesce(b.pros_count, 0)) as any_cnt
    from ra a full join pa b using (g)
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
  select o.clinic_key, p_month, 3, o.fields, pr.uses_fb, p_doctor_pct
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
  if exists (select 1 from unnest(p_months) u(x) where u.x is null or u.x !~ '^[0-9]{4}-(0[1-9]|1[0-2])$') then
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
              and s0.calc_version = 3
              and s0.built_by is null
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
         and s.calc_version = 3
         and s.built_by is null
         and (v_clinics is null
              or (s.clinic_key like 'c:%'
                  and substr(s.clinic_key, 3) = any (v_clinics)));
  end loop;
end;
$fn$;
revoke all on function public.get_money_snapshots(text[]) from public, anon;
grant execute on function public.get_money_snapshots(text[]) to authenticated;

-- Existing cron schedule calls this definition; no scheduler change is needed.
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
  v_dp       float8;
  v_pct      numeric;
  v_fp       text;
  v_rows     jsonb;
  v_built    integer := 0;
  v_cur      text := to_char((now() at time zone 'utc'), 'YYYY-MM');
  v_sub      text := current_setting('request.jwt.claim.sub', true);
  v_role     text := current_setting('request.jwt.claim.role', true);
  v_claims   text := current_setting('request.jwt.claims', true);
begin
  if p_limit is null or p_limit < 1 then
    p_limit := 24;
  end if;

  for r in
    select x.user_id, x.month
      from (
        -- Include tombstones: deleting the last live row still needs a rebuild.
        select s.user_id, substr(s.payload ->> 'date', 1, 7) as month
          from public.sync_rows s
         where s.entity in ('records', 'prosthetics', 'expenses')
        union
        select s.user_id, substr(s.payload ->> 'incomeDate', 1, 7)
          from public.sync_rows s
         where s.entity = 'records'
        union
        -- Also visit months after physical source removal/date moves.
        select s.user_id, s.month from public.money_month_snapshots s
      ) x
     where x.month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
       and x.month < v_cur
       and exists (select 1 from auth.users u where u.id = x.user_id)
     order by x.month desc, x.user_id
  loop
    exit when v_built >= p_limit;
    begin
      -- Serialize concurrent builders for the same tenant/month (transactional).
      perform pg_advisory_xact_lock(hashtextextended('money-snapshots:' || r.user_id::text || ':' || r.month, 0));
      select s.payload -> 'value' into v_cfg
        from public.sync_rows s
       where s.user_id = r.user_id and s.entity = 'settings' and s.id = 'app.config'
         and not s._deleted;

      -- Actual ratesFeatureEnabled: explicit non-null flag must be boolean true;
      -- null is absent, with legacy doctorPct/clinicRates enabling the feature.
      v_rates_on := case
        when v_cfg -> 'ratesEnabled' is not null and v_cfg -> 'ratesEnabled' <> 'null'::jsonb
          then v_cfg -> 'ratesEnabled' = 'true'::jsonb
        when (v_cfg -> 'doctorPct' is not null and v_cfg -> 'doctorPct' <> 'null'::jsonb)
          or (jsonb_typeof(v_cfg -> 'clinicRates' -> 'clinics') = 'object'
              and v_cfg -> 'clinicRates' -> 'clinics' <> '{}'::jsonb) then true
        else false
      end;
      -- moneyDoctorPctOf / resolveDoctorPct: zero is valid, only missing/null/
      -- blank/invalid/nonfinite defaults to 50 when enabled. m_rate_js folds Arabic.
      v_pct := 0;
      if v_rates_on then
        v_pct := 50;
        if v_cfg -> 'doctorPct' is not null and v_cfg -> 'doctorPct' <> 'null'::jsonb
           and app_private.m_ws(v_cfg ->> 'doctorPct') <> '' then
          v_dp := app_private.m_rate_js(v_cfg -> 'doctorPct');
          if v_dp not in ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8) then
            v_pct := least(greatest(v_dp, 0), 100)::numeric;
          end if;
        end if;
      end if;

      -- auth.uid() implementations may prefer the scalar sub over claims JSON.
      -- Override ALL three, and restore before continue/write and on any error.
      perform set_config('request.jwt.claim.sub', r.user_id::text, true);
      perform set_config('request.jwt.claim.role', 'authenticated', true);
      perform set_config('request.jwt.claims',
        json_build_object('sub', r.user_id::text, 'role', 'authenticated')::text, true);
      if app_private.my_tenant() is distinct from r.user_id or app_private.my_clinics() is not null then
        raise exception 'snapshot source user is not an unrestricted tenant owner';
      end if;

      -- Stable fingerprint and computation share ONE statement snapshot, so an
      -- intervening source edit cannot attach an old fingerprint to new totals.
      select f.fp, (select jsonb_agg(to_jsonb(c) order by c.clinic_key)
                      from public.compute_money_month(r.month, v_pct) c)
        into v_fp, v_rows
        from public.money_month_fp(r.user_id, r.month) f;

      perform set_config('request.jwt.claim.sub', v_sub, true);
      perform set_config('request.jwt.claim.role', v_role, true);
      perform set_config('request.jwt.claims', v_claims, true);

      if v_rows is null or not v_rows @> '[{"clinic_key":"*","calc_version":3}]'::jsonb then
        raise exception 'incomplete server money computation';
      end if;
      -- Skip only an EXACT valid server-built set, not merely an intact '*'.
      -- Computing once avoids duplicating Dart's nonzero-clinic inclusion rules.
      if not exists (
        select 1
          from jsonb_to_recordset(v_rows) c(clinic_key text, calc_version integer,
                 fields jsonb, uses_fallback boolean, doctor_pct numeric)
          full join (select s.* from public.money_month_snapshots s
                      where s.user_id = r.user_id and s.month = r.month) old
            on old.clinic_key = c.clinic_key
         where c.clinic_key is null or old.clinic_key is null
            or old.built_by is not null
            or old.fp is distinct from v_fp
            or old.calc_version is distinct from c.calc_version
            or old.fields is distinct from c.fields
            or old.uses_fallback is distinct from c.uses_fallback
            or old.doctor_pct is distinct from c.doctor_pct
      ) then
        continue;
      end if;

      -- The exception block is a subtransaction: failed INSERT restores every
      -- deleted old key. Successful replacement removes obsolete clinic keys.
      delete from public.money_month_snapshots s
       where s.user_id = r.user_id and s.month = r.month;
      insert into public.money_month_snapshots
             (user_id, clinic_key, month, calc_version, fields, uses_fallback,
              doctor_pct, fp, built_at, built_by)
      select r.user_id, c.clinic_key, r.month, c.calc_version, c.fields,
             c.uses_fallback, c.doctor_pct, v_fp, now(), null
        from jsonb_to_recordset(v_rows) c(clinic_key text, calc_version integer,
               fields jsonb, uses_fallback boolean, doctor_pct numeric);
      v_built := v_built + 1;
    exception when others then
      perform set_config('request.jwt.claim.sub', v_sub, true);
      perform set_config('request.jwt.claim.role', v_role, true);
      perform set_config('request.jwt.claims', v_claims, true);
      raise warning 'build_money_snapshots(% %): %', r.user_id, r.month, sqlerrm;
    end;
  end loop;
  return v_built;
exception when others then
  perform set_config('request.jwt.claim.sub', v_sub, true);
  perform set_config('request.jwt.claim.role', v_role, true);
  perform set_config('request.jwt.claims', v_claims, true);
  raise;
end
$fn$;
revoke all on function public.build_money_snapshots(integer) from public, anon, authenticated;

commit;
