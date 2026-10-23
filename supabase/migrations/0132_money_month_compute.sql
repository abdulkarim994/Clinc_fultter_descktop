-- ============================================================================
--  T4 / هجرة 0132 — compute_money_month: حسابُ أرقام شهرٍ على الخادم (مسودة — غير مطبَّقة)
-- ============================================================================
--  ⚠ ملفٌّ فقط؛ لم يُنفَّذ على أيّ PostgreSQL (لا قاعدة في بيئة البناء) ولم يُطبَّق على أيّ قاعدة.
--  الغرضُ: جهازٌ جديدٌ يحصل على أرقام الأشهر القديمة بلا تنزيل صفوفٍ خام، حتى لو لم يرفع أيُّ
--  جهازٍ لقطةً. **لا يُعتمد عليها إلا بعد إثبات التكافؤ للقرش على الجهاز نفسِه** (money_snapshot_sync.dart).
--
--  القاعدة: المنطقُ الماليُّ لا يتغيّر. هذه الدالةُ تنسخ قواعدَ Dart حرفياً (انظر T4_REPORT.md):
--    month_stats.dart (getMonthRecs/…/monthData/prosDocEarnings) · profits_logic.dart
--    (getMonthlyReport/monthlyClinicRows/yearTotals/analysesRevenue) · treasury_logic.dart
--    (TreasurySlice/treasuryTotals/analysesTotals/prosPay*) · money.dart (toCents) · js_compat.dart
--    (jsNumber: أرقامٌ عربية، jsTruthy) · cash_payment.dart (كاش/نقد/نقدي) · treatment_tables.dart
--    (effectiveDoctorPct) · expenses_repository.monthExpenseTotals.
--
--  الواجهة: compute_money_month(p_month text, p_doctor_pct numeric)
--    returns (clinic_key, month, calc_version, fields jsonb, uses_fallback, doctor_pct)
--    مالك (my_clinics() NULL): '*' + كلُّ 'c:<اسم>' · عضو: مفاتيحُ 'c:' لعياداته فقط (مثل 0128).
--    calc_version = 1 (= kMoneySnapshotCalcVersion). إن رُفعت نسخةُ الحساب في التطبيق تُرفع هنا في هجرةٍ جديدة.
--
--  لا تُخزَّن treasury/debtRem (حيّةٌ دائماً) — كما في اللقطات المحلية.
--  التراجع: supabase/rollback/0132_money_month_compute.sql
-- ============================================================================

set lock_timeout = '10s';

-- ───────────────────────── مساعداتُ JS-semantics (داخلية، IMMUTABLE) ─────────────────────────

-- قصُّ المسافات كـ Dart String.trim (مسافاتٌ + NBSP + BOM).
create or replace function app_private.m_ws(s text)
returns text language sql immutable parallel safe
as $$ select regexp_replace(s, '^[\s\u00a0\ufeff]+|[\s\u00a0\ufeff]+$', '', 'g') $$;

