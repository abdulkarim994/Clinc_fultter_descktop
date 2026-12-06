-- Read-only capture of deployed optimized money functions before 0138.
-- Reference archive only; this is not an upgrade migration.
CREATE OR REPLACE FUNCTION app_private.m_c(x double precision)
 RETURNS bigint
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$ select app_private.m_round(x * 100) $function$;

CREATE OR REPLACE FUNCTION app_private.m_cash(j jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  select case when j is null or jsonb_typeof(j) = 'null' then false
              else app_private.m_ws(j #>> '{}') in ('كاش', 'نقد', 'نقدي') end
$function$;

CREATE OR REPLACE FUNCTION app_private.m_exp_amt(j jsonb)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  select case jsonb_typeof(j)
           when 'number' then (j #>> '{}')::float8
           when 'string' then case when app_private.m_ws(j #>> '{}') ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$'
                                   then app_private.m_ws(j #>> '{}')::float8 else 0 end
           else 0 end
$function$;

CREATE OR REPLACE FUNCTION app_private.m_full(p jsonb)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$ select app_private.m_n0(case when app_private.m_truthy(p -> '_fullAmount')
                                   then p -> '_fullAmount' else p -> 'amount' end) $function$;

CREATE OR REPLACE FUNCTION app_private.m_js(j jsonb)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare t text;
begin
  case jsonb_typeof(j)
    when 'number'  then return (j #>> '{}')::float8;
    when 'boolean' then return case when j = 'true'::jsonb then 1 else 0 end;
    when 'null'    then return 0;
    when 'string'  then
      t := app_private.m_ws(j #>> '{}');
      t := translate(t, '٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹', '01234567890123456789');
      t := replace(replace(replace(t, '٫', '.'), '٬', ''), '،', '');
      if t = '' then return 0; end if;
      if length(t) <= 40
         and t ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' then
        return t::float8;
      end if;
      return 'NaN'::float8;
    else
      if j is null then return 0; end if;
      return 'NaN'::float8;           -- كائنٌ/مصفوفة
  end case;
end
$function$;

CREATE OR REPLACE FUNCTION app_private.m_n0(j jsonb)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$ select case when app_private.m_js(j) = 'NaN'::float8 then 0::float8
                  else app_private.m_js(j) + 0 end $function$;

CREATE OR REPLACE FUNCTION app_private.m_next_month(m text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$ select case when substr(m, 6, 2) = '12'
                  then lpad((substr(m, 1, 4)::int + 1)::text, 4, '0') || '-01'
                  else substr(m, 1, 4) || '-' || lpad((substr(m, 6, 2)::int + 1)::text, 2, '0') end $function$;

CREATE OR REPLACE FUNCTION app_private.m_pay_clin(p jsonb, dp double precision)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  select greatest(app_private.m_round((app_private.m_full(p)
                                       - app_private.m_pay_lab(p, dp)
                                       - app_private.m_pay_doc(p, dp)) * 100)::float8 / 100, 0)
$function$;

CREATE OR REPLACE FUNCTION app_private.m_pay_doc(p jsonb, dp double precision)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare full_ float8; lab float8;
begin
  if p ? '_docAmount' then return app_private.m_n0(p -> '_docAmount'); end if;
  full_ := app_private.m_full(p);
  lab   := app_private.m_pay_lab(p, dp);
  return app_private.m_round((full_ - lab) * dp / 100 * 100)::float8 / 100;
end
$function$;

CREATE OR REPLACE FUNCTION app_private.m_pay_lab(p jsonb, dp double precision)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare full_ float8; doc float8; v float8;
begin
  if p ? '_labAmount' then return app_private.m_n0(p -> '_labAmount'); end if;
  full_ := app_private.m_full(p);
  doc   := app_private.m_n0(p -> '_docAmount');
  if dp <= 0 or full_ <= 0 or doc <= 0 then
    v := full_ - doc * 100 / (case when dp = 0 then 1 else dp end);
    return greatest(v, 0);
  end if;
  v := app_private.m_round((full_ - (doc * 100 / dp)) * 100)::float8 / 100;
  return greatest(v, 0);
end
$function$;

CREATE OR REPLACE FUNCTION app_private.m_pct(p jsonb, fb double precision)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION app_private.m_pd_doc(p jsonb)
 RETURNS double precision
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$ select case when p ? '_docAmount' then app_private.m_n0(p -> '_docAmount')
                  else app_private.m_n0(p -> 'amount') end $function$;

CREATE OR REPLACE FUNCTION app_private.m_round(y double precision)
 RETURNS bigint
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  select case when y >= 0
              then floor(y)::bigint + (case when y - floor(y) >= 0.5 then 1 else 0 end)
              else -(floor(-y)::bigint + (case when (-y) - floor(-y) >= 0.5 then 1 else 0 end))
         end
$function$;

CREATE OR REPLACE FUNCTION app_private.m_truthy(j jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  select case when j is null then false
              else case jsonb_typeof(j)
                     when 'boolean' then (j = 'true'::jsonb)
                     when 'number'  then (j <> '0'::jsonb)
                     when 'string'  then ((j #>> '{}') <> '')
                     when 'null'    then false
                     else true
                   end
         end
$function$;

CREATE OR REPLACE FUNCTION app_private.m_ws(s text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$ select regexp_replace(s, '^[\s\u00a0\ufeff]+|[\s\u00a0\ufeff]+$', '', 'g') $function$;
CREATE OR REPLACE FUNCTION app_private.money_month_core_v2(p_tenant uuid, p_month text, p_pct double precision)
 RETURNS TABLE(clinic_key text, fields jsonb)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'app_private', 'pg_temp'
 SET work_mem TO '16MB'
AS $function$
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
CREATE OR REPLACE FUNCTION app_private.money_month_uses_fb(p_tenant uuid, p_month text)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  with v as (select app_private.m_next_month(p_month) as nx)
  select
    exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='records' and not s._deleted
         and (s.payload->>'date') >= p_month collate "C"
         and (s.payload->>'date') <  v.nx collate "C"
         and not (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.m_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8))
    )
    or exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='prosthetics' and not s._deleted
         and (s.payload->>'date') >= p_month collate "C"
         and (s.payload->>'date') <  v.nx collate "C"
         and not (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.m_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8))
    )
    or exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='records' and not s._deleted
         and (s.payload->>'incomeDate') >= p_month collate "C"
         and (s.payload->>'incomeDate') <  v.nx collate "C"
         and not ((s.payload->>'date') >= p_month collate "C"
                  and (s.payload->>'date') < v.nx collate "C")
         and app_private.m_truthy(s.payload->'isAnalysis')
         and not (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.m_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8))
    );
$function$;
CREATE OR REPLACE FUNCTION public.build_money_snapshots(p_limit integer DEFAULT 24)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
 SET work_mem TO '16MB'
 SET statement_timeout TO '0'
AS $function$
declare
  r record;
  v_cfg jsonb;
  v_rates_on boolean;
  v_pct numeric;
  v_fp text;
  v_built integer := 0;
  v_cur text := to_char((now() at time zone 'utc'), 'YYYY-MM');
begin
  if p_limit is null or p_limit < 1 then p_limit := 24; end if;

  for r in
    select x.user_id, x.month
      from (
        select s.user_id, substr(s.payload->>'date',1,7) as month
          from public.sync_rows s
         where s.entity in ('records','prosthetics','expenses') and not s._deleted
           and substr(s.payload->>'date',1,7) ~ '^[0-9]{4}-[0-9]{2}$'
        union
        select s.user_id, substr(s.payload->>'incomeDate',1,7) as month
          from public.sync_rows s
         where s.entity='records' and not s._deleted
           and substr(s.payload->>'incomeDate',1,7) ~ '^[0-9]{4}-[0-9]{2}$'
      ) x
     where x.month < v_cur
       and exists(select 1 from auth.users u where u.id=x.user_id)
     order by x.month desc, x.user_id
  loop
    exit when v_built >= p_limit;
    begin
      select s.payload->'value' into v_cfg
        from public.sync_rows s
       where s.user_id=r.user_id and s.entity='settings' and s.id='app.config';

      v_rates_on := case
        when v_cfg is null then false
        when v_cfg ? 'ratesEnabled' then (v_cfg->'ratesEnabled')='true'::jsonb
        when (v_cfg->'doctorPct' is not null and v_cfg->'doctorPct'<>'null'::jsonb)
          or (jsonb_typeof(v_cfg->'clinicRates')='object'
              and jsonb_typeof(v_cfg->'clinicRates'->'clinics')='object'
              and v_cfg->'clinicRates'->'clinics'<>'{}'::jsonb) then true
        else false end;

      if not v_rates_on then v_pct := 0;
      else
        v_pct := case
          when (v_cfg->>'doctorPct') ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$'
            then least(greatest((v_cfg->>'doctorPct')::numeric,0),100)
          else 50 end;
      end if;

      select f.fp into v_fp from public.money_month_fp(r.user_id,r.month) f;

      if exists(
        select 1 from public.money_month_snapshots s
         where s.user_id=r.user_id and s.month=r.month and s.clinic_key='*'
           and s.fp=v_fp and s.calc_version=2
           and s.doctor_pct is not distinct from v_pct
      ) then continue; end if;

      perform set_config('request.jwt.claims',
        json_build_object('sub',r.user_id::text,'role','authenticated')::text,true);

      insert into public.money_month_snapshots as t
        (user_id,clinic_key,month,calc_version,fields,uses_fallback,
         doctor_pct,fp,built_at,built_by)
      select r.user_id,c.clinic_key,r.month,c.calc_version,c.fields,
             c.uses_fallback,c.doctor_pct,v_fp,now(),null
        from public.compute_money_month(r.month,v_pct) c
      on conflict(user_id,clinic_key,month) do update
        set calc_version=excluded.calc_version, fields=excluded.fields,
            uses_fallback=excluded.uses_fallback,
            doctor_pct=excluded.doctor_pct, fp=excluded.fp,
            built_at=now(), built_by=excluded.built_by;

      v_built := v_built+1;
    exception when others then
      raise warning 'build_money_snapshots(% %): %',r.user_id,r.month,sqlerrm;
    end;
  end loop;
  return v_built;
end
$function$;
CREATE OR REPLACE FUNCTION public.compute_money_month(p_month text, p_doctor_pct numeric)
 RETURNS TABLE(clinic_key text, month text, calc_version integer, fields jsonb, uses_fallback boolean, doctor_pct numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
 SET work_mem TO '16MB'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_tenant uuid;
  v_clinics text[];
  v_pct float8;
  v_fb boolean;
begin
  if v_uid is null then
    raise exception 'compute_money_month: not authenticated' using errcode='28000';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'compute_money_month: bad month format' using errcode='22023';
  end if;
  if p_doctor_pct is null or p_doctor_pct < 0 or p_doctor_pct > 100 then
    raise exception 'compute_money_month: bad doctor pct' using errcode='22023';
  end if;

  v_tenant := app_private.my_tenant();
  if v_tenant is null then return; end if;
  v_clinics := app_private.my_clinics();
  v_pct := p_doctor_pct::float8;
  v_fb := app_private.money_month_uses_fb(v_tenant, p_month);

  return query
  select c.clinic_key, p_month, 2, c.fields, v_fb, p_doctor_pct
    from app_private.money_month_core_v2(v_tenant, p_month, v_pct) c
   where v_clinics is null
      or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_clinics));
end
$function$;
CREATE OR REPLACE FUNCTION public.get_money_snapshots(p_months text[])
 RETURNS TABLE(clinic_key text, month text, calc_version integer, fields jsonb, uses_fallback boolean, doctor_pct numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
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
    return;                                    -- مسحوب/بلا جلسة
  end if;
  v_clinics := app_private.my_clinics();       -- NULL = كل شيء؛ مصفوفة = عيادات العضو
  -- 0131: الصفوف المخزَّنة أولاً (رخيصة)؛ البصمة تُحسب فقط للأشهر التي لها صفٌّ مخزَّن.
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
         and s.fp = v_fp                       -- القديمة لا تُعاد أبداً
         and (v_clinics is null
              or (s.clinic_key like 'c:%'
                  and substr(s.clinic_key, 3) = any (v_clinics)));
  end loop;
end;
$function$;
CREATE OR REPLACE FUNCTION public.upsert_money_snapshots(p_expected_fp text, p_month text, p_rows jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare
  v_uid    uuid := auth.uid();
  v_tenant uuid;
  v_fp     text;
  e        jsonb;
begin
  if v_uid is null then
    raise exception 'upsert_money_snapshots: not authenticated' using errcode = '28000';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-[0-9]{2}$' then
    raise exception 'upsert_money_snapshots: bad month format' using errcode = '22023';
  end if;
  if p_expected_fp is null or p_rows is null or jsonb_typeof(p_rows) <> 'array'
     or jsonb_array_length(p_rows) > 200 then
    raise exception 'upsert_money_snapshots: bad arguments' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  -- مالك فقط: my_tenant = auth.uid() ولا صفَّ عضوية.
  if v_tenant is null or v_tenant <> v_uid
     or exists (select 1 from app_private.tenant_members tm where tm.user_id = v_uid) then
    return false;
  end if;
  select f.fp into v_fp from public.money_month_fp(v_tenant, p_month) f;
  if v_fp is distinct from p_expected_fp then
    return false;                              -- تغيّر الشهر: لا كتابة
  end if;
  for e in select x from jsonb_array_elements(p_rows) x loop
    if jsonb_typeof(e) <> 'object'
       or not (coalesce(e ->> 'clinic_key', '') = '*' or coalesce(e ->> 'clinic_key', '') like 'c:%')
       or jsonb_typeof(e -> 'fields') <> 'object'
       or (e ->> 'calc_version') !~ '^[0-9]{1,9}$' then
      raise exception 'upsert_money_snapshots: bad row' using errcode = '22023';
    end if;
  end loop;
  insert into public.money_month_snapshots as t
         (user_id, clinic_key, month, calc_version, fields, uses_fallback, doctor_pct,
          fp, built_at, built_by)
  select v_tenant, x ->> 'clinic_key', p_month, (x ->> 'calc_version')::int, x -> 'fields',
         coalesce((x ->> 'uses_fallback')::boolean, false),
         nullif(x ->> 'doctor_pct', '')::numeric, p_expected_fp, now(), v_uid
    from jsonb_array_elements(p_rows) x
  on conflict (user_id, clinic_key, month) do update
     set calc_version = excluded.calc_version, fields = excluded.fields,
         uses_fallback = excluded.uses_fallback, doctor_pct = excluded.doctor_pct,
         fp = excluded.fp, built_at = now(), built_by = excluded.built_by;
  return true;
end;
$function$;
