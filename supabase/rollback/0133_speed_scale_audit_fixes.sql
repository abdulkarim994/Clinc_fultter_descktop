-- Rollback لـ 0133_speed_scale_audit_fixes.sql (+ 0133b / 0133c)
-- يعيد تعريفات: verify_license (0090) · purge_expired (0124) · apply_changes (0123) ·
-- bootstrap_window (0127) · pull_changes_v2 (0126) · search_patients_v2 (0124) ·
-- norm_name (0110) · compute_money_month & money_month_core (0132)، ويعيد ضبط m_*
-- ويُسقط الفهارس الثلاثة الجديدة (إسقاط فهارس الأب يُسقط الشرائح الملحقة معها).
--
-- ملاحظة: بعد التراجع عن norm_name، أعد بناء فهرس trigram خارج معاملة إن لزم:
--   reindex index concurrently <partition_pat_name_trgm_idx>;
begin;
set local lock_timeout = '10s';

-- 1) إسقاط الفهارس الثلاثة (يُسقط الشرائح الملحقة من 0133b/0133c معه)
drop index if exists public.idx_sync_rows_pat_file_prefix_c;
drop index if exists public.idx_sync_rows_records_incomedate_c;
drop index if exists public.idx_sync_rows_user_entity_date_c;

-- 2) إعادة search_path الافتراضي لمساعدات m_* (كما في 0132)
alter function app_private.m_ws(text) reset search_path;
alter function app_private.m_truthy(jsonb) reset search_path;
alter function app_private.m_js(jsonb) reset search_path;
alter function app_private.m_n0(jsonb) reset search_path;
alter function app_private.m_round(float8) reset search_path;
alter function app_private.m_c(float8) reset search_path;
alter function app_private.m_cash(jsonb) reset search_path;
alter function app_private.m_pct(jsonb, float8) reset search_path;
alter function app_private.m_full(jsonb) reset search_path;
alter function app_private.m_pay_lab(jsonb, float8) reset search_path;
alter function app_private.m_pay_doc(jsonb, float8) reset search_path;
alter function app_private.m_pay_clin(jsonb, float8) reset search_path;
alter function app_private.m_pd_doc(jsonb) reset search_path;
alter function app_private.m_exp_amt(jsonb) reset search_path;
alter function app_private.m_next_month(text) reset search_path;

-- 3) إعادة app_private.money_month_core و public.compute_money_month كما في 0132
create or replace function app_private.money_month_core(
  p_tenant uuid, p_month text, p_pct float8)
returns table (clinic_key text, fields jsonb)
language plpgsql
stable
set search_path = public, app_private, pg_temp
as $fn$
declare
  v_next text;
  v_next01 text;
  v_y int := substr(p_month, 1, 4)::int;
  v_m int := substr(p_month, 6, 2)::int;
  v_exp bigint;
  v_ana bigint;
