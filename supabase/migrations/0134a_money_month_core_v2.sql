-- 0134a / scale phase 1
-- Fast money core. Must be applied BEFORE 0134 / 0134b / 0134c.
--
-- Why: the legacy app_private.money_month_core joined grps (* + each clinic)
-- LEFT JOIN rf (all month records) => ~19.7M nested-loop rows and 21-30s per
-- month, above the 8s authenticated statement_timeout. v2 computes each
-- record's base values once (materialized CTE) and aggregates `*` and
-- per-clinic independently, then UNION ALL.
--
-- Parity: verified field-by-field (0 differing fields) against stored
-- calc_version 1 snapshots for 2026-04, 2026-03, 2025-12, 2025-06 on the
-- largest production tenant (3 clinic keys each).

create or replace function app_private.money_month_core_v2(
  p_tenant uuid, p_month text, p_pct double precision
)
returns table(clinic_key text, fields jsonb)
language plpgsql
stable
set search_path = public, app_private, pg_temp
set work_mem = '16MB'
as $function$
declare
  v_next   text;
  v_from01 text;
  v_next01 text;
  v_exp    bigint;
  v_fb     float8;
begin
  v_next   := app_private.m_next_month(p_month);
  v_from01 := p_month || '-01';
  v_next01 := v_next  || '-01';
  v_fb := case when p_pct is null or p_pct = 'NaN'::float8
                 or abs(p_pct) = 'Infinity'::float8
               then 50
               else least(greatest(p_pct,0),100) end;

  select app_private.m_c(coalesce(sum(app_private.m_exp_amt(s.payload->'amount')),0))
    into v_exp
    from public.sync_rows s
   where s.user_id = p_tenant and s.entity = 'expenses' and not s._deleted
     and (s.payload->>'date') >= v_from01 collate "C"
     and (s.payload->>'date') <  v_next01 collate "C";

  return query
  with
  rec_date as materialized (
    select s.id, s.payload p,
           case when jsonb_typeof(s.payload->'clinic')='string'
                then s.payload->>'clinic' end as clinic
      from public.sync_rows s
     where s.user_id=p_tenant and s.entity='records' and not s._deleted
       and (s.payload->>'date') >= p_month collate "C"
       and (s.payload->>'date') <  v_next  collate "C"
  ),
  rec_inc as materialized (
    select s.payload p
      from public.sync_rows s
     where s.user_id=p_tenant and s.entity='records' and not s._deleted
       and (s.payload->>'incomeDate') >= p_month collate "C"
       and (s.payload->>'incomeDate') <  v_next  collate "C"
       and not ((s.payload->>'date') >= p_month collate "C"
                and (s.payload->>'date') < v_next collate "C")
  ),
  pros_debts as materialized (
    select d.id
      from public.sync_rows d
     where d.user_id=p_tenant and d.entity='debts' and not d._deleted
       and d.id = any(array(
             select distinct (rd.p->>'debtId')
               from rec_date rd
              where app_private.m_truthy(rd.p->'isDebtPayment')
                and app_private.m_truthy(rd.p->'debtId')
                and jsonb_typeof(rd.p->'debtId')='string'))
       and (d.payload->>'type')='prosthetic'
  ),
  ana_agg as (
    select coalesce(sum(app_private.m_c(app_private.m_n0(x.p->'amount'))),0) as v_ana
      from (select rd.p from rec_date rd union all select ri.p from rec_inc ri) x
     where (x.p->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb))
       and left(case when (x.p->>'incomeDate') is not null
                          and app_private.m_ws(x.p->>'incomeDate')<>''
                          and (x.p->>'incomeDate')<>'null'
                     then x.p->>'incomeDate'
                     else coalesce(x.p->>'date','') end,7) = p_month
  ),
  rc as materialized (
    select rr.clinic,
           app_private.m_cash(rr.p->'payment') as cash,
           app_private.m_truthy(rr.p->'isAnalysis') as an,
           (app_private.m_ws(coalesce(rr.p->>'service','null'))='مراجعة') as doc_only,
           app_private.m_truthy(rr.p->'isDebt') as is_debt,
           app_private.m_truthy(rr.p->'isPros') as is_pros,
           app_private.m_truthy(rr.p->'isDebtPayment') as is_dp,
           (jsonb_typeof(rr.p->'payment')='string' and (rr.p->>'payment')='دين') as pay_lit,
           (app_private.m_truthy(rr.p->'isDebtPayment')
            and app_private.m_truthy(rr.p->'debtId')
            and jsonb_typeof(rr.p->'debtId')='string'
            and exists(select 1 from pros_debts pd where pd.id=(rr.p->>'debtId'))) as pd,
           app_private.m_n0(rr.p->'amount') as amt_f,
           app_private.m_full(rr.p) as full_f,
           (rr.p?'_labAmount') as has_lab,
           app_private.m_n0(rr.p->'_labAmount') as lab_amt,
           (rr.p?'_docAmount') as has_doc,
           app_private.m_n0(rr.p->'_docAmount') as doc_amt,
           case when jsonb_typeof(rr.p->'_rateSnapshot')='object'
                then app_private.m_js(rr.p->'_rateSnapshot'->'doctorPct') end as snap_v
      from rec_date rr
  ),
  rc2 as (
    select c.*,
           case when c.snap_v is not null and c.snap_v<>'NaN'::float8
                     and c.snap_v<>'Infinity'::float8 and c.snap_v<>'-Infinity'::float8
                then least(greatest(c.snap_v,0),100) else v_fb end as pct,
           case when c.has_lab then c.lab_amt
                when p_pct<=0 or c.full_f<=0 or c.doc_amt<=0
                  then greatest(c.full_f - c.doc_amt*100/(case when p_pct=0 then 1 else p_pct end),0)
                else greatest(app_private.m_round((c.full_f-(c.doc_amt*100/p_pct))*100)::float8/100,0)
           end as lab_f
      from rc c
  ),
  rc3 as (
    select c.*,
           case when c.has_doc then c.doc_amt
                else app_private.m_round((c.full_f-c.lab_f)*p_pct/100*100)::float8/100 end as doc_f
      from rc2 c
  ),
  rf as materialized (
    select c.clinic, c.cash, c.amt_f,
           app_private.m_c(c.amt_f) as amt_c,
           app_private.m_c(c.amt_f*(c.pct/100)) as share_c,
           app_private.m_c(c.full_f) as full_c,
           app_private.m_c(c.lab_f) as pdlab_c,
           app_private.m_c(greatest(app_private.m_round((c.full_f-c.lab_f-c.doc_f)*100)::float8/100,0)) as pdclin_c,
           app_private.m_c(case when c.has_doc then c.doc_amt else c.amt_f end) as pddoc_c,
           (case when c.has_doc then c.doc_amt else c.amt_f end) as pddoc_f,
           (not c.an and not c.doc_only and not c.is_debt and not c.is_pros
              and not c.is_dp and not c.pay_lit) as fa,
           (c.is_dp and not c.pd) as fb,
           c.pd as fc,
           c.an as fd,
           (not c.an and not c.is_debt and not c.is_pros and not c.is_dp and not c.pay_lit) as fe
      from rc3 c
  ),
  pp as materialized (
    select case when jsonb_typeof(s.payload->'clinic')='string'
                then s.payload->>'clinic' end as clinic,
           app_private.m_cash(s.payload->'payment') as cash,
           app_private.m_truthy(s.payload->'isDebt') as is_debt,
           app_private.m_n0(s.payload->'total') as tot_f,
           app_private.m_c(app_private.m_n0(s.payload->'total')) as tot_c,
           app_private.m_c(app_private.m_n0(s.payload->'labValue')) as lab_c,
           app_private.m_c(app_private.m_n0(s.payload->'clinicShare')) as clin_c,
           app_private.m_n0(s.payload->'doctorShare') as doc_f,
           app_private.m_c(app_private.m_n0(s.payload->'doctorShare')) as doc_c
      from public.sync_rows s
     where s.user_id=p_tenant and s.entity='prosthetics' and not s._deleted
       and (s.payload->>'date') >= p_month collate "C"
       and (s.payload->>'date') <  v_next  collate "C"
  ),
  ra_all as (
    select
      count(*) filter(where fa) as rec_count,
      coalesce(sum(amt_c) filter(where (fa or fb) and cash),0) as cash_c,
      coalesce(sum(amt_c) filter(where (fa or fb) and not cash),0) as xfer_c,
      coalesce(sum(share_c) filter(where fa or fb),0) as share_raw_c,
      coalesce(sum(full_c) filter(where fc),0) as pd_full_c,
      coalesce(sum(pdlab_c) filter(where fc),0) as pd_lab_c,
      coalesce(sum(pdclin_c) filter(where fc),0) as pd_clin_c,
      coalesce(sum(pddoc_c) filter(where fc),0) as pd_doc_c,
      coalesce(sum(pddoc_f) filter(where fc and cash),0) as pd_doc_cash_f,
      coalesce(sum(pddoc_f) filter(where fc and not cash),0) as pd_doc_xfer_f,
      coalesce(sum(amt_f) filter(where fa and cash),0) as a_cash_f,
      coalesce(sum(amt_f) filter(where fb and cash),0) as b_cash_f,
      coalesce(sum(amt_f) filter(where fa and not cash),0) as a_xfer_f,
      coalesce(sum(amt_f) filter(where fb and not cash),0) as b_xfer_f,
      coalesce(sum(amt_f) filter(where fc),0) as pd_amt_f,
      coalesce(sum(amt_c) filter(where fb and cash),0) as b_cash_c,
      coalesce(sum(amt_c) filter(where fb and not cash),0) as b_xfer_c,
      count(*) filter(where fb) as b_count,
      count(*) filter(where fc) as c_count,
      coalesce(sum(amt_c) filter(where fe and cash),0) as e_cash_c,
      coalesce(sum(amt_c) filter(where fe and not cash),0) as e_xfer_c,
      coalesce(sum(amt_c) filter(where fd and cash),0) as an_cash_c,
      coalesce(sum(amt_c) filter(where fd and not cash),0) as an_xfer_c
    from rf
  ),
  ra_clin as (
    select clinic,
      count(*) filter(where fa) as rec_count,
      coalesce(sum(amt_c) filter(where (fa or fb) and cash),0) as cash_c,
      coalesce(sum(amt_c) filter(where (fa or fb) and not cash),0) as xfer_c,
      coalesce(sum(share_c) filter(where fa or fb),0) as share_raw_c,
      coalesce(sum(full_c) filter(where fc),0) as pd_full_c,
      coalesce(sum(pdlab_c) filter(where fc),0) as pd_lab_c,
      coalesce(sum(pdclin_c) filter(where fc),0) as pd_clin_c,
      coalesce(sum(pddoc_c) filter(where fc),0) as pd_doc_c,
      coalesce(sum(pddoc_f) filter(where fc and cash),0) as pd_doc_cash_f,
      coalesce(sum(pddoc_f) filter(where fc and not cash),0) as pd_doc_xfer_f,
      coalesce(sum(amt_f) filter(where fa and cash),0) as a_cash_f,
      coalesce(sum(amt_f) filter(where fb and cash),0) as b_cash_f,
      coalesce(sum(amt_f) filter(where fa and not cash),0) as a_xfer_f,
      coalesce(sum(amt_f) filter(where fb and not cash),0) as b_xfer_f,
      coalesce(sum(amt_f) filter(where fc),0) as pd_amt_f,
      coalesce(sum(amt_c) filter(where fb and cash),0) as b_cash_c,
      coalesce(sum(amt_c) filter(where fb and not cash),0) as b_xfer_c,
      count(*) filter(where fb) as b_count,
      count(*) filter(where fc) as c_count,
      coalesce(sum(amt_c) filter(where fe and cash),0) as e_cash_c,
      coalesce(sum(amt_c) filter(where fe and not cash),0) as e_xfer_c,
      coalesce(sum(amt_c) filter(where fd and cash),0) as an_cash_c,
      coalesce(sum(amt_c) filter(where fd and not cash),0) as an_xfer_c
    from rf
    where clinic is not null and clinic <> ''
    group by clinic
  ),
  pa_all as (
    select
      count(cash) as pros_count,
      coalesce(sum(tot_c) filter(where not is_debt),0) as nd_total_c,
      coalesce(sum(lab_c) filter(where not is_debt),0) as nd_lab_c,
      coalesce(sum(clin_c) filter(where not is_debt),0) as nd_clin_c,
      coalesce(sum(doc_c) filter(where not is_debt),0) as nd_doc_c,
      coalesce(sum(doc_f) filter(where not is_debt and cash),0) as nd_doc_cash_f,
      coalesce(sum(doc_f) filter(where not is_debt and not cash),0) as nd_doc_xfer_f,
      coalesce(sum(tot_f) filter(where not is_debt),0) as nd_total_f
    from pp
  ),
  pa_clin as (
    select clinic,
      count(cash) as pros_count,
      coalesce(sum(tot_c) filter(where not is_debt),0) as nd_total_c,
      coalesce(sum(lab_c) filter(where not is_debt),0) as nd_lab_c,
      coalesce(sum(clin_c) filter(where not is_debt),0) as nd_clin_c,
      coalesce(sum(doc_c) filter(where not is_debt),0) as nd_doc_c,
      coalesce(sum(doc_f) filter(where not is_debt and cash),0) as nd_doc_cash_f,
      coalesce(sum(doc_f) filter(where not is_debt and not cash),0) as nd_doc_xfer_f,
      coalesce(sum(tot_f) filter(where not is_debt),0) as nd_total_f
    from pp
    where clinic is not null and clinic <> ''
    group by clinic
  ),
  combined_clinics as (
    select clinic as cl from ra_clin
    union
    select clinic from pa_clin
  ),
  d1 as (
    select '*'::text as g,
      a.rec_count, a.cash_c, a.xfer_c,
      (a.cash_c+a.xfer_c) as total_c,
      (case when a.share_raw_c>=0 then div(a.share_raw_c+50,100)
            else -div(-a.share_raw_c+50,100) end) as doc_rec,
      (b.nd_total_c+a.pd_full_c) as pros_rev_c,
      (b.nd_lab_c+a.pd_lab_c) as lab_c,
      (b.nd_clin_c+a.pd_clin_c) as pros_clin_c,
      b.pros_count,
      (b.nd_doc_cash_f+a.pd_doc_cash_f) as pcash_f,
      (b.nd_doc_xfer_f+a.pd_doc_xfer_f) as pxfer_f,
      (b.nd_doc_c+a.pd_doc_c) as t_prosdoc_c,
      (a.e_cash_c+a.b_cash_c) as yt_cash_c,
      (a.e_xfer_c+a.b_xfer_c) as yt_xfer_c,
      a.an_cash_c, a.an_xfer_c,
      (a.a_cash_f+a.b_cash_f) as arch_cash_f,
      (a.a_xfer_f+a.b_xfer_f) as arch_xfer_f,
      (b.nd_total_f+a.pd_amt_f) as arch_ptotal_f,
      (a.rec_count+a.b_count+a.c_count+b.pros_count) as any_cnt
    from ra_all a cross join pa_all b
    union all
    select 'c:'||cc.cl,
      coalesce(ra.rec_count,0), coalesce(ra.cash_c,0), coalesce(ra.xfer_c,0),
      (coalesce(ra.cash_c,0)+coalesce(ra.xfer_c,0)),
      (case when coalesce(ra.share_raw_c,0)>=0 then div(coalesce(ra.share_raw_c,0)+50,100)
            else -div(-coalesce(ra.share_raw_c,0)+50,100) end),
      (coalesce(pa.nd_total_c,0)+coalesce(ra.pd_full_c,0)),
      (coalesce(pa.nd_lab_c,0)+coalesce(ra.pd_lab_c,0)),
      (coalesce(pa.nd_clin_c,0)+coalesce(ra.pd_clin_c,0)),
      coalesce(pa.pros_count,0),
      (coalesce(pa.nd_doc_cash_f,0)+coalesce(ra.pd_doc_cash_f,0)),
      (coalesce(pa.nd_doc_xfer_f,0)+coalesce(ra.pd_doc_xfer_f,0)),
      (coalesce(pa.nd_doc_c,0)+coalesce(ra.pd_doc_c,0)),
      (coalesce(ra.e_cash_c,0)+coalesce(ra.b_cash_c,0)),
      (coalesce(ra.e_xfer_c,0)+coalesce(ra.b_xfer_c,0)),
      coalesce(ra.an_cash_c,0), coalesce(ra.an_xfer_c,0),
      (coalesce(ra.a_cash_f,0)+coalesce(ra.b_cash_f,0)),
      (coalesce(ra.a_xfer_f,0)+coalesce(ra.b_xfer_f,0)),
      (coalesce(pa.nd_total_f,0)+coalesce(ra.pd_amt_f,0)),
      (coalesce(ra.rec_count,0)+coalesce(ra.b_count,0)+coalesce(ra.c_count,0)+coalesce(pa.pros_count,0))
    from combined_clinics cc
    left join ra_clin ra on ra.clinic=cc.cl
    left join pa_clin pa on pa.clinic=cc.cl
  ),
  d2 as (select d1.*, (d1.pcash_f+d1.pxfer_f) as pdoc_f,
                      (d1.total_c-d1.doc_rec*100) as rec_clin_c from d1),
  d3 as (select d2.*, (d2.total_c+d2.pros_rev_c) as grand_c,
                      (d2.doc_rec::float8+d2.pdoc_f) as doctor_f,
                      (d2.rec_clin_c+d2.pros_clin_c) as clinic_c from d2),
  main_row as (
    select '*'::text as ck,
      jsonb_build_object(
        'report/recCount',   t.rec_count,
        'report/recCash',    t.cash_c,
        'report/recXfer',    t.xfer_c,
        'report/recTotal',   t.total_c,
        'report/recDoctor',  t.doc_rec*100,
        'report/recClinic',  t.rec_clin_c,
        'report/prosCount',  t.pros_count,
        'report/prosRevenue',t.pros_rev_c,
        'report/prosLabCost',t.lab_c,
        'report/prosProfit', t.pros_rev_c-t.lab_c,
        'report/prosDoctor', app_private.m_c(t.pdoc_f),
        'report/prosClinic', t.pros_clin_c,
        'report/doctorTotal',app_private.m_c(t.doctor_f),
        'report/clinicTotal',t.clinic_c,
        'report/grandTotal', t.grand_c,
        'treasury/cash',     t.cash_c,
        'treasury/xfer',     t.xfer_c,
        'treasury/prosDoc',  t.t_prosdoc_c,
        'treasury/prosPaid', t.pros_rev_c,
        'treasury/grand',    t.cash_c+t.xfer_c+t.pros_rev_c,
        'analyses/total',    t.an_cash_c+t.an_xfer_c,
        'analyses/cash',     t.an_cash_c,
        'analyses/transfer', t.an_xfer_c,
        'archive/cash',      app_private.m_c(t.arch_cash_f),
        'archive/xfer',      app_private.m_c(t.arch_xfer_f),
        'archive/prosDoc',   app_private.m_c(t.pdoc_f),
        'archive/prosTotal', app_private.m_c(t.arch_ptotal_f),
        'archive/total',     app_private.m_c(t.arch_cash_f+t.arch_xfer_f+t.arch_ptotal_f),
        'archive/inMem',     case when t.any_cnt>0 then 1 else 0 end,
        'yt/cash',           t.yt_cash_c,
        'yt/xfer',           t.yt_xfer_c,
        'yt/prosDoc',        app_private.m_c(t.pdoc_f),
        'yt/prosCash',       app_private.m_c(t.pcash_f),
        'yt/prosXfer',       app_private.m_c(t.pxfer_f),
        'yr/analyses',       (select v_ana from ana_agg),
        'exp/total',         v_exp
      ) as fields
    from d3 t where t.g='*'
  ),
  clinic_rows as (
    select substr(t.g,3) as nm, t.grand_c, t.doctor_f, t.clinic_c, t.lab_c
      from d3 t
     where t.g<>'*' and (t.grand_c<>0 or t.doctor_f<>0 or t.clinic_c<>0)
  ),
  clinic_ord as (
    select c.*, (row_number() over (order by c.grand_c desc, c.nm collate "C" asc)-1) as ord
      from clinic_rows c
  )
  select m.ck, m.fields from main_row m
  union all
  select 'c:'||o.nm,
         jsonb_build_object('revenue',o.grand_c,'doctor',app_private.m_c(o.doctor_f),
                            'clinicShare',o.clinic_c,'lab',o.lab_c,'ord',o.ord)
    from clinic_ord o;
end
$function$;

revoke all on function app_private.money_month_core_v2(uuid,text,double precision) from public, anon, authenticated;