-- jsTruthy على jsonb (غائب/null/false/0/'' = false؛ كائنٌ/مصفوفة = true).
create or replace function app_private.m_truthy(j jsonb)
returns boolean language sql immutable parallel safe
as $$
  select case when j is null then false
              else case jsonb_typeof(j)
                     when 'boolean' then (j = 'true'::jsonb)
                     when 'number'  then (j <> '0'::jsonb)
                     when 'string'  then ((j #>> '{}') <> '')
                     when 'null'    then false
                     else true
                   end
         end
$$;

-- jsNumber (قد تُرجع NaN): أرقامٌ عربية/فارسية، ٫ ⇒ '.', ٬ و ، تُسقَط، '' ⇒ 0، غيرُ ذلك ⇒ NaN.
create or replace function app_private.m_js(j jsonb)
returns float8 language plpgsql immutable parallel safe
as $$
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
$$;

-- jsNumOr0: NaN ⇒ 0 (و-0 ⇒ 0).
create or replace function app_private.m_n0(j jsonb)
returns float8 language sql immutable parallel safe
as $$ select case when app_private.m_js(j) = 'NaN'::float8 then 0::float8
                  else app_private.m_js(j) + 0 end $$;

-- Dart num.round(): النصفُ بعيداً عن الصفر (لا rint الزوجي).
create or replace function app_private.m_round(y float8)
returns bigint language sql immutable parallel safe
as $$
  select case when y >= 0
              then floor(y)::bigint + (case when y - floor(y) >= 0.5 then 1 else 0 end)
              else -(floor(-y)::bigint + (case when (-y) - floor(-y) >= 0.5 then 1 else 0 end))
         end
$$;

-- toCents(x) = (x*100).round()  (x double مفروغٌ من NaN).
create or replace function app_private.m_c(x float8)
returns bigint language sql immutable parallel safe
as $$ select app_private.m_round(x * 100) $$;

-- كاش = كاش/نقد/نقدي بعد القصّ (isCashPayment). null/غيرُ نصٍّ ⇒ تحويل.
create or replace function app_private.m_cash(j jsonb)
returns boolean language sql immutable parallel safe
as $$
  select case when j is null or jsonb_typeof(j) = 'null' then false
              else app_private.m_ws(j #>> '{}') in ('كاش', 'نقد', 'نقدي') end
$$;

-- effectiveDoctorPct: لقطةُ _rateSnapshot.doctorPct (إن كانت منتهيةً) مقصوصةً [0,100] وإلا النسبةُ الحيّة.
create or replace function app_private.m_pct(p jsonb, fb float8)
returns float8 language plpgsql immutable parallel safe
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

-- _fullAmount ثم amount (jsOr: truthy).
create or replace function app_private.m_full(p jsonb)
returns float8 language sql immutable parallel safe
as $$ select app_private.m_n0(case when app_private.m_truthy(p -> '_fullAmount')
                                   then p -> '_fullAmount' else p -> 'amount' end) $$;

-- prosPayLab حرفياً.
create or replace function app_private.m_pay_lab(p jsonb, dp float8)
returns float8 language plpgsql immutable parallel safe
as $$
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
$$;

-- prosPayDoc حرفياً.
create or replace function app_private.m_pay_doc(p jsonb, dp float8)
returns float8 language plpgsql immutable parallel safe
as $$
declare full_ float8; lab float8;
begin
  if p ? '_docAmount' then return app_private.m_n0(p -> '_docAmount'); end if;
  full_ := app_private.m_full(p);
  lab   := app_private.m_pay_lab(p, dp);
  return app_private.m_round((full_ - lab) * dp / 100 * 100)::float8 / 100;
end
$$;

-- prosPayClin حرفياً.
create or replace function app_private.m_pay_clin(p jsonb, dp float8)
returns float8 language sql immutable parallel safe
as $$
  select greatest(app_private.m_round((app_private.m_full(p)
                                       - app_private.m_pay_lab(p, dp)
                                       - app_private.m_pay_doc(p, dp)) * 100)::float8 / 100, 0)
$$;

-- pdDocAmt: _docAmount إن وُجد المفتاحُ وإلا amount.
create or replace function app_private.m_pd_doc(p jsonb)
returns float8 language sql immutable parallel safe
as $$ select case when p ? '_docAmount' then app_private.m_n0(p -> '_docAmount')
                  else app_private.m_n0(p -> 'amount') end $$;

-- مبلغُ مصروفٍ كما يجمعه SQLite (عمودٌ REAL): رقمٌ أو نصٌّ رقميٌّ ASCII وإلا 0.
create or replace function app_private.m_exp_amt(j jsonb)
returns float8 language sql immutable parallel safe
as $$
  select case jsonb_typeof(j)
           when 'number' then (j #>> '{}')::float8
           when 'string' then case when app_private.m_ws(j #>> '{}') ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$'
                                   then app_private.m_ws(j #>> '{}')::float8 else 0 end
           else 0 end
$$;

create or replace function app_private.m_next_month(m text)
returns text language sql immutable parallel safe
as $$ select case when substr(m, 6, 2) = '12'
                  then lpad((substr(m, 1, 4)::int + 1)::text, 4, '0') || '-01'
                  else substr(m, 1, 4) || '-' || lpad((substr(m, 6, 2)::int + 1)::text, 2, '0') end $$;

-- ───────────────────────── النواة: حسابُ كلِّ الصفوف لشهر ─────────────────────────
-- (p_tenant صريحٌ ⇒ لا تُمنح لأحد؛ تُستدعى من الدالة العامة فقط.)
-- تُرجع صفَّ '*' وصفوفَ 'c:<اسم>' كلَّها (تصفيةُ العضو في الدالة العامة).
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

  -- مصروفات الشهر: SUM(amount) (حقلٌ REAL) ثم toCents.
  select app_private.m_c(coalesce(sum(app_private.m_exp_amt(s.payload -> 'amount')), 0))
    into v_exp
    from public.sync_rows s
   where s.user_id = p_tenant and s.entity = 'expenses' and not s._deleted
     and (s.payload ->> 'date') >= (p_month || '-01') collate "C"
     and (s.payload ->> 'date') <  v_next01 collate "C";

  -- yr/analyses = analysesRevenue: isAnalysis (true/1/'1'/'true' فقط) ويومُ الدخل incomeDate وإلا date.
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
  rr as (       -- صفوفُ سجلات الشهر (حسب date) مع تصنيفها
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
           -- A = monthRecs · B = دفعاتُ ديونٍ عادية · C = دفعاتُ ديون تركيبات · D = تحاليل (خزينة) · E = yearTotals.yrRecs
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
  -- مجموعاتُ التجميع: '*' = كلُّ الصفوف · 'c:<اسم>' = صفوفُ العيادة (مطابقةٌ نصيةٌ صارمة).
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
      -- prosDocEarnings (month_stats): double fold
      coalesce(sum(f.pddoc_f) filter (where f.fc and f.cash), 0) as pd_doc_cash_f,
      coalesce(sum(f.pddoc_f) filter (where f.fc and not f.cash), 0) as pd_doc_xfer_f,
      -- monthData (archive): double folds
      coalesce(sum(f.amt_f) filter (where f.fa and f.cash), 0) as a_cash_f,
      coalesce(sum(f.amt_f) filter (where f.fb and f.cash), 0) as b_cash_f,
      coalesce(sum(f.amt_f) filter (where f.fa and not f.cash), 0) as a_xfer_f,
      coalesce(sum(f.amt_f) filter (where f.fb and not f.cash), 0) as b_xfer_f,
      coalesce(sum(f.amt_f) filter (where f.fc), 0) as pd_amt_f,
      coalesce(sum(f.amt_c) filter (where f.fb and f.cash), 0) as b_cash_c,
      coalesce(sum(f.amt_c) filter (where f.fb and not f.cash), 0) as b_xfer_c,
      count(*) filter (where f.fb) as b_count,
      count(*) filter (where f.fc) as c_count,
      -- yearTotals (بلا استثناء «مراجعة»)
      coalesce(sum(f.amt_c) filter (where f.fe and f.cash), 0) as e_cash_c,
      coalesce(sum(f.amt_c) filter (where f.fe and not f.cash), 0) as e_xfer_c,
      -- تحاليل الخزينة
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
      -- docRecords = (Σ حصص الصفوف بالقروش / 100).round() — النصفُ بعيداً عن الصفر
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

-- ───────────────────────── الدالة العامة ─────────────────────────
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
    return;                                    -- مسحوب/بلا جلسة
  end if;
  v_clinics := app_private.my_clinics();       -- NULL = كل شيء؛ مصفوفة = عيادات العضو
  v_pct := p_doctor_pct::float8;

  -- uses_fallback (computeLive): (1) بنيوياً: سجلٌّ/تركيبةٌ بلا لقطةِ نسبةٍ منتهية — يشمل صفوفَ
  -- التحاليل بـincomeDate في الشهر وتاريخُها خارجَه (readRows) (2) وإلا مسبارُ النسبتين 0 و100:
  -- اختلافُ الناتج = اعتماد.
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

-- ───────────────────────── الصلاحيات ─────────────────────────
revoke all on function public.compute_money_month(text, numeric) from public, anon;
grant execute on function public.compute_money_month(text, numeric) to authenticated;

reset lock_timeout;