begin
  v_next   := lpad((case when v_m = 12 then v_y + 1 else v_y end)::text, 4, '0') || '-' ||
              lpad((case when v_m = 12 then 1 else v_m + 1 end)::text, 2, '0');
  v_next01 := v_next || '-01';

  select app_private.m_c(coalesce(sum(app_private.m_exp_amt(s.payload -> 'amount')), 0))
    into v_exp
    from public.sync_rows s
   where s.user_id = p_tenant and s.entity = 'expenses' and not s._deleted
     and (s.payload ->> 'date') >= (p_month || '-01') collate "C"
     and (s.payload ->> 'date') <  v_next01 collate "C";

  select coalesce(sum(app_private.m_c(app_private.m_n0(x.p -> 'amount'))), 0)
    into v_ana
    from (
      select s.payload p from public.sync_rows s
       where s.user_id = p_tenant and s.entity = 'records' and not s._deleted
         and (s.payload ->> 'date') >= p_month collate "C"
         and (s.payload ->> 'date') <  v_next collate "C"
      union all
      select s.payload from public.sync_rows s
       where s.user_id = p_tenant and s.entity = 'records' and not s._deleted
         and (s.payload ->> 'incomeDate') >= p_month collate "C"
         and (s.payload ->> 'incomeDate') <  v_next collate "C"
         and not ((s.payload ->> 'date') >= p_month collate "C"
                  and (s.payload ->> 'date') < v_next collate "C")
    ) x
   where (x.p -> 'isAnalysis' in ('true'::jsonb, '1'::jsonb, '"1"'::jsonb, '"true"'::jsonb))
     and left(case when (x.p ->> 'incomeDate') is not null
                        and app_private.m_ws(x.p ->> 'incomeDate') <> ''
                        and (x.p ->> 'incomeDate') <> 'null'
                   then x.p ->> 'incomeDate'
                   else coalesce(x.p ->> 'date', '') end, 7) = p_month;

  return query
  with
  rr as (
    select s.id,
           s.payload p,
           (s.payload ->> 'date') as dstr,
           case when jsonb_typeof(s.payload -> 'clinic') = 'string' then s.payload ->> 'clinic' end as clinic
      from public.sync_rows s
     where s.user_id = p_tenant and s.entity = 'records' and not s._deleted
       and (s.payload ->> 'date') >= p_month collate "C"
       and (s.payload ->> 'date') <  v_next collate "C"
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
            and exists (select 1 from public.sync_rows d
                         where d.user_id = p_tenant and d.entity = 'debts' and not d._deleted
                           and d.id = (rr.p ->> 'debtId')
                           and d.payload ->> 'type' = 'prosthetic')) as pd,
           app_private.m_n0(rr.p -> 'amount') as amt_f,
           rr.p as p
      from rr
  ),
  rf as (
    select c.clinic, c.cash, c.amt_f,
           app_private.m_c(c.amt_f) as amt_c,
           app_private.m_c(c.amt_f * (app_private.m_pct(c.p, p_pct) / 100)) as share_c,
           app_private.m_c(app_private.m_full(c.p)) as full_c,
           app_private.m_c(app_private.m_pay_lab(c.p, p_pct)) as pdlab_c,
           app_private.m_c(app_private.m_pay_clin(c.p, p_pct)) as pdclin_c,
           app_private.m_c(app_private.m_pd_doc(c.p)) as pddoc_c,
           app_private.m_pd_doc(c.p) as pddoc_f,
           (not c.an and not c.doc_only and not c.is_debt and not c.is_pros
              and not c.is_dp and not c.pay_lit) as fa,
           (c.is_dp and not c.pd) as fb,
           c.pd as fc,
           c.an as fd,
           (not c.an and not c.is_debt and not c.is_pros and not c.is_dp and not c.pay_lit) as fe
      from rc c
  ),
  pp as (
    select case when jsonb_typeof(s.payload -> 'clinic') = 'string' then s.payload ->> 'clinic' end as clinic,
           app_private.m_cash(s.payload -> 'payment') as cash,
           app_private.m_truthy(s.payload -> 'isDebt') as is_debt,
           app_private.m_n0(s.payload -> 'total') as tot_f,
           app_private.m_c(app_private.m_n0(s.payload -> 'total')) as tot_c,
           app_private.m_c(app_private.m_n0(s.payload -> 'labValue')) as lab_c,
           app_private.m_c(app_private.m_n0(s.payload -> 'clinicShare')) as clin_c,
           app_private.m_n0(s.payload -> 'doctorShare') as doc_f,
           app_private.m_c(app_private.m_n0(s.payload -> 'doctorShare')) as doc_c
      from public.sync_rows s
     where s.user_id = p_tenant and s.entity = 'prosthetics' and not s._deleted
       and (s.payload ->> 'date') >= p_month collate "C"
       and (s.payload ->> 'date') <  v_next collate "C"
  ),
  grps as (
    select '*'::text as g, null::text as cl
    union all
    select 'c:' || n, n from (
      select clinic as n from rr where clinic is not null and clinic <> ''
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
        'yr/analyses', v_ana,
        'exp/total', v_exp) as fields
      from d3 t where t.g = '*'
  ),
  clinic_rows as (
    select substr(t.g, 3) as nm, t.grand_c, t.doctor_f, t.clinic_c, t.lab_c, t.doctor_f as dd
      from d3 t
     where t.g <> '*'
       and (t.grand_c <> 0 or t.doctor_f <> 0 or t.clinic_c <> 0)
  ),
  clinic_ord as (
    select c.*, (row_number() over (order by c.grand_c desc, c.nm collate "C" asc) - 1) as ord
      from clinic_rows c
  )
  select m.ck, m.fields from main_row m
  union all
  select 'c:' || o.nm,
         jsonb_build_object('revenue', o.grand_c,
                            'doctor', app_private.m_c(o.doctor_f),
                            'clinicShare', o.clinic_c,
                            'lab', o.lab_c,
                            'ord', o.ord)
    from clinic_ord o;
end
$fn$;

revoke all on function app_private.money_month_core(uuid, text, float8) from public, anon, authenticated;

create or replace function public.compute_money_month(p_month text, p_doctor_pct numeric)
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
  v_pct     float8;
  v_uses    boolean;
  v_a       jsonb;
  v_b       jsonb;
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
  v_pct := p_doctor_pct::float8;

  select exists (
    select 1 from (
      select s.payload p from public.sync_rows s
       where s.user_id = v_tenant and s.entity in ('records', 'prosthetics') and not s._deleted
         and (s.payload ->> 'date') >= p_month collate "C"
         and (s.payload ->> 'date') <  app_private.m_next_month(p_month) collate "C"
      union all
      select s.payload from public.sync_rows s
       where s.user_id = v_tenant and s.entity = 'records' and not s._deleted
         and (s.payload ->> 'incomeDate') >= p_month collate "C"
         and (s.payload ->> 'incomeDate') <  app_private.m_next_month(p_month) collate "C"
         and not ((s.payload ->> 'date') >= p_month collate "C"
                  and (s.payload ->> 'date') < app_private.m_next_month(p_month) collate "C")
         and app_private.m_truthy(s.payload -> 'isAnalysis')
    ) x
    where not (jsonb_typeof(x.p -> '_rateSnapshot') = 'object'
               and app_private.m_js(x.p -> '_rateSnapshot' -> 'doctorPct') not in
                   ('NaN'::float8, 'Infinity'::float8, '-Infinity'::float8))
  ) into v_uses;
  if not v_uses then
    select jsonb_agg(jsonb_build_object('k', c.clinic_key, 'f', c.fields) order by c.clinic_key)
      into v_a from app_private.money_month_core(v_tenant, p_month, 0) c;
    select jsonb_agg(jsonb_build_object('k', c.clinic_key, 'f', c.fields) order by c.clinic_key)
      into v_b from app_private.money_month_core(v_tenant, p_month, 100) c;
    v_uses := v_a is distinct from v_b;
  end if;

  return query
    select o.clinic_key, p_month, 1, o.fields, v_uses, p_doctor_pct
      from app_private.money_month_core(v_tenant, p_month, v_pct) o
     where v_clinics is null
        or (o.clinic_key like 'c:%' and substr(o.clinic_key, 3) = any (v_clinics));
end
$fn$;

