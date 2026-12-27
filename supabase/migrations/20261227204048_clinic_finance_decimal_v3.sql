-- Phase 3. Keep the v3 wire contract (100 minor units per major unit).
-- No historic rewrite. Existing closes change only via the audited close path.
-- Keep both the hot path and its independently grouped verification query.
-- All new routines are internal and run with the caller's rights.
CREATE OR REPLACE FUNCTION app_private.fin3_js(j jsonb)
 RETURNS numeric
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$
declare t text;
begin
  case jsonb_typeof(j)
    when 'number'  then return (j #>> '{}')::numeric;
    when 'boolean' then return case when j = 'true'::jsonb then 1 else 0 end;
    when 'null'    then return 0;
    when 'string'  then
      t := app_private.m_ws(j #>> '{}');
      t := translate(t, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
      t := replace(replace(replace(t, '٫', '.'), '٬', ''), '،', '');
      if t = '' then return 0; end if;
      if length(t) <= 40
         and t ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' then
        return t::numeric;
      end if;
      return 'NaN'::numeric;
    else
      if j is null then return 0; end if;
      return 'NaN'::numeric;           -- كائنٌ/مصفوفة
  end case;
end
$function$;
REVOKE ALL ON FUNCTION app_private.fin3_js(jsonb) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_round(y numeric)
 RETURNS bigint
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$ select round(y)::bigint $function$;
REVOKE ALL ON FUNCTION app_private.fin3_round(numeric) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_c(x numeric)
 RETURNS bigint
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$ select app_private.fin3_round(x * 100) $function$;
REVOKE ALL ON FUNCTION app_private.fin3_c(numeric) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_n0(j jsonb)
 RETURNS numeric
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$
  -- Round the amount once per line before percentage or accumulation.
  select coalesce(round(nullif(app_private.fin3_js(j), 'NaN'::numeric), 2), 0)
$function$;
REVOKE ALL ON FUNCTION app_private.fin3_n0(jsonb) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_exp_amt(j jsonb)
 RETURNS numeric
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$
  select case jsonb_typeof(j)
           when 'number' then (j #>> '{}')::numeric
           when 'string' then case when app_private.m_ws(j #>> '{}') ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$'
                                   then app_private.m_ws(j #>> '{}')::numeric else 0 end
           else 0 end
$function$;
REVOKE ALL ON FUNCTION app_private.fin3_exp_amt(jsonb) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_full(p jsonb)
 RETURNS numeric
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$ select app_private.fin3_n0(case when app_private.m_truthy(p -> '_fullAmount')
                                   then p -> '_fullAmount' else p -> 'amount' end) $function$;
REVOKE ALL ON FUNCTION app_private.fin3_full(jsonb) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_pd_doc(p jsonb)
 RETURNS numeric
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$ select case when p ? '_docAmount' then app_private.fin3_n0(p -> '_docAmount')
                  else app_private.fin3_n0(p -> 'amount') end $function$;
REVOKE ALL ON FUNCTION app_private.fin3_pd_doc(jsonb) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_pay_lab(p jsonb, dp numeric)
 RETURNS numeric
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$
declare full_ numeric; doc numeric; v numeric;
begin
  if p ? '_labAmount' then return app_private.fin3_n0(p -> '_labAmount'); end if;
  full_ := app_private.fin3_full(p);
  doc   := app_private.fin3_n0(p -> '_docAmount');
  if dp <= 0 or full_ <= 0 or doc <= 0 then
    v := full_ - doc * 100 / (case when dp = 0 then 1 else dp end);
    return greatest(v, 0);
  end if;
  v := app_private.fin3_round((full_ - (doc * 100 / dp)) * 100)::numeric / 100;
  return greatest(v, 0);
end
$function$;
REVOKE ALL ON FUNCTION app_private.fin3_pay_lab(jsonb, numeric) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_pay_doc(p jsonb, dp numeric)
 RETURNS numeric
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$
declare full_ numeric; lab numeric;
begin
  if p ? '_docAmount' then return app_private.fin3_n0(p -> '_docAmount'); end if;
  full_ := app_private.fin3_full(p);
  lab   := app_private.fin3_pay_lab(p, dp);
  return app_private.fin3_round((full_ - lab) * dp / 100 * 100)::numeric / 100;
end
$function$;
REVOKE ALL ON FUNCTION app_private.fin3_pay_doc(jsonb, numeric) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.fin3_pay_clin(p jsonb, dp numeric)
 RETURNS numeric
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO ''
AS $function$
  select greatest(app_private.fin3_round((app_private.fin3_full(p)
                                       - app_private.fin3_pay_lab(p, dp)
                                       - app_private.fin3_pay_doc(p, dp)) * 100)::numeric / 100, 0)
$function$;
REVOKE ALL ON FUNCTION app_private.fin3_pay_clin(jsonb, numeric) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.money_month_decimal(p_tenant uuid, p_month text, p_pct numeric)
 RETURNS TABLE(clinic_key text, fields jsonb)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET work_mem TO '16MB'
AS $function$
declare
  v_next   text;
  v_from01 text;
  v_next01 text;
  v_exp    bigint;
  v_fb     numeric;
begin
  v_next   := app_private.m_next_month(p_month);
  v_from01 := p_month || '-01';
  v_next01 := v_next  || '-01';
  v_fb := case when p_pct is null or p_pct = 'NaN'::numeric
                 or abs(p_pct) = 'Infinity'::numeric
               then 50
               else least(greatest(p_pct,0),100) end;

  select coalesce(sum(app_private.fin3_c(app_private.fin3_exp_amt(s.payload->'amount'))),0)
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
    select coalesce(sum(app_private.fin3_c(app_private.fin3_n0(x.p->'amount'))),0) as v_ana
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
           ((rr.p->>'payment') is not distinct from 'دين') as pay_lit,
           (app_private.m_truthy(rr.p->'isDebtPayment')
            and app_private.m_truthy(rr.p->'debtId')
            and jsonb_typeof(rr.p->'debtId')='string'
            and exists(select 1 from pros_debts pd where pd.id=(rr.p->>'debtId'))) as pd,
           app_private.fin3_n0(rr.p->'amount') as amt_f,
           app_private.fin3_full(rr.p) as full_f,
           (rr.p?'_labAmount') as has_lab,
           app_private.fin3_n0(rr.p->'_labAmount') as lab_amt,
           (rr.p?'_docAmount') as has_doc,
           app_private.fin3_n0(rr.p->'_docAmount') as doc_amt,
           case when jsonb_typeof(rr.p->'_rateSnapshot')='object'
                then app_private.fin3_js(rr.p->'_rateSnapshot'->'doctorPct') end as snap_v
      from rec_date rr
  ),
  rc2 as (
    select c.*,
           case when c.snap_v is not null and c.snap_v<>'NaN'::numeric
                     and c.snap_v<>'Infinity'::numeric and c.snap_v<>'-Infinity'::numeric
                then least(greatest(c.snap_v,0),100) else v_fb end as pct,
           case when c.has_lab then c.lab_amt
                when v_fb<=0 or c.full_f<=0 or c.doc_amt<=0
                  then greatest(c.full_f - c.doc_amt*100/(case when v_fb=0 then 1 else v_fb end),0)
                else greatest(app_private.fin3_round((c.full_f-(c.doc_amt*100/v_fb))*100)::numeric/100,0)
           end as lab_f
      from rc c
  ),
  rc3 as (
    select c.*,
           case when c.has_doc then c.doc_amt
                else app_private.fin3_round((c.full_f-c.lab_f)*v_fb/100*100)::numeric/100 end as doc_f
      from rc2 c
  ),
  rf as materialized (
    select c.clinic, c.cash, c.amt_f,
           app_private.fin3_c(c.amt_f) as amt_c,
           app_private.fin3_round(app_private.fin3_c(c.amt_f) * c.pct / 100) as share_c,
           app_private.fin3_c(c.full_f) as full_c,
           app_private.fin3_c(c.lab_f) as pdlab_c,
           app_private.fin3_c(greatest(app_private.fin3_round((c.full_f-c.lab_f-c.doc_f)*100)::numeric/100,0)) as pdclin_c,
           app_private.fin3_c(case when c.has_doc then c.doc_amt else c.amt_f end) as pddoc_c,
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
           app_private.fin3_n0(s.payload->'total') as tot_f,
           app_private.fin3_c(app_private.fin3_n0(s.payload->'total')) as tot_c,
           app_private.fin3_c(app_private.fin3_n0(s.payload->'labValue')) as lab_c,
           app_private.fin3_c(app_private.fin3_n0(s.payload->'clinicShare')) as clin_c,
           app_private.fin3_n0(s.payload->'doctorShare') as doc_f,
           app_private.fin3_c(app_private.fin3_n0(s.payload->'doctorShare')) as doc_c
      from public.sync_rows s
     where s.user_id=p_tenant and s.entity='prosthetics' and not s._deleted
       and (s.payload->>'date') >= p_month collate "C"
       and (s.payload->>'date') <  v_next  collate "C"
  ),
  -- ── تجميع 1: جميع الصفوف (المجموعة *) ──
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
  -- ── تجميع 2: كل عيادة على حدة ──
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
  -- ── prosthetics: مجموع كلي ──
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
  -- ── prosthetics: كل عيادة ──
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
  -- ── توحيد النتائج ──
  combined_clinics as (
    select clinic as cl from ra_clin
    union
    select clinic from pa_clin
  ),
  d1 as (
    -- صف '*'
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
    -- صفوف العيادات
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
                      (d2.doc_rec::numeric+d2.pdoc_f) as doctor_f,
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
        'report/prosDoctor', app_private.fin3_c(t.pdoc_f),
        'report/prosClinic', t.pros_clin_c,
        'report/doctorTotal',app_private.fin3_c(t.doctor_f),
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
        'archive/cash',      app_private.fin3_c(t.arch_cash_f),
        'archive/xfer',      app_private.fin3_c(t.arch_xfer_f),
        'archive/prosDoc',   app_private.fin3_c(t.pdoc_f),
        'archive/prosTotal', app_private.fin3_c(t.arch_ptotal_f),
        'archive/total',     app_private.fin3_c(t.arch_cash_f+t.arch_xfer_f+t.arch_ptotal_f),
        'archive/inMem',     case when t.any_cnt>0 then 1 else 0 end,
        'yt/cash',           t.yt_cash_c,
        'yt/xfer',           t.yt_xfer_c,
        'yt/prosDoc',        app_private.fin3_c(t.pdoc_f),
        'yt/prosCash',       app_private.fin3_c(t.pcash_f),
        'yt/prosXfer',       app_private.fin3_c(t.pxfer_f),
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
         jsonb_build_object('revenue',o.grand_c,'doctor',app_private.fin3_c(o.doctor_f),
                            'clinicShare',o.clinic_c,'lab',o.lab_c,'ord',o.ord)
    from clinic_ord o;
end
$function$;
REVOKE ALL ON FUNCTION app_private.money_month_decimal(uuid, text, numeric) FROM PUBLIC, anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION app_private.money_month_core_v2(p_tenant uuid, p_month text, p_pct double precision)
RETURNS TABLE(clinic_key text, fields jsonb)
LANGUAGE sql STABLE SET search_path TO ''
AS $function$
  select r.clinic_key, r.fields
  from app_private.money_month_decimal(p_tenant, p_month, p_pct::text::numeric) r
$function$;

CREATE OR REPLACE FUNCTION app_private.money_doctor_pct(p_tenant uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare v_cfg jsonb; v_on boolean; v_dp numeric; v_pct numeric := 0;
begin
  select s.payload->'value' into v_cfg from public.sync_rows s
   where s.user_id=p_tenant and s.entity='settings' and s.id='app.config' and not s._deleted;
  -- Match assembleConfig: individual settings supersede the legacy blob.
  -- A tombstone removes a value even when it remains in app.config.
  v_cfg := coalesce(nullif(v_cfg, 'null'::jsonb), '{}'::jsonb);
  select v_cfg || coalesce(jsonb_object_agg(substr(s.id,7),
      case when s._deleted then null else s.payload #> '{value,v}' end),'{}'::jsonb)
    into v_cfg from public.sync_rows s
   where s.user_id=p_tenant and s.entity='settings'
     and s.id in ('cfg:s:ratesEnabled','cfg:s:doctorPct');
  v_on := case
    when v_cfg->'ratesEnabled' is not null and v_cfg->'ratesEnabled' <> 'null'::jsonb then v_cfg->'ratesEnabled' = 'true'::jsonb
    when (v_cfg->'doctorPct' is not null and v_cfg->'doctorPct' <> 'null'::jsonb)
      or (jsonb_typeof(v_cfg->'clinicRates'->'clinics')='object' and v_cfg->'clinicRates'->'clinics' <> '{}'::jsonb) then true
    else exists (select 1 from public.sync_rows s
      where s.user_id=p_tenant and s.entity='settings' and not s._deleted
      and s.id like 'cfg:s:clinicRates.clinics.%') end;
  if v_on then
    v_pct := 50;
    if v_cfg->'doctorPct' is not null and v_cfg->'doctorPct' <> 'null'::jsonb and app_private.m_ws(v_cfg->>'doctorPct') <> '' then
      v_dp := app_private.fin3_js(v_cfg->'doctorPct');
      if v_dp not in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric) then
        v_pct := least(greatest(v_dp,0),100)::numeric;
      end if;
    end if;
  end if;
  return v_pct;
end; $function$;

CREATE OR REPLACE FUNCTION app_private.money_month_uses_fb(p_tenant uuid, p_month text)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  with v as (select app_private.m_next_month(p_month) as nx)
  select
    exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='records' and not s._deleted
         and (s.payload->>'date') >= p_month collate "C"
         and (s.payload->>'date') <  v.nx collate "C"
         and (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.fin3_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)) is not true
    )
    or exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='prosthetics' and not s._deleted
         and (s.payload->>'date') >= p_month collate "C"
         and (s.payload->>'date') <  v.nx collate "C"
         and (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.fin3_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)) is not true
    )
    or exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='records' and not s._deleted
         and (s.payload->>'incomeDate') >= p_month collate "C"
         and (s.payload->>'incomeDate') <  v.nx collate "C"
         and not ((s.payload->>'date') >= p_month collate "C"
                  and (s.payload->>'date') < v.nx collate "C")
         and app_private.m_truthy(s.payload->'isAnalysis')
         and (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.fin3_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)) is not true
    );
$function$;

CREATE OR REPLACE FUNCTION public.compute_money_month(p_month text, p_doctor_pct numeric)
 RETURNS TABLE(clinic_key text, month text, calc_version integer, fields jsonb, uses_fallback boolean, doctor_pct numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET work_mem TO '32MB'
AS $function$
declare
  v_uid     uuid := auth.uid();
  v_tenant  uuid;
  v_clinics text[];
  v_pct     numeric;
  v_next    text;
  v_from01  text;
  v_next01  text;
begin
  perform app_private.require_finance();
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
  v_pct     := p_doctor_pct::numeric;
  v_next    := app_private.m_next_month(p_month);
  v_from01  := p_month || '-01';
  v_next01  := v_next || '-01';

  return query
  with
  exp_agg as (
    -- SQLite monthExpenseTotals sums ROUND(amount*100) per row, not ROUND(SUM).
    select coalesce(sum(app_private.fin3_c(app_private.fin3_exp_amt(s.payload -> 'amount'))), 0) as v_exp
      from app_private.financial_sync_rows s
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
      from app_private.financial_sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'records'
       and not s._deleted
       and (s.payload ->> 'date') >= p_month collate "C"
       and (s.payload ->> 'date') <  v_next collate "C"
  ),
  rec_inc as materialized (
    select s.payload as p
      from app_private.financial_sync_rows s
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
      from app_private.financial_sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'prosthetics'
       and not s._deleted
       and (s.payload ->> 'date') >= p_month collate "C"
       and (s.payload ->> 'date') <  v_next collate "C"
  ),
  pros_debts as materialized (
    select d.id
      from app_private.financial_sync_rows d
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
    select coalesce(sum(app_private.fin3_c(app_private.fin3_n0(x.p -> 'amount'))), 0) as v_ana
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
           ((rr.p->>'payment') is not distinct from 'دين') as pay_lit,
           (app_private.m_truthy(rr.p -> 'isDebtPayment')
            and app_private.m_truthy(rr.p -> 'debtId')
            and jsonb_typeof(rr.p -> 'debtId') = 'string'
            and pd_ref.id is not null) as pd,
           app_private.fin3_n0(rr.p -> 'amount') as amt_f,
           rr.p as p,
           case when jsonb_typeof(rr.p -> '_rateSnapshot') = 'object'
                then app_private.fin3_js(rr.p -> '_rateSnapshot' -> 'doctorPct') end as snap_pct
      from rec_date rr
      left join pros_debts pd_ref on pd_ref.id = (rr.p ->> 'debtId')
  ),
  snap_miss as (
    -- Reuse the parsed record rate; absence differs from frozen null/zero.
    select (exists (
      select 1 from rc c where not c.an
       and (c.snap_pct is null or c.snap_pct in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric))
    ) or exists (
      select 1 from pros_date p
       where not app_private.m_truthy(p.p -> 'isAnalysis')
         and (jsonb_typeof(p.p -> '_rateSnapshot') = 'object'
              and app_private.fin3_js(p.p -> '_rateSnapshot' -> 'doctorPct')
                  not in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric)) is not true
    )) as struct_uses
  ),
  rf as (
    select c.clinic, c.cash, c.amt_f,
           app_private.fin3_c(c.amt_f) as amt_c,
            -- shareCents(toCents(amount), pct): round base BEFORE the percentage.
            app_private.fin3_round(app_private.fin3_c(c.amt_f)::numeric * (case when c.snap_pct is null or c.snap_pct in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric) then v_pct else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_c,
            app_private.fin3_round(app_private.fin3_c(c.amt_f)::numeric * (case when c.snap_pct is null or c.snap_pct in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric) then 0 else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_0,
            app_private.fin3_round(app_private.fin3_c(c.amt_f)::numeric * (case when c.snap_pct is null or c.snap_pct in ('NaN'::numeric, 'Infinity'::numeric, '-Infinity'::numeric) then 100 else least(greatest(c.snap_pct, 0), 100) end) / 100) as share_100,
           case when c.pd then app_private.fin3_c(app_private.fin3_full(c.p)) else 0::bigint end as full_c,
           case when c.pd then app_private.fin3_c(app_private.fin3_pay_lab(c.p, v_pct)) else 0::bigint end as pdlab_c,
           case when c.pd then app_private.fin3_c(app_private.fin3_pay_clin(c.p, v_pct)) else 0::bigint end as pdclin_c,
           case when c.pd then app_private.fin3_c(app_private.fin3_pd_doc(c.p)) else 0::bigint end as pddoc_c,
           case when c.pd then app_private.fin3_pd_doc(c.p) else 0::numeric end as pddoc_f,
           case when c.pd then app_private.fin3_c(app_private.fin3_pay_lab(c.p, 0))    else 0::bigint end as pdlab_0,
           case when c.pd then app_private.fin3_c(app_private.fin3_pay_clin(c.p, 0))   else 0::bigint end as pdclin_0,
           case when c.pd then app_private.fin3_c(app_private.fin3_pay_lab(c.p, 100))  else 0::bigint end as pdlab_100,
           case when c.pd then app_private.fin3_c(app_private.fin3_pay_clin(c.p, 100)) else 0::bigint end as pdclin_100,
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
           app_private.fin3_n0(pd.p -> 'total') as tot_f,
           app_private.fin3_c(app_private.fin3_n0(pd.p -> 'total')) as tot_c,
           app_private.fin3_c(app_private.fin3_n0(pd.p -> 'labValue')) as lab_c,
           app_private.fin3_c(app_private.fin3_n0(pd.p -> 'clinicShare')) as clin_c,
           app_private.fin3_n0(pd.p -> 'doctorShare') as doc_f,
           app_private.fin3_c(app_private.fin3_n0(pd.p -> 'doctorShare')) as doc_c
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
           (d2.doc_rec::numeric + d2.pdoc_f) as doctor_f,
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
        'report/prosDoctor', app_private.fin3_c(t.pdoc_f),
        'report/prosClinic', t.pros_clin_c,
        'report/doctorTotal', app_private.fin3_c(t.doctor_f),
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
        'archive/cash', app_private.fin3_c(t.arch_cash_f),
        'archive/xfer', app_private.fin3_c(t.arch_xfer_f),
        'archive/prosDoc', app_private.fin3_c(t.pdoc_f),
        'archive/prosTotal', app_private.fin3_c(t.arch_ptotal_f),
        'archive/total', app_private.fin3_c(t.arch_cash_f + t.arch_xfer_f + t.arch_ptotal_f),
        'archive/inMem', case when t.any_cnt > 0 then 1 else 0 end,
        'yt/cash', t.yt_cash_c,
        'yt/xfer', t.yt_xfer_c,
        'yt/prosDoc', app_private.fin3_c(t.pdoc_f),
        'yt/prosCash', app_private.fin3_c(t.pcash_f),
        'yt/prosXfer', app_private.fin3_c(t.pxfer_f),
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
                              'doctor', app_private.fin3_c(o.doctor_f),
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
$function$;

CREATE OR REPLACE FUNCTION public.treasury_month_summary(p_month text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
      app_private.fin3_c(app_private.fin3_n0(p->'amount')) cents
    from rec where (debt_pay and not pros_link) or (
      not debt_pay and not app_private.m_truthy(p->'isAnalysis')
      and coalesce(app_private.m_ws(p->>'service'),'') <> 'مراجعة'
      and not app_private.m_truthy(p->'isDebt') and not app_private.m_truthy(p->'isPros')
      and (p->>'payment') is distinct from 'دين')
    union all
    select 'pros',case when jsonb_typeof(p->'clinic')='string' then p->>'clinic' end,app_private.m_cash(p->'payment'),
      app_private.fin3_c(app_private.fin3_full(p)) from rec where debt_pay and pros_link
    union all
    select 'pros',case when jsonb_typeof(p->'clinic')='string' then p->>'clinic' end,app_private.m_cash(p->'payment'),
      app_private.fin3_c(app_private.fin3_n0(p->'total'))
    from dated where entity='prosthetics' and not app_private.m_truthy(p->'isDebt')
    union all
    select 'anal',null,app_private.m_cash(p->'payment'),app_private.fin3_c(app_private.fin3_n0(p->'amount'))
    from analysis_income where coalesce(id,'') not in ('','null')
    union all
    select 'exp',null,
      coalesce(app_private.m_ws(p->>'payment'),'')='' or app_private.m_cash(p->'payment'),
      app_private.fin3_c(app_private.fin3_exp_amt(p->'amount'))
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
end $function$;

CREATE OR REPLACE FUNCTION public.treasury_single_clinic_summary(p_month text, p_clinic text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
      app_private.fin3_c(app_private.fin3_n0(p->'amount')) cents,
      not coalesce(jsonb_typeof(p->'clinic')='string' and p->>'clinic'=p_clinic,false) ambiguous
    from rec where (debt_pay and debt_type in ('regular','treatment','normal')) or (
      not debt_pay and not app_private.m_truthy(p->'isAnalysis')
      and coalesce(app_private.m_ws(p->>'service'),'') <> 'مراجعة'
      and not app_private.m_truthy(p->'isDebt') and not app_private.m_truthy(p->'isPros')
      and (p->>'payment') is distinct from 'دين')
    union all
    select 'pros',app_private.m_cash(p->'payment'),app_private.fin3_c(app_private.fin3_full(p)),
      not coalesce(jsonb_typeof(p->'clinic')='string' and p->>'clinic'=p_clinic,false)
    from rec where debt_pay and debt_type='prosthetic'
    union all
    select 'pros',app_private.m_cash(p->'payment'),app_private.fin3_c(app_private.fin3_n0(p->'total')),
      not coalesce(jsonb_typeof(p->'clinic')='string' and p->>'clinic'=p_clinic,false)
    from dated where entity='prosthetics' and not app_private.m_truthy(p->'isDebt')
    union all
    select 'anal',app_private.m_cash(p->'payment'),app_private.fin3_c(app_private.fin3_n0(p->'amount')),false
    from analysis_income where coalesce(id,'') not in ('','null')
    union all
    select 'exp',
      coalesce(app_private.m_ws(p->>'payment'),'')='' or app_private.m_cash(p->'payment'),
      app_private.fin3_c(app_private.fin3_exp_amt(p->'amount')),false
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
end $function$;

CREATE OR REPLACE FUNCTION public.get_money_months(p_months text[])
 RETURNS TABLE(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text, closed_at timestamp with time zone, revision integer, pending_reclose boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_tenant uuid; v_cl text[]; m text; v_pct numeric;
        v_close_before text := app_private.money_close_cutoff_month(now() at time zone 'Africa/Tripoli');
begin
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then return; end if;
  if coalesce(array_length(p_months,1),0) = 0 or array_length(p_months,1) > 24 then
    raise exception 'get_money_months: 1..24 months' using errcode='22023'; end if;
  v_cl := app_private.my_clinics();
  for m in select distinct x from unnest(p_months) x where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' order by 1 loop
    if exists (select 1 from app_private.money_month_close c where c.tenant_id=v_tenant and c.month=m) then
      return query
      select c.month, c.clinic_key, c.fields, c.doctor_pct, 'closed'::text, c.closed_at, c.revision,
             exists (select 1 from app_private.money_close_queue q where q.tenant_id=v_tenant and q.month=m)
               or exists (select 1 from app_private.money_month_reopen r where r.tenant_id=v_tenant and r.month=m and r.status in ('open','closing','verification_failed'))
        from app_private.money_month_close c
       where c.tenant_id=v_tenant and c.month=m
         and (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
      continue;
    end if;
    if v_pct is null then v_pct := app_private.money_doctor_pct(v_tenant); end if;
    if v_cl is not null and m < v_close_before then
      -- A clinic-scoped member must not learn whether another clinic has
      -- activity in this month. Only return its permitted closed/live rows.
      continue;
    elsif v_cl is null and not app_private.money_verified_month_activity(v_tenant, m) then
      -- Only this marker is safe for the client to render as zero: both
      -- accounting date and cross-month analysis incomeDate were checked.
      return query select m, ''::text, '{"empty_verified":true}'::jsonb, v_pct,
        'empty'::text, null::timestamptz, 0, false;
    elsif m >= v_close_before then
      return query
      select m, c.clinic_key, c.fields, v_pct, 'live'::text, null::timestamptz, 0, false
        from app_private.money_month_decimal(v_tenant, m, v_pct) c
       where (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
    else
      return query select m, ''::text, '{}'::jsonb, v_pct, 'unclosed'::text,
        null::timestamptz, 0, true;
    end if;
  end loop;
end $function$;

CREATE OR REPLACE FUNCTION app_private.close_money_month(p_tenant uuid, p_month text, p_reason text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_pct numeric; v_cnt integer; v_tx bigint; n integer;
        old_f jsonb; new_f jsonb; ref_f jsonb; v_claims text; v_sub text; v_rid uuid; v_actor uuid; v_rev integer;
begin
  perform pg_advisory_xact_lock(hashtextextended('money-close:'||p_tenant::text||':'||p_month, 0));
  -- The lock must precede this check. Two devices can both miss the cache.
  if p_reason in ('scheduled','backfill') and exists (
    select 1 from app_private.money_month_close c
    where c.tenant_id=p_tenant and c.month=p_month and c.clinic_key='*'
  ) then return 0; end if;
  v_pct := app_private.money_doctor_pct(p_tenant);
  select count(*), coalesce(max(s.txid),0) into v_cnt, v_tx
    from public.sync_rows s
   where s.user_id=p_tenant and s.entity in ('records','prosthetics','expenses') and not s._deleted
     and substr(s.payload->>'date',1,7) = p_month;
  select coalesce(jsonb_object_agg(clinic_key, fields),'{}') into old_f from app_private.money_month_close where tenant_id=p_tenant and month=p_month;

  insert into app_private.money_month_close_history
  select c.*, now() from app_private.money_month_close c where c.tenant_id=p_tenant and c.month=p_month;
  delete from app_private.money_month_close where tenant_id=p_tenant and month=p_month;
  v_rev := coalesce((select max(h.revision) from app_private.money_month_close_history h where h.tenant_id=p_tenant and h.month=p_month),0) + 1;
  insert into app_private.money_month_close
    (tenant_id, month, clinic_key, calc_version, fields, doctor_pct, uses_fallback,
     source_count, source_max_txid, close_reason, revision)
  select p_tenant, p_month, c.clinic_key, 3, c.fields, v_pct,
         app_private.money_month_uses_fb(p_tenant, p_month), v_cnt, v_tx, p_reason, v_rev
    from app_private.money_month_decimal(p_tenant, p_month, v_pct) c;
  get diagnostics n = row_count;
  if n = 0 then
    raise exception 'close_money_month: no rows for % %', p_tenant, p_month using errcode='P0002';
  end if;

  -- تحقق مستقل: compute_money_month بهوية المالك (تُستعاد الهوية بعده)
  select coalesce(jsonb_object_agg(clinic_key, fields),'{}') into new_f from app_private.money_month_close where tenant_id=p_tenant and month=p_month;
  v_claims := current_setting('request.jwt.claims', true); v_sub := current_setting('request.jwt.claim.sub', true);
  perform set_config('request.jwt.claims', json_build_object('sub',p_tenant::text,'role','authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_tenant::text, true);
  select coalesce(jsonb_object_agg(clinic_key, fields),'{}') into ref_f from public.compute_money_month(p_month, v_pct);
  perform set_config('request.jwt.claims', coalesce(v_claims,''), true);
  perform set_config('request.jwt.claim.sub', coalesce(v_sub,''), true);

  select reopen_id, opened_by into v_rid, v_actor from app_private.money_month_reopen
   where tenant_id=p_tenant and month=p_month and status in ('closing','open','verification_failed') order by opened_at desc limit 1;
  if ref_f is distinct from new_f then
    raise exception 'verification_failed: % % differs from compute_money_month', p_tenant, p_month using errcode='P0001';
  end if;
  insert into app_private.money_month_audit(tenant_id,month,action,actor,reopen_id,before,after,details)
  values (p_tenant,p_month,'verify_ok',v_actor,v_rid,nullif(old_f,'{}'::jsonb),new_f,
          jsonb_build_object('reason',p_reason,'revision',v_rev,
            'changed_fields',(select coalesce(jsonb_object_agg(k,jsonb_build_object('old',old_f->k,'new',new_f->k)),'{}')
                                from jsonb_object_keys(new_f) k where old_f->k is distinct from new_f->k)));
  insert into app_private.money_month_audit(tenant_id,month,action,actor,reopen_id,details)
  values (p_tenant,p_month,'close',v_actor,v_rid,jsonb_build_object('reason',p_reason,'revision',v_rev));
  update app_private.money_month_reopen set status='closed', closed_at=now(), verification=jsonb_build_object('ok',true,'revision',v_rev)
   where tenant_id=p_tenant and month=p_month and status in ('closing','open','verification_failed') and (status<>'open');
  return n;
end $function$;