revoke all on function public.compute_money_month(text, numeric) from public, anon;
grant execute on function public.compute_money_month(text, numeric) to authenticated;

-- 4) إعادة norm_name (كما في 0110) و search_patients_v2 (كما في 0124)
create or replace function public.norm_name(p text)
returns text
language sql
immutable
set search_path = public, extensions, pg_temp
as $body$
  select REPLACE(LOWER(TRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(coalesce(p, ''),'ً',''),'ٌ',''),'ٍ',''),'َ',''),'ُ',''),'ِ',''),'ّ',''),'ْ',''),'ٓ',''),'ٔ',''),'ٕ',''),'ٖ',''),'ٗ',''),'٘',''),'ٙ',''),'ٚ',''),'ٛ',''),'ٜ',''),'ٝ',''),'ٞ',''),'ٟ',''),'ٰ',''),'أ','ا'),'إ','ا'),'آ','ا'),'ٱ','ا'),'ة','ه'),'ى','ي'),'ئ','ي'),'ؤ','و'))),'ـ','')
$body$;

revoke all on function public.norm_name(text) from public, anon;
grant execute on function public.norm_name(text) to authenticated;
do $do$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.norm_name(text) to service_role;
  end if;
end
$do$;

create or replace function public.search_patients_v2(
  p_q text,
  p_after_bucket integer default null,
  p_after_key text default null,
  p_after_id text default null,
  p_limit integer default 20
)
returns table(
  id text,
  name text,
  file_code text,
  clinic_id text,
  bucket integer,
  sort_key text
)
language sql
stable
security invoker
set search_path = public, extensions, pg_temp
as $function$
  with q as (
    select
      public.norm_name(p_q)                                 as nq,
      public.norm_phone(p_q)                                as dq,
      upper(btrim(coalesce(p_q, '')))                       as cq,
      char_length(btrim(coalesce(p_q, '')))                 as qlen,
      (btrim(coalesce(p_q, '')) ~ '^[0-9٠-٩۰-۹ +()./-]+$')  as digits_shape
  ),
  qq as (
    select
      nq, dq, cq, qlen,
      replace(replace(replace(nq, '\', '\\'), '%', '\%'), '_', '\_') as nq_esc,
      replace(replace(replace(dq, '\', '\\'), '%', '\%'), '_', '\_') as dq_esc,
      replace(replace(replace(cq, '\', '\\'), '%', '\%'), '_', '\_') as cq_esc,
      (digits_shape and char_length(dq) >= 3)                         as is_phone
    from q
  ),
  hits as (
    select
      s.id                                   as h_id,
      s.payload                              as h_payload,
      coalesce(s.clinic_id::text, '')        as h_clinic,
      public.norm_name(s.payload->>'name')   as nn
    from public.sync_rows s, qq
    where s.user_id = (select app_private.my_tenant())
      and s.entity = 'patients'
      and s._deleted = false
      and qq.qlen >= 2
      and (
        (qq.nq <> ''
          and public.norm_name(s.payload->>'name')
              like '%' || qq.nq_esc || '%' escape '\')
        or (qq.is_phone
          and public.norm_phone(s.payload->>'phone')
              like '%' || qq.dq_esc || '%' escape '\')
        or (qq.cq <> ''
          and upper(btrim(coalesce(s.payload->>'file_code', '')))
              like qq.cq_esc || '%' escape '\')
      )
  ),
  fuzzy as (
    select
      s.id                                   as h_id,
      s.payload                              as h_payload,
      coalesce(s.clinic_id::text, '')        as h_clinic,
      public.norm_name(s.payload->>'name')   as nn
    from public.sync_rows s, qq
    where s.user_id = (select app_private.my_tenant())
      and s.entity = 'patients'
      and s._deleted = false
      and qq.qlen >= 2
      and char_length(qq.nq) >= 3
      and public.norm_name(s.payload->>'name') % qq.nq
      and similarity(public.norm_name(s.payload->>'name'), qq.nq) >= 0.3
      and not exists (select 1 from hits h where h.h_id = s.id)
    order by similarity(public.norm_name(s.payload->>'name'), qq.nq) desc,
             s.id collate "C"
    limit 200
  ),
  ranked as (
    select
      h.h_id, h.h_payload, h.h_clinic, h.nn,
      case
        when (qq.nq <> '' and h.nn = qq.nq)
          or (qq.is_phone
              and public.norm_phone(h.h_payload->>'phone') = qq.dq)
          or (qq.cq <> ''
              and upper(btrim(coalesce(h.h_payload->>'file_code', ''))) = qq.cq)
          then 0
        when (qq.nq <> ''
              and (h.nn like qq.nq_esc || '%' escape '\'
                   or ' ' || h.nn like '% ' || qq.nq_esc || '%' escape '\'))
          or (qq.cq <> ''
              and upper(btrim(coalesce(h.h_payload->>'file_code', '')))
                  like qq.cq_esc || '%' escape '\')
          then 1
        else 2
      end as r_bucket
    from hits h, qq
    union all
    select f.h_id, f.h_payload, f.h_clinic, f.nn, 3 as r_bucket
    from fuzzy f
  )
  select
    r.h_id                                     as id,
    coalesce(r.h_payload->>'name', '')         as name,
    coalesce(r.h_payload->>'file_code', '')    as file_code,
    r.h_clinic                                 as clinic_id,
    r.r_bucket                                 as bucket,
    r.nn                                       as sort_key
  from ranked r
  where p_after_bucket is null
     or (r.r_bucket, r.nn collate "C", r.h_id collate "C")
        > (p_after_bucket, p_after_key collate "C", p_after_id collate "C")
  order by r.r_bucket, r.nn collate "C", r.h_id collate "C"
  limit greatest(1, least(coalesce(p_limit, 20), 50));
$function$;

revoke all on function public.search_patients_v2(text, integer, text, text, integer)
  from public, anon;
grant execute on function public.search_patients_v2(text, integer, text, text, integer)
  to authenticated;

-- 5) إعادة pull_changes_v2 كما في 0126
create or replace function public.pull_changes_v2(
  p_lower     bigint  default 0,
  p_page_txid bigint  default null::bigint,
  p_page_seq  bigint  default 0,
  p_upto      bigint  default null::bigint,
  p_limit     integer default 500)
returns jsonb
language plpgsql
security definer
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
declare
  v_tenant  uuid;
  v_clinics text[];
  v_safe    bigint;
  v_rows    jsonb;
  v_hor     bigint;
  v_lim     integer := least(greatest(coalesce(p_limit, 500), 1), 2000);
begin
  if auth.uid() is null then raise exception 'pull_changes: not authenticated'; end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'safe', coalesce(p_lower, 0), 'archive_horizon', 0);
  end if;
  v_clinics := app_private.my_clinics();
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);

  if p_page_txid is null then
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select * from sync_rows
         where user_id = v_tenant
           and txid >= coalesce(p_lower, 0) and txid < v_safe
           and (v_clinics is null
                or (entity <> 'settings' and clinic_id = any (v_clinics))
                or app_private.can_see_row(entity, id, clinic_id, payload))
         order by txid, server_seq
         limit v_lim
      ) t;
  else
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select * from sync_rows
         where user_id = v_tenant
           and txid >= greatest(coalesce(p_lower, 0), p_page_txid) and txid < v_safe
           and (txid, server_seq) > (p_page_txid, coalesce(p_page_seq, 0))
           and (v_clinics is null
                or (entity <> 'settings' and clinic_id = any (v_clinics))
                or app_private.can_see_row(entity, id, clinic_id, payload))
         order by txid, server_seq
         limit v_lim
      ) t;
  end if;

  select max_archived_txid into v_hor from public.archive_horizon where user_id = v_tenant;
  return jsonb_build_object('rows', v_rows, 'safe', v_safe,
                            'archive_horizon', coalesce(v_hor, 0),
    'horizon', coalesce((select min(cursor_txid) from public.device_sync_state
                          where user_id = v_tenant
                            and last_seen_at > now() - interval '30 days'), 0));
end
$function$;

revoke all on function public.pull_changes_v2(bigint, bigint, bigint, bigint, integer)
  from public, anon;
grant execute on function public.pull_changes_v2(bigint, bigint, bigint, bigint, integer)
  to authenticated;

-- 6) إعادة bootstrap_window كما في 0127 (النسخة الحيّة قبل 0133)
create or replace function public.bootstrap_window(
  p_since      date,
  p_phase      integer default 0,
  p_after_a    text    default null,
  p_after_b    text    default null,
  p_hw         bigint  default null,
  p_limit      integer default 1000,
  p_appt_since date    default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path to 'public', 'extensions', 'pg_temp'
as $function$
declare
  v_tenant  uuid;
  v_clinics text[];
  v_lim     integer := least(greatest(coalesce(p_limit, 1000), 1), 2000);
  v_phase   integer := coalesce(p_phase, 0);
  v_since   text;
  v_hw      bigint;
  v_maxtx   bigint;
  v_maxseq  bigint;
  v_filter  constant text :=
    ' and ($6 is null or (s.entity <> ''settings'' and s.clinic_id = any ($6))
            or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))';
  v_inner   text;
  v_ent     text;
  v_rows    jsonb;
  v_more    boolean;
  v_last    jsonb;
  v_next    jsonb;
begin
  if auth.uid() is null then
    raise exception 'bootstrap_window: not authenticated' using errcode = '28000';
  end if;
  if p_since is null then
    raise exception 'bootstrap_window: p_since required' using errcode = '22023';
  end if;
  if v_phase < 0 or v_phase > 12 then
    raise exception 'bootstrap_window: bad phase %', v_phase using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'has_more', false, 'next', null, 'high_water', coalesce(p_hw, 0));
  end if;
  v_clinics := app_private.my_clinics();

  v_hw := coalesce(p_hw, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  if p_hw is null then
    select s.txid, s.server_seq into v_maxtx, v_maxseq
      from public.sync_rows s
     where s.user_id = v_tenant
       and (v_clinics is null
            or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
            or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
     order by s.txid desc, s.server_seq desc
     limit 1;
  end if;

  v_since := to_char(case when v_phase = 6 then coalesce(p_appt_since, p_since) else p_since end,
                     'YYYY-MM-DD');

  if v_phase in (0, 1, 2) then
    v_ent := (array['patients', 'settings', 'employees'])[v_phase + 1];
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and s.entity = %L and not s._deleted
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_ent, v_filter);
  elsif v_phase between 3 and 8 then
    v_ent := (array['records', 'prosthetics', 'expenses', 'appointments', 'debts',
                    'queue_patients'])[v_phase - 2];
    v_inner := format(
      'select s.*, (s.payload ->> ''date'') as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and s.entity = %L and not s._deleted
          and (s.payload ->> ''date'') >= $2
          and ((s.payload ->> ''date''), s.id) > (coalesce($3, ''''), coalesce($4, '''')) %s
        order by (s.payload ->> ''date''), s.id limit $5', v_ent, v_filter);
  elsif v_phase = 9 then
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and s.entity = ''debts'' and not s._deleted
          and public.debt_is_open(s.payload)
          and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2)
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_filter);
  elsif v_phase = 10 then
    v_inner :=
      'select l.*, d.id as _ka, l.id as _kb
         from public.sync_rows d
        cross join lateral (
          select s.* from public.sync_rows s
           where s.user_id = $1 and s.entity = ''records'' and not s._deleted
             and (s.payload ->> ''debtId'') = d.id
             and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2)' || v_filter || '
        ) l
        where d.user_id = $1 and d.entity = ''debts'' and not d._deleted
          and public.debt_is_open(d.payload)
          and d.id >= coalesce($3, '''')
          and (d.id, l.id) > (coalesce($3, ''''), coalesce($4, ''''))
        order by d.id, l.id limit $5';
  elsif v_phase = 12 then
    v_inner := format(
      'select s.*, s.entity as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and not s._deleted
          and coalesce(s.payload ->> ''date'', '''') = ''''
          and s.entity in (''records'', ''prosthetics'', ''expenses'', ''appointments'',
                           ''debts'', ''queue_patients'')
          and (s.entity, s.id) > (coalesce($3, ''''), coalesce($4, '''')) %s
        order by s.entity, s.id limit $5', v_filter);
  else
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.sync_rows s
        where s.user_id = $1 and s.entity = ''prosthetics'' and not s._deleted
          and s.id > coalesce($4, '''')
          and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2)
          and s.id in (select d.payload ->> ''prostheticId'' from public.sync_rows d
                        where d.user_id = $1 and d.entity = ''debts'' and not d._deleted
                          and public.debt_is_open(d.payload)
                          and (d.payload ->> ''prostheticId'') is not null) %s
        order by s.id limit $5', v_filter);
  end if;

  execute format(
    'select coalesce(jsonb_agg(to_jsonb(r) - ''_ka'' - ''_kb'' - ''_k_rn'' order by r._k_rn)
                       filter (where r._k_rn <= %1$s), ''[]''::jsonb),
            count(*) > %1$s,
            (array_agg(jsonb_build_object(''a'', r._ka, ''b'', r._kb))
               filter (where r._k_rn = %1$s))[1]
       from (select q.*, row_number() over (order by q._ka, q._kb) as _k_rn
               from (%2$s) q) r', v_lim, v_inner)
    into v_rows, v_more, v_last
    using v_tenant, v_since, p_after_a, p_after_b, v_lim + 1, v_clinics;

  if v_more then
    v_next := jsonb_build_object('phase', v_phase, 'a', v_last -> 'a', 'b', v_last -> 'b');
  elsif v_phase < 12 then
    v_next := jsonb_build_object('phase', v_phase + 1, 'a', null, 'b', null);
  else
    v_next := null;
  end if;

  return jsonb_build_object('rows', v_rows, 'has_more', v_next is not null, 'next', v_next,
                            'high_water', v_hw, 'max_txid', v_maxtx, 'max_server_seq', v_maxseq);
end
$function$;

revoke all on function public.bootstrap_window(date, integer, text, text, bigint, integer, date)
  from public, anon;
grant execute on function public.bootstrap_window(date, integer, text, text, bigint, integer, date)
  to authenticated;

-- 7) إعادة apply_changes كما في 0123
create or replace function public.apply_changes(ops jsonb)
 returns jsonb
 language plpgsql
 set search_path to 'public', 'extensions', 'pg_temp'
as $function$
declare
  v_tenant  uuid := app_private.my_tenant();
  v_is_mem  boolean := auth.uid() is distinct from app_private.my_tenant();
  v_wr      text;
  op        jsonb;
  v_opid    text; v_entity text; v_action text; v_id text; v_hlc text;
  v_payload jsonb; v_clinic text; v_origin text;
  cur       sync_rows%rowtype;
  fin       sync_rows%rowtype;
  did_apply boolean;
  v_feat    jsonb;
  results   jsonb := '[]'::jsonb;
  v_cc      int;
  v_guard   jsonb;
  v_ro      jsonb;
  v_ro_done boolean := false;
  v_active  jsonb;
  v_op_cl   text;
  v_cur_cl  text;
  v_max     int;
  v_names   jsonb;
  v_cl_done boolean := false;
  v_cl_live_start int := 0;
  v_cl_batch_dels int := 0;
  v_cl_batch_adds int := 0;
begin
  if auth.uid() is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  if v_tenant is null then
    for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
      v_entity := op->>'entity';
      v_id     := coalesce(op->>'id', op->'row'->>'id');
      if v_entity is null or v_id is null then
        continue;
      end if;
      results := results || jsonb_build_object(
        'op_id', op->>'op_id', 'entity', v_entity, 'id', v_id,
        'rejected', 'membership_revoked');
    end loop;
    return jsonb_build_object('results', results, 'error', 'membership_revoked');
  end if;

  if not public.license_allows_sync(v_tenant) then
    raise exception 'license: subscription inactive — activate to sync'
      using errcode = 'P0001';
  end if;

  if exists (
    select 1 from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) c(op)
     where c.op->>'entity' = 'settings'
       and coalesce(c.op->>'id', c.op->'row'->>'id') like 'cfg:l:clinics:%'
  ) then
    v_names := public.clinic_names(v_tenant);
    v_cl_live_start := jsonb_array_length(v_names);
    select count(*) into v_cl_batch_dels
      from (
        select distinct coalesce(d.op->>'id', d.op->'row'->>'id') as target
          from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) d(op)
         where d.op->>'entity' = 'settings'
           and coalesce(d.op->>'action', 'upsert') = 'delete'
           and coalesce(d.op->>'id', d.op->'row'->>'id') like 'cfg:l:clinics:%'
           and not (
             d.op->>'op_id' is not null
             and exists (
               select 1 from applied_ops a
                where a.user_id = v_tenant and a.op_id = d.op->>'op_id')
           )
      ) t
     where exists (
       select 1 from sync_rows r
        where r.user_id = v_tenant and r.entity = 'settings'
          and r.id = t.target
          and coalesce(r._deleted, false) = false
     );
    v_cl_done := true;
  end if;

  for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
    v_opid    := op->>'op_id';
    v_entity  := op->>'entity';
    v_action  := coalesce(op->>'action', 'upsert');
    v_payload := coalesce(op->'row', '{}'::jsonb);
    v_id      := coalesce(op->>'id',  v_payload->>'id');
    v_hlc     := coalesce(op->>'hlc', v_payload->>'_hlc');
    v_clinic  := v_payload->>'clinic_id';
    v_origin  := v_payload->>'_origin';

    if v_entity is null or v_id is null then
      continue;
    end if;

    if v_is_mem then
      if app_private.stored_row_hidden(v_tenant, v_entity, v_id) then
        v_wr := 'clinic_forbidden';
      else
        v_wr := app_private.can_write_row(
                  v_entity, v_id, nullif(v_clinic, ''),
                  nullif(app_private.stored_clinic_of(v_tenant, v_entity, v_id), ''));
      end if;
      if v_wr is not null then
        results := results || jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', v_wr, 'clinic', nullif(v_clinic, ''));
        continue;
      end if;
    end if;

    if v_entity = 'settings' and v_id = 'app.config' and v_action <> 'delete'
       and jsonb_typeof(v_payload->'value'->'clinics') = 'array' then
      v_cc := jsonb_array_length(v_payload->'value'->'clinics');
      if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
      v_active := v_feat->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(v_feat->>'max_clinics','')::int,
                      jsonb_array_length(v_active)) then
        null;
      else
        v_guard := public.clinics_guard(v_tenant, v_cc);
        if (v_guard->>'block')::boolean then
          raise exception 'clinics_over_limit: % of %',
            v_guard->>'count', v_guard->>'max' using errcode = 'P0001';
        end if;
      end if;
    end if;

    if v_entity = 'settings' and v_id like 'cfg:l:clinics:%'
       and v_action <> 'delete'
       and (v_payload->'value'->>'v') is not null then
      if not exists (
        select 1 from sync_rows r
         where r.user_id = v_tenant and r.entity = 'settings' and r.id = v_id
           and coalesce(r._deleted, false) = false
      ) then
        if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
        v_max := nullif(v_feat->>'max_clinics', '')::int;
        if v_max is not null and v_max > 0
           and public.clinics_enforcement_on() then
          if not v_cl_done then
            v_names := public.clinic_names(v_tenant);
            v_cl_live_start := jsonb_array_length(v_names);
            v_cl_done := true;
          end if;
          if not exists (
               select 1 from jsonb_array_elements(v_names) n
                where trim(both from n.value #>> '{}') =
                      trim(both from v_payload->'value'->>'v')
             ) then
            v_cl_batch_adds := v_cl_batch_adds + 1;
            if v_cl_live_start + v_cl_batch_adds - v_cl_batch_dels >
               greatest(v_max, v_cl_live_start) then
              results := results || jsonb_build_object(
                'op_id', v_opid, 'entity', v_entity, 'id', v_id,
                'rejected', 'clinics_over_limit',
                'max', v_max, 'live', v_cl_live_start);
              continue;
            end if;
          end if;
        end if;
      end if;
    end if;

    v_op_cl := coalesce(nullif(trim(both from v_payload->>'clinic'), ''),
                        nullif(trim(both from v_payload->>'clinic_id'), ''),
                        nullif(trim(both from v_clinic), ''));
    select * into cur from sync_rows
     where user_id = v_tenant and entity = v_entity and id = v_id;
    v_cur_cl := nullif(trim(both from cur.clinic_id), '');
    if v_entity <> 'settings' and (v_op_cl is not null or v_cur_cl is not null) then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_tenant);
        v_ro_done := true;
      end if;
      if v_ro is not null and (
           (v_op_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_op_cl))
        or (v_cur_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_cur_cl))
      ) then
        results := results || jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', 'clinic_readonly',
          'clinic', coalesce(v_op_cl, v_cur_cl));
        continue;
      end if;
    end if;

    v_hlc := public.hlc_clamp_future(v_hlc);
    if v_payload ? '_hlc' then
      v_payload := jsonb_set(v_payload, '{_hlc}', to_jsonb(v_hlc));
    end if;

    if v_opid is not null and exists (select 1 from applied_ops where user_id = v_tenant and op_id = v_opid) then
      select * into fin from sync_rows where user_id = v_tenant and entity = v_entity and id = v_id;
      results := results || jsonb_build_object(
        'op_id', v_opid, 'entity', v_entity, 'id', v_id,
        'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'skipped', true);
      continue;
    end if;

    select * into cur from sync_rows where user_id = v_tenant and entity = v_entity and id = v_id;
    did_apply := false;

    if not found
       or hlc_is_newer(v_hlc, cur._hlc)
       or (cur._hlc is distinct from public.hlc_clamp_future(cur._hlc)
           and v_hlc = public.hlc_clamp_future(v_hlc)) then
      insert into sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
      values (v_tenant, v_entity, v_id, v_payload, v_clinic, v_hlc, (v_action = 'delete'), v_origin)
      on conflict (user_id, entity, id) do update
        set payload   = excluded.payload,
            clinic_id = excluded.clinic_id,
            _hlc      = excluded._hlc,
            _deleted  = excluded._deleted,
            _origin   = excluded._origin;
      did_apply := true;
    end if;

    if v_opid is not null then
      insert into applied_ops (user_id, op_id) values (v_tenant, v_opid)
      on conflict (user_id, op_id) do nothing;
    end if;

    select * into fin from sync_rows where user_id = v_tenant and entity = v_entity and id = v_id;
    results := results || jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'applied', did_apply);
  end loop;

  return jsonb_build_object('results', results);
end;
$function$;

revoke all on function public.apply_changes(jsonb) from public, anon;
grant execute on function public.apply_changes(jsonb) to authenticated;
do $do$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.apply_changes(jsonb) to service_role;
  end if;
end
$do$;

-- 8) إعادة purge_expired كما في 0124
create or replace function public.purge_expired(p_retain_days integer default 7, p_abandon_days integer default 180)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions', 'pg_temp'
as $function$
declare
  v_uid        uuid := app_private.my_tenant();
  v_my         text[] := app_private.my_clinics();
  v_min_cursor bigint;
  v_devices    int;
  n            int;
begin
  if v_uid is null then
    if auth.uid() is null then raise exception 'غير مصادَق'; end if;
    raise exception 'membership_revoked' using errcode = '42501';
  end if;

  select count(*), min(cursor_txid)
    into v_devices, v_min_cursor
    from public.device_sync_state
   where user_id = v_uid
     and last_seen_at > now() - make_interval(days => greatest(coalesce(p_abandon_days, 180), 1));

  delete from sync_rows
   where user_id = v_uid
     and _deleted = true
     and updated_at <
         now() - make_interval(days => greatest(coalesce(p_retain_days, 7), 7))
     and (v_devices = 0 or txid < coalesce(v_min_cursor, 0))
     and (v_my is null or app_private.can_see_row(entity, id, clinic_id, payload));

  get diagnostics n = row_count;

  return jsonb_build_object(
    'purged', n,
    'active_devices', v_devices,
    'min_cursor', v_min_cursor
  );
end;
$function$;

revoke all on function public.purge_expired(integer, integer) from public, anon;
grant execute on function public.purge_expired(integer, integer) to authenticated, service_role;

-- 9) إعادة verify_license كما في 0090 (افتراضي grace_days = 1)
create or replace function public.verify_license(p_device jsonb)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_uid        uuid := (select auth.uid());
  v_device_id  text := nullif(p_device->>'device_id', '');
  v_hw_id      text := left(nullif(p_device->>'hw_id', ''), 64);
  v_platform   text := nullif(p_device->>'platform', '');
  v_model      text := nullif(p_device->>'model', '');
  v_app_ver    text := nullif(p_device->>'app_version', '');
  v_brand      text := nullif(p_device->>'brand', '');
  v_os_ver     text := nullif(p_device->>'os_version', '');

  v_gate       jsonb;
  v_trial_cfg  jsonb;
  v_lic_cfg    jsonb;
  v_enforce    boolean;
  v_trial_en   boolean;
  v_trial_days int;
  v_grace      int;

  s            public.subscriptions%rowtype;
  v_had_paid   boolean;
  v_trial_plan public.plans%rowtype;
  v_plan_code  text;
  v_eff        jsonb;
  v_max_dev    int;
  v_dev_count  int;
  v_dev_enf    boolean;
  v_dev_block  boolean := false;
  v_dev_allow  boolean := true;
  v_mine       public.devices%rowtype;
  v_seat       text := 'none';
  v_recent     boolean;

  v_used       bigint := 0;
  v_quota      bigint;
  v_files      int := 0;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  select value into v_gate      from app_private.config where key = 'gate';
  select value into v_trial_cfg from app_private.config where key = 'trial';
  select value into v_lic_cfg   from app_private.config where key = 'license';
  v_enforce    := coalesce((v_gate->>'enforce')::boolean, false);
  v_trial_en   := coalesce((v_trial_cfg->>'enabled')::boolean, false);
  v_trial_days := coalesce((v_trial_cfg->>'days')::int, 14);
  v_dev_enf    := coalesce((v_gate->>'enforce_devices')::boolean, false);
  v_grace      := coalesce((v_lic_cfg->>'grace_days')::int, 1);

  insert into public.user_presence (user_id, last_seen, app_version, platform, updated_at)
  values (v_uid, now(), v_app_ver, v_platform, now())
  on conflict (user_id) do update set
    last_seen   = now(),
    app_version = coalesce(excluded.app_version, public.user_presence.app_version),
    platform    = coalesce(excluded.platform,    public.user_presence.platform),
    updated_at  = now();

  select * into s from public.subscriptions where user_id = v_uid;

  if (s.user_id is null or s.status = 'none') and v_trial_en then
    select not exists (
      select 1 from public.activation_codes c where c.bound_user_id = v_uid
    ) into v_had_paid;
    if v_had_paid then
      select * into v_trial_plan from public.plans where code = 'trial';
      insert into public.subscriptions
        (user_id, plan_id, status, starts_at, expires_at, trial, features, limits_override)
      values
        (v_uid, v_trial_plan.id, 'trial', now(),
         now() + make_interval(days => v_trial_days), true, '{}'::jsonb, '{}'::jsonb)
      on conflict (user_id) do update set
        plan_id    = excluded.plan_id,
        status     = 'trial',
        starts_at  = coalesce(public.subscriptions.starts_at, excluded.starts_at),
        expires_at = excluded.expires_at,
        trial      = true,
        updated_at = now();
      select * into s from public.subscriptions where user_id = v_uid;
    end if;
  end if;

  if s.user_id is not null
     and s.status in ('active','trial')
     and s.expires_at is not null
     and s.expires_at < now() then
    update public.subscriptions
       set status = 'expired', updated_at = now()
     where user_id = v_uid;
    select * into s from public.subscriptions where user_id = v_uid;
  end if;

  select code into v_plan_code from public.plans where id = s.plan_id;
  v_eff     := coalesce(public.effective_features(v_uid), '{}'::jsonb);
  v_max_dev := nullif(v_eff->>'max_devices', '')::int;

  if v_device_id is not null then
    select * into v_mine
      from public.devices
     where user_id = v_uid and device_id = v_device_id;

    if v_mine.id is null and v_hw_id is not null then
      select * into v_mine
        from public.devices
       where user_id = v_uid and hw_id = v_hw_id and revoked = false
       order by coalesce(last_seen, first_seen) desc
       limit 1;
      if v_mine.id is not null then
        update public.devices
           set device_id = v_device_id, last_seen = now(), last_sync = now()
         where id = v_mine.id;
        insert into public.admin_audit
          (actor, actor_email, action, target_user, target_email, detail)
        values (v_uid, (select email from auth.users where id = v_uid),
                'device_seat_reused', v_uid,
                (select email from auth.users where id = v_uid),
                jsonb_build_object('row', v_mine.id,
                                   'old_device', v_mine.device_id,
                                   'new_device', v_device_id));
        v_mine.device_id := v_device_id;
        v_seat := 'reused';
      end if;
    end if;

    if v_mine.id is not null and v_mine.revoked = false then
      update public.devices set
        platform    = coalesce(v_platform, platform),
        model       = coalesce(v_model, model),
        brand       = coalesce(v_brand, brand),
        os_version  = coalesce(v_os_ver, os_version),
        app_version = coalesce(v_app_ver, app_version),
        hw_id       = coalesce(v_hw_id, hw_id),
        last_seen   = now(),
        last_sync   = now()
      where id = v_mine.id;
      if v_seat = 'none' then v_seat := 'kept'; end if;
    else
      select count(*) into v_dev_count
        from public.devices
       where user_id = v_uid and revoked = false;
      v_dev_block := v_dev_enf
                     and v_max_dev is not null and v_max_dev > 0
                     and v_dev_count >= v_max_dev;

      insert into public.devices (user_id, device_id, hw_id, platform, model, brand,
                                  os_version, app_version, first_seen, last_seen,
                                  last_sync, revoked)
      values (v_uid, v_device_id, v_hw_id, v_platform, v_model, v_brand, v_os_ver,
              v_app_ver, now(), now(), now(), v_dev_block)
      on conflict (user_id, device_id) do update set
        platform    = coalesce(excluded.platform, public.devices.platform),
        model       = coalesce(excluded.model, public.devices.model),
        brand       = coalesce(excluded.brand, public.devices.brand),
        os_version  = coalesce(excluded.os_version, public.devices.os_version),
        app_version = coalesce(excluded.app_version, public.devices.app_version),
        hw_id       = coalesce(excluded.hw_id, public.devices.hw_id),
        last_seen   = now(),
        last_sync   = now(),
        revoked     = v_dev_block;
      v_seat := case when v_dev_block then 'blocked' else 'new' end;

      if (not v_dev_enf) and v_max_dev is not null and v_max_dev > 0
         and v_dev_count >= v_max_dev then
        select exists(
          select 1 from public.admin_audit
           where action = 'device_over_probe' and target_user = v_uid
             and created_at > now() - interval '1 hour'
        ) into v_recent;
        if not v_recent then
          insert into public.admin_audit
            (actor, actor_email, action, target_user, target_email, detail)
          values (v_uid, (select email from auth.users where id = v_uid),
                  'device_over_probe', v_uid,
                  (select email from auth.users where id = v_uid),
                  jsonb_build_object('devices', v_dev_count, 'max', v_max_dev));
        end if;
      end if;
    end if;
  end if;

  v_dev_allow := not v_dev_block;
  select count(*) into v_dev_count
    from public.devices
   where user_id = v_uid and revoked = false;

  select used_bytes, quota_bytes, file_count
    into v_used, v_quota, v_files
    from public.storage_usage where user_id = v_uid;
  v_used  := coalesce(v_used, 0);
  v_files := coalesce(v_files, 0);
  if v_quota is null then
    v_quota := public.storage_quota_bytes(v_uid);
  end if;

  return jsonb_build_object(
    'enforce',        v_enforce,
    'status',         coalesce(s.status, 'none'),
    'plan_code',      v_plan_code,
    'features',       v_eff,
    'expires_at',     s.expires_at,
    'server_time',    now(),
    'session_epoch',  coalesce(s.session_epoch, 0),
    'grace_days',     v_grace,
    'trial',          jsonb_build_object('enabled', v_trial_en, 'days', v_trial_days),
    'device_allowed', v_dev_allow,
    'device_block',   v_dev_block,
    'device_enforced', v_dev_enf,
    'device_count',   v_dev_count,
    'max_devices',    v_max_dev,
    'hw_seat',        v_seat,
    'storage', jsonb_build_object(
      'used_bytes',  v_used,
      'quota_bytes', v_quota,
      'file_count',  v_files
    )
  );
end;
$function$;

revoke all on function public.verify_license(jsonb) from public, anon;
grant execute on function public.verify_license(jsonb) to authenticated;

-- 10) التراجع عن قيد money_month_snapshots_user_id_fkey من 0133
alter table public.money_month_snapshots
  drop constraint if exists money_month_snapshots_user_id_fkey;

commit;
