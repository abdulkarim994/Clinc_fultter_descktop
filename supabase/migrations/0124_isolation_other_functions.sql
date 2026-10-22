-- ============================================================================
--  0124 — عزل العيادات: بقيةُ الدوالّ التي تقرأ/تكتب sync_rows
--  ⚠️ مسودّة — **غير مطبَّقة**. تُطبَّق بعد 0120–0123.
-- ============================================================================
--
--  • INVOKER: auth.uid() ⇒ (select app_private.my_tenant()) — الفلترةُ بالعيادة تتولّاها
--    RLS (0122). الاستدعاءُ داخل (select …) يُثبَّت كـ InitPlan فيبقى تقليمُ الأقسام.
--  • DEFINER (تتجاوز RLS): المستأجر + فلتر app_private.can_see_row صريح
--    (أو v_my IS NULL للمالك/الإدارة ⇒ لا كلفة ولا فرق).
--  • التواقيعُ/الإرجاعُ/القيمُ الافتراضيةُ/search_path كما هي حرفياً (طابِق بالـlint في CHANGES.md).
--  • create or replace يحفظ ACL الحيّ — لا منحَ جديداً على دوالَّ قائمة.
--
--  ملاحظةُ ترتيب: هذا الملفُّ **يحلّ محلَّ** نسخ الفرع في 0110 (search_patients_v2) و
--  0111 (search_patients_paged) و0112 (search_debts) و0113 (fetch_entity_range) و0115
--  (fetch_entity_month) — «الأخيرُ يفوز». لم تُعدَّل ملفاتُ 0110–0115 نفسُها.
-- ============================================================================

-- ── find_duplicate_phones (INVOKER) ───────────────────────────────────────
CREATE OR REPLACE FUNCTION public.find_duplicate_phones()
 RETURNS TABLE(phone_norm text, patient_ids text[])
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select norm_phone(payload->>'phone'), array_agg(distinct id)
  from sync_rows
  where user_id = (select app_private.my_tenant()) and entity = 'patients' and _deleted = false
    and nullif(norm_phone(payload->>'phone'), '') is not null
  group by 1 having count(distinct id) > 1
$function$;

-- ── get_monthly_summary (INVOKER) ─────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_monthly_summary(p_month text, p_doctor_pct integer DEFAULT 50)
 RETURNS TABLE(count_recs bigint, cash numeric, total numeric, xfer numeric, doctor numeric, clinic numeric)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with rec as (
    select (r.payload->>'amount')::numeric as amount,
           r.payload->>'payment' as payment,
           flag_int(r.payload->'isDebt') as isDebt,
           flag_int(r.payload->'isPros') as isPros,
           flag_int(r.payload->'isDebtPayment') as isDebtPayment,
           r.payload->>'debtId' as debtId,
           case when d.payload->>'type' = 'prosthetic' then 1 else 0 end as isProsDebtPay
    from sync_rows r
    left join sync_rows d
      on d.user_id = r.user_id and d.entity = 'debts'
     and d.id = r.payload->>'debtId' and d._deleted = false
    where r.user_id = (select app_private.my_tenant()) and r.entity = 'records' and r._deleted = false
      and (r.payload->>'date') like p_month || '%'),
  inc as (
    select * from rec where isProsDebtPay = 0 and
      ((isDebt = 0 and isPros = 0 and isDebtPayment = 0 and coalesce(payment, '') <> 'دين')
       or isDebtPayment = 1)),
  agg as (
    select sum(case when isDebtPayment = 0 then 1 else 0 end)::bigint as count_recs,
           round(coalesce(sum(case when payment in ('كاش','نقد','نقدي') then amount else 0 end), 0), 2) as cash,
           round(coalesce(sum(amount), 0), 2) as total
    from inc)
  select count_recs,
         cash,
         total,
         round(total - cash, 2) as xfer,
         round(total * p_doctor_pct / 100.0) as doctor,
         round(total - round(total * p_doctor_pct / 100.0), 2) as clinic
  from agg
$function$;

-- ── hot_window_watermark (INVOKER) ────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.hot_window_watermark()
 RETURNS bigint
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select coalesce(max(txid), 0)
    from public.sync_rows
   where user_id = (select app_private.my_tenant())
$function$;

-- ── list_active_patients (INVOKER) ────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.list_active_patients(p_months integer DEFAULT 6, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 200)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with cfg as (
    select
      least(greatest(coalesce(p_months, 6), 1), 36) as months,
      least(greatest(coalesce(p_limit, 200), 1), 500) as lim
  ),
  cut as (
    select to_char(current_date - make_interval(months => (select months from cfg)),
                   'YYYY-MM-DD') as cutoff,
           (select lim from cfg) as lim
  ),
  -- المفاتيح النشطة: patient_id من سجلات/تركيبات حديثة، والاسم احتياطاً.
  active_keys as (
    select distinct nullif(trim(s.payload->>'patient_id'), '') as key,
                    nullif(trim(s.payload->>'patient_name'), '') as nm
      from public.sync_rows s, cut
     where s.user_id = (select app_private.my_tenant())
       and s.entity in ('records', 'prosthetics')
       and s._deleted = false
       and (s.payload->>'date') >= cut.cutoff
  )
  select p.* from public.sync_rows p
   where p.user_id = (select app_private.my_tenant())
     and p.entity = 'patients'
     and p._deleted = false
     and (p_after_id is null or p.id > p_after_id)
     and (
       p.id in (select key from active_keys where key is not null)
       or nullif(trim(p.payload->>'name'), '') in
          (select nm from active_keys where nm is not null)
     )
   order by p.id
   limit (select lim from cut);
$function$;

-- ── month_fingerprints (INVOKER) ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.month_fingerprints(p_from text, p_to text)
 RETURNS TABLE(month text, row_count bigint, max_txid bigint, amount_hash text)
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with months as (
    select to_char(d, 'YYYY-MM') as m
      from generate_series(
        (p_from || '-01')::date,
        (p_to || '-01')::date,
        interval '1 month'
      ) d
  ),
  financial_rows as (
    select
      substring(s.payload->>'date', 1, 7) as m,
      s.entity,
      s.id,
      s.txid,
      s._deleted
      from public.sync_rows s
     where s.user_id = (select app_private.my_tenant())
       and s.entity in ('records', 'prosthetics', 'debts', 'expenses', 'xrays')
       and s.payload->>'date' is not null
       and length(s.payload->>'date') >= 7
  )
  select
    m.m as month,
    count(fr.*)::bigint as row_count,
    coalesce(max(fr.txid), 0)::bigint as max_txid,
    md5(coalesce(
      string_agg(
        fr.entity || ':' || fr.id || ':' || fr.txid::text,
        ',' order by fr.entity, fr.id
      ),
      ''
    )) as amount_hash
    from months m
    left join financial_rows fr on fr.m = m.m
   group by m.m
   order by m.m
$function$;

-- ── pull_hot_window (INVOKER) ─────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.pull_hot_window(p_months integer DEFAULT 6, p_after_entity text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 500)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with cfg as (
    select
      least(greatest(coalesce(p_months, 6), 3), 24) as months,
      least(greatest(coalesce(p_limit, 500), 1), 1000) as lim
  ),
  cut as (
    select to_char(current_date - make_interval(months => (select months from cfg)),
                   'YYYY-MM-DD') as cutoff,
           to_char(current_date - interval '30 days', 'YYYY-MM-DD') as appt_cutoff,
           (select lim from cfg) as lim
  ),
  -- المرضى النشطون: من له سجل/تركيبة بتاريخ >= cutoff
  active_patients as (
    select distinct s.*
      from public.sync_rows s, cut
     where s.user_id = (select app_private.my_tenant())
       and s.entity = 'patients'
       and s._deleted = false
       and (
         exists (
           select 1 from public.sync_rows r, cut c2
            where r.user_id = (select app_private.my_tenant())
              and r.entity in ('records', 'prosthetics')
              and r._deleted = false
              and (r.payload->>'date') >= (select cutoff from cut)
              and (
                nullif(trim(r.payload->>'patient_id'), '') = s.id
                or nullif(trim(r.payload->>'patient_name'), '') = (s.payload->>'name')
              )
         )
       )
  ),
  -- الكيانات المرجعية كاملة (ليست مؤرخة)
  ref_entities as (
    select s.*
      from public.sync_rows s
     where s.user_id = (select app_private.my_tenant())
       and s.entity in ('settings', 'doctors', 'clinics', 'templates', 'prices')
       and s._deleted = false
  ),
  -- السجلات المؤرخة داخل النافذة
  dated_rows as (
    select s.*
      from public.sync_rows s, cut
     where s.user_id = (select app_private.my_tenant())
       and s.entity in ('records', 'prosthetics', 'xrays', 'expenses')
       and s._deleted = false
       and (s.payload->>'date') >= (select cutoff from cut)
  ),
  -- المواعيد: من قبل 30 يوماً فصاعداً
  appointments as (
    select s.*
      from public.sync_rows s, cut
     where s.user_id = (select app_private.my_tenant())
       and s.entity = 'appointments'
       and s._deleted = false
       and (s.payload->>'date') >= (select appt_cutoff from cut)
  ),
  -- الديون المفتوحة مهما كان عمرها
  open_debts as (
    select s.*
      from public.sync_rows s
     where s.user_id = (select app_private.my_tenant())
       and s.entity = 'debts'
       and s._deleted = false
       and coalesce(s.payload->>'status', '') <> 'paid'
  ),
  -- آباء الديون: المرضى والسجلات المرتبطة
  debt_parents as (
    select s.*
      from public.sync_rows s
     where s.user_id = (select app_private.my_tenant())
       and s._deleted = false
       and (
         -- المريض صاحب الدين
         (s.entity = 'patients' and s.id in (
           select distinct nullif(trim(d.payload->>'patient_id'), '')
             from open_debts d
            where nullif(trim(d.payload->>'patient_id'), '') is not null
         ))
         or
         -- السجل أو التركيبة المرتبطة بالدين
         (s.entity in ('records', 'prosthetics') and s.id in (
           select distinct nullif(trim(d.payload->>'record_id'), '')
             from open_debts d
            where nullif(trim(d.payload->>'record_id'), '') is not null
         ))
       )
  ),
  -- الاتحاد الكلي
  all_rows as (
    select * from ref_entities
    union
    select * from active_patients
    union
    select * from dated_rows
    union
    select * from appointments
    union
    select * from open_debts
    union
    select * from debt_parents
  )
  select all_rows.*
    from all_rows, cut
   where (p_after_entity is null or p_after_id is null
          or (all_rows.entity, all_rows.id) > (p_after_entity, p_after_id))
   order by all_rows.entity, all_rows.id
   limit (select lim from cut)
$function$;

-- ── pull_tail (INVOKER) ───────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.pull_tail(p_count integer)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from public.sync_rows
   where user_id = (select app_private.my_tenant())
   order by txid desc, server_seq desc
   limit least(greatest(coalesce(p_count, 1000), 1), 2000)
$function$;

-- ── fetch_patient_history(text,integer) (INVOKER) ─────────────────────────
CREATE OR REPLACE FUNCTION public.fetch_patient_history(p_patient_id text, p_limit integer DEFAULT 5000)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from sync_rows
  where user_id = (select app_private.my_tenant()) and _deleted = false
    and entity in ('records', 'prosthetics', 'debts', 'appointments', 'xrays')
    and payload->>'patient_id' = p_patient_id
  order by (payload->>'date') limit least(coalesce(p_limit, 5000), 50000)
$function$;

-- ── fetch_patient_history(text,text) (INVOKER) ────────────────────────────
CREATE OR REPLACE FUNCTION public.fetch_patient_history(p_key text, p_name text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with k as (
    select nullif(trim(coalesce(p_key, '')), '') as key,
           nullif(trim(coalesce(p_name, '')), '') as nm
  )
  select s.* from public.sync_rows s, k
   where (k.key is not null or k.nm is not null)
     and s.user_id = (select app_private.my_tenant())
     and s.entity in ('patients', 'records', 'prosthetics', 'debts',
                      'appointments', 'xrays', 'queue_patients')
     and ((s.entity = 'patients'
           and (s.id = k.key or nullif(trim(s.payload->>'name'), '') = k.nm))
          or (s.entity <> 'patients'
           and (nullif(trim(s.payload->>'patient_id'), '') = k.key
                or nullif(trim(s.payload->>'patient_name'), '') = k.nm)))
   order by s.txid desc
   limit 2000
$function$;

-- ── search_patients_by_file_code (INVOKER) ────────────────────────────────
CREATE OR REPLACE FUNCTION public.search_patients_by_file_code(p_code text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from public.sync_rows
   where user_id = (select app_private.my_tenant())
     and entity = 'patients'
     and _deleted = false
     -- مطابقةٌ تامّةٌ بعد تطبيعِ الحالة: العميلُ يطبّع الرقمَ (أرقامٌ عربيةٌ
     -- وشرطاتٌ وبادئةُ QR) ويرسله بأحرفٍ كبيرة، ويبقى `upper` هنا حرزاً
     -- من صفٍّ قديمٍ كُتب بأحرفٍ صغيرةٍ قبل التطبيع.
     and upper(nullif(trim(payload->>'file_code'), '')) = upper(nullif(trim(p_code), ''))
   limit 50
$function$;

-- ── search_patients_by_name (INVOKER) ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public.search_patients_by_name(p_q text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  with q as (
    select nullif(trim(coalesce(p_q, '')), '') as needle
  )
  select s.* from public.sync_rows s, q
   where q.needle is not null
     and s.user_id = (select app_private.my_tenant())
     and s.entity = 'patients'
     and s._deleted = false
     and s.payload->>'name' ilike '%' ||
         replace(replace(replace(q.needle, '\', '\\'), '%', '\%'), '_', '\_') ||
         '%' escape '\'
   order by s.txid desc
   limit 50
$function$;

-- ── search_patients_by_phone (INVOKER) ────────────────────────────────────
CREATE OR REPLACE FUNCTION public.search_patients_by_phone(p_phone text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from sync_rows
  where user_id = (select app_private.my_tenant()) and entity = 'patients' and _deleted = false
    and norm_phone(payload->>'phone') = nullif(norm_phone(p_phone), '')
$function$;

-- ── search_patients_paged (من 0111) (INVOKER) ─────────────────────────────
create or replace function public.search_patients_paged(
  p_q text,
  p_kind text,
  p_after_id text default null,
  p_limit integer default 25
)
returns setof public.sync_rows
language sql
stable
security invoker
set search_path = public, extensions, pg_temp
as $function$
  with q as (
    select
      public.norm_name(p_q)                    as nq,
      nullif(public.norm_phone(p_q), '')       as dq,
      upper(btrim(coalesce(p_q, '')))          as cq
  ),
  qq as (
    select
      nq, dq, cq,
      replace(replace(replace(nq, '\', '\\'), '%', '\%'), '_', '\_') as nq_esc,
      replace(replace(replace(cq, '\', '\\'), '%', '\%'), '_', '\_') as cq_esc
    from q
  )
  select s.*
  from public.sync_rows s, qq
  where s.user_id = (select app_private.my_tenant())
    and s.entity = 'patients'
    and s._deleted = false
    and (p_after_id is null or s.id > p_after_id)
    and (
      (p_kind = 'phone'
         and qq.dq is not null
         and public.norm_phone(s.payload->>'phone') = qq.dq)
      or
      (p_kind = 'file'
         and qq.cq <> ''
         and upper(coalesce(s.payload->>'file_code', ''))
             like qq.cq_esc || '%' escape '\')
      or
      (p_kind = 'name'
         and qq.nq <> ''
         and public.norm_name(s.payload->>'name')
             like '%' || qq.nq_esc || '%' escape '\')
    )
  order by s.id
  limit greatest(1, least(coalesce(p_limit, 25), 50));
$function$;

revoke all on function public.search_patients_paged(text, text, text, integer)
  from public, anon;
grant execute on function public.search_patients_paged(text, text, text, integer)
  to authenticated;

-- ── fetch_entity_range (من 0113) (INVOKER) ────────────────────────────────
create or replace function public.fetch_entity_range(
  p_entity text,
  p_from text,
  p_to text,
  p_after_date text default null,
  p_after_id text default null,
  p_limit integer default 1000
)
returns setof public.sync_rows
language sql
stable
security invoker
set search_path = public
as $$
  select *
  from public.sync_rows
  where user_id = (select app_private.my_tenant())
    and entity = p_entity
    and p_entity in ('records', 'prosthetics', 'expenses', 'debts', 'appointments')
    and coalesce(payload->>'date', '') <> ''
    and (payload->>'date') >= coalesce(p_from, '')
    and (payload->>'date') <= coalesce(p_to, '9999-12-31')
    and (
      p_after_date is null
      or (payload->>'date', id) > (p_after_date, coalesce(p_after_id, ''))
    )
  order by (payload->>'date'), id
  limit greatest(1, least(coalesce(p_limit, 1000), 2000));
$$;

revoke all on function public.fetch_entity_range(text, text, text, text, text, integer)
  from public, anon;
grant execute on function public.fetch_entity_range(text, text, text, text, text, integer)
  to authenticated;

-- ── fetch_entity_month (من 0115) (INVOKER) ────────────────────────────────
--  create or replace function public.fetch_entity_month(p_entity text, p_month text, p_limit integer default 5000)
--     returns setof sync_rows language sql stable
--     set search_path to 'public', 'extensions', 'pg_temp'
--    as $f$ select * from sync_rows where user_id = (select app_private.my_tenant()) and entity = p_entity
--      and _deleted = false and (payload->>'date') like p_month || '%'
--      order by (payload->>'date') limit least(coalesce(p_limit, 5000), 20000) $f$;
--  (والمنحُ القديم لـ public/anon لا يُعاد — كان ثغرةَ سطحٍ لا ميزة.)
-- ============================================================================

create or replace function public.fetch_entity_month(
  p_entity text,
  p_month  text,
  p_limit  integer default 5000
)
returns setof public.sync_rows
language plpgsql
stable
security invoker
set search_path = public
as $function$
declare
  v_lim integer := least(coalesce(p_limit, 5000), 20000);
  v_hi  text;
begin
  if p_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
     and left(p_month, 4) <> '0000'
     and p_month <> '9999-12' then
    -- الشهر التالي بصيغة YYYY-MM (2026-12 ⇒ 2027-01).
    v_hi := to_char(to_date(p_month || '-01', 'YYYY-MM-DD') + interval '1 month',
                    'YYYY-MM');

    return query
      select s.*
        from public.sync_rows s
       where s.user_id = (select app_private.my_tenant())
         and s.entity = p_entity
         and s._deleted = false
         and (s.payload ->> 'date') >= p_month       -- نطاقٌ فهرسيّ (0114)
         and (s.payload ->> 'date') <  v_hi
         and (s.payload ->> 'date') like p_month || '%'  -- إعادةُ فحصٍ: الدلالة القديمة حرفياً
       order by (s.payload ->> 'date'), s.id
       limit v_lim;
  else
    -- صيغةٌ غير YYYY-MM ⇒ السلوكُ القديم حرفياً (LIKE وحده).
    return query
      select s.*
        from public.sync_rows s
       where s.user_id = (select app_private.my_tenant())
         and s.entity = p_entity
         and s._deleted = false
         and (s.payload ->> 'date') like p_month || '%'
       order by (s.payload ->> 'date'), s.id
       limit v_lim;
  end if;
end;
$function$;

comment on function public.fetch_entity_month(text, text, integer) is
  'P9/0115 — rows of (entity, month YYYY-MM), live only. Range [month, next month) '
  'served by idx_sync_rows_user_entity_date, LIKE kept as exact recheck; '
  'non YYYY-MM input falls back to the legacy LIKE path. INVOKER, (select app_private.my_tenant()).';

revoke all on function public.fetch_entity_month(text, text, integer) from public;
revoke all on function public.fetch_entity_month(text, text, integer) from anon;
grant execute on function public.fetch_entity_month(text, text, integer) to authenticated;

-- ── search_patients_v2 (من 0110) (INVOKER) ────────────────────────────────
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
      -- «رقمٌ» = أرقامٌ (لاتينية/عربية/فارسية) وفواصلُ الهاتف فقط.
      (btrim(coalesce(p_q, '')) ~ '^[0-9٠-٩۰-۹ +()./-]+$')  as digits_shape
  ),
  qq as (
    select
      nq, dq, cq, qlen,
      -- تهريبُ محارف LIKE: \ أوّلاً ثم % ثم _ (لا حقنَ نمطٍ من العميل).
      replace(replace(replace(nq, '\', '\\'), '%', '\%'), '_', '\_') as nq_esc,
      replace(replace(replace(dq, '\', '\\'), '%', '\%'), '_', '\_') as dq_esc,
      replace(replace(replace(cq, '\', '\\'), '%', '\%'), '_', '\_') as cq_esc,
      (digits_shape and char_length(dq) >= 3)                         as is_phone
    from q
  ),
  -- الدلاء 0..2: احتواءُ الاسم المطبَّع · احتواءُ أرقام الهاتف (استعلامٌ رقميّ)
  -- · بادئةُ رقم الملف. بلا سقفٍ هنا عمداً: سقفٌ بلا ترتيبٍ يكسر ثباتَ الـkeyset.
  -- (المجموعةُ محصورةٌ بمرضى المستخدم الواحد، والفرزُ top-N بحدّ 21.)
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
  -- الدلو 3: «مشابه» — trigram ≥ 0.3، مستبعَداً منه كلُّ ما في الدلاء السابقة،
  -- بسقف 200 مرتّبٍ (تشابهٌ تنازلياً ثم المعرّف) ⇒ مجموعةٌ حتميّة.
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

comment on function public.search_patients_v2(text, integer, text, text, integer) is
  'البحث الموحّد (قرار المالك 2026-10-22): دلاء تامّ/بادئة/احتواء/مشابه، '
  'keyset (bucket, sort_key, id) بترتيب C، صفوفٌ نحيفةٌ للعرض فقط. '
  'INVOKER فوق sync_rows بفلتر (select app_private.my_tenant()). قراءةٌ فقط.';

revoke all on function public.search_patients_v2(text, integer, text, text, integer)
  from public, anon;
grant execute on function public.search_patients_v2(text, integer, text, text, integer)
  to authenticated;

-- ── search_debts (من 0112) (INVOKER) ──────────────────────────────────────
create or replace function public.search_debts(
  p_q          text    default null,
  p_from       text    default null,
  p_to         text    default null,
  p_status     text    default null,
  p_clinic     text    default null,
  p_after_date text    default null,
  p_after_id   text    default null,
  p_limit      integer default 20
)
returns table (
  id           text,
  patient_name text,
  patient_id   text,
  file_code    text,
  clinic_id    text,
  date         text,
  total_amount numeric,
  paid_amount  numeric,
  remaining    numeric,
  status       text,
  type         text
)
language sql
stable
security invoker
set search_path = public, pg_temp
as $$
  with args as (
    select
      nullif(public.norm_name(coalesce(p_q, '')), '') as nq,
      case when p_from ~ '^\d{4}-\d{2}-\d{2}$' then p_from end as d_from,
      case when p_to   ~ '^\d{4}-\d{2}-\d{2}$' then p_to   end as d_to,
      nullif(lower(btrim(coalesce(p_status, ''))), '') as st,
      nullif(btrim(coalesce(p_clinic, '')), '') as cl,
      nullif(btrim(coalesce(p_after_id, '')), '') as a_id,
      coalesce(p_after_date, '') as a_date,
      greatest(1, least(coalesce(p_limit, 20), 50)) as lim
  ),
  base as (
    select
      r.id,
      coalesce(r.payload->>'name', r.payload->>'patient_name', '') as nm,
      coalesce(r.payload->>'patient_id', '') as pid,
      coalesce(nullif(btrim(r.clinic_id::text), ''),
               btrim(coalesce(r.payload->>'clinic', ''))) as cl,
      left(btrim(coalesce(r.payload->>'date', '')), 10) as d,
      public.debt_safe_num(coalesce(r.payload->>'totalAmount',
                                    r.payload->>'total_amount',
                                    r.payload->>'total')) as tot,
      public.debt_safe_num(coalesce(r.payload->>'paidAmount',
                                    r.payload->>'paid_amount')) as pd,
      r.payload ? 'remaining' as has_rem,
      public.debt_safe_num(r.payload->>'remaining') as rem_raw,
      btrim(coalesce(r.payload->>'status', '')) as st_raw,
      coalesce(r.payload->>'type', '') as typ
    from public.sync_rows r, args a
    where r.user_id = (select app_private.my_tenant())
      and r.entity = 'debts'
      and r._deleted = false
      and (a.nq is null
           or public.norm_name(coalesce(r.payload->>'name',
                                        r.payload->>'patient_name', ''))
              like '%' || replace(replace(replace(a.nq, '\', '\\'),
                                          '%', '\%'), '_', '\_') || '%'
              escape '\')
  ),
  shaped as (
    select
      b.*,
      case when b.has_rem then b.rem_raw else greatest(b.tot - b.pd, 0) end as rem,
      case
        when b.st_raw in ('unpaid', 'partial', 'paid') then b.st_raw
        when b.tot > 0
             and (case when b.has_rem then b.rem_raw
                       else greatest(b.tot - b.pd, 0) end) <= 0.01 then 'paid'
        when b.pd > 0.01 then 'partial'
        else 'unpaid'
      end as st_eff
    from base b
  )
  select
    s.id,
    s.nm as patient_name,
    s.pid as patient_id,
    fc.file_code,
    s.cl as clinic_id,
    s.d as date,
    s.tot as total_amount,
    s.pd as paid_amount,
    s.rem as remaining,
    s.st_eff as status,
    s.typ as type
  from shaped s
  cross join args a
  left join lateral (
    select nullif(btrim(p.payload->>'file_code'), '') as file_code
    from public.sync_rows p
    where p.user_id = (select app_private.my_tenant())
      and p.entity = 'patients'
      and p._deleted = false
      and (p.id = s.pid
           or btrim(coalesce(p.payload->>'name', '')) = btrim(s.nm))
    order by (p.id = s.pid) desc, p.id
    limit 1
  ) fc on true
  where (a.d_from is null or (s.d <> '' and s.d >= a.d_from))
    and (a.d_to   is null or (s.d <> '' and s.d <= a.d_to))
    and (a.cl is null or s.cl = a.cl)
    and (a.st is null
         or (a.st = 'open' and s.st_eff <> 'paid')
         or (a.st <> 'open' and s.st_eff = a.st))
    and (a.a_id is null
         or s.d < a.a_date
         or (s.d = a.a_date and s.id > a.a_id))
  order by s.d desc, s.id asc
  limit (select lim from args);
$$;

revoke all on function public.search_debts(text, text, text, text, text, text, text, integer)
  from public, anon;
grant execute on function public.search_debts(text, text, text, text, text, text, text, integer)
  to authenticated;

-- ── account_config_probe (DEFINER + can_see_row) ──────────────────────────
CREATE OR REPLACE FUNCTION public.account_config_probe()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid     uuid := (select app_private.my_tenant());   -- P10: المستأجر
  v_my      text[] := (select app_private.my_clinics()); -- NULL = كلُّ العيادات
  v_name    text;
  v_clinics jsonb;
  v_step    text;
  v_rows    int := 0;
  v_ok      boolean;
begin
  if v_uid is null then
    if (select auth.uid()) is null then
      raise exception 'not authenticated' using errcode = '28000';
    end if;
    raise exception 'membership_revoked' using errcode = '42501';
  end if;

  -- اسم المركز: صفُّ الورقة المستقل أولاً (مصدرُ الحقيقة بعد v30)، ثم
  -- الكتلة القديمة تراجعاً لحسابٍ لم يُكتب منه شيءٌ بعد الترقية.
  select coalesce(
      (select nullif(btrim(s.payload->'value'->>'v'), '')
         from public.sync_rows s
        where s.user_id = v_uid and s.entity = 'settings'
          and s.id = 'cfg:s:centerName'
          and coalesce(s._deleted, false) = false
          and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))),
      (select nullif(btrim(s.payload->'value'->>'centerName'), '')
         from public.sync_rows s
        where s.user_id = v_uid and s.entity = 'settings'
          and s.id = 'app.config'
          and coalesce(s._deleted, false) = false
          and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))))
    into v_name;

  v_clinics := coalesce(public.clinic_names(v_uid), '[]'::jsonb);

  select nullif(btrim(s.payload->'value'->>'v'), '')
    into v_step
    from public.sync_rows s
   where s.user_id = v_uid and s.entity = 'settings'
     and s.id = 'cfg:s:setupStep'
     and coalesce(s._deleted, false) = false
     and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload));
  if v_step is null then
    -- تراجعٌ للكتلة القديمة (حسابٌ كُتب قبل v30).
    select nullif(btrim(s.payload->'value'->>'setupStep'), '')
      into v_step
      from public.sync_rows s
     where s.user_id = v_uid and s.entity = 'settings'
       and s.id = 'app.config'
       and coalesce(s._deleted, false) = false
       and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload));
  end if;

  select count(*) into v_rows
    from public.sync_rows s
   where s.user_id = v_uid and s.entity = 'settings'
     and coalesce(s._deleted, false) = false
     and (v_my is null or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload));

  v_ok := v_name is not null
      and v_name <> 'DENTSHINE'
      and v_name <> 'طب الأسنان الرقمي'
      and jsonb_array_length(v_clinics) > 0
      -- معالجٌ انقطع (خطوة 1 أو 2) ⇒ ليس مهيَّأً: يُستأنف لا يُتجاوز.
      and (v_step is null or coalesce((v_step)::numeric, 0) >= 3);

  return jsonb_build_object(
    'configured',    v_ok,
    'center_name',   coalesce(v_name, ''),
    'clinics',       v_clinics,
    'clinic_count',  jsonb_array_length(v_clinics),
    'setup_step',    v_step,
    -- عددُ صفوف الإعدادات: تشخيصٌ يميّز «حسابٌ فارغ تماماً» من «حسابٌ فيه
    -- إعداداتٌ لكن معالجه لم يُختم» — الأول جديدٌ حقاً والثاني يُستأنف.
    'settings_rows', v_rows,
    'server_time',   to_char(now() at time zone 'utc',
                             'YYYY-MM-DD"T"HH24:MI:SS"Z"')
  );
exception
  when invalid_text_representation then
    -- setupStep بقيمةٍ غير رقمية (بيانٌ تالف): نعامله كغائب لا كمانعٍ للدخول.
    return jsonb_build_object(
      'configured',   v_name is not null
                        and v_name <> 'DENTSHINE'
                        and v_name <> 'طب الأسنان الرقمي'
                        and jsonb_array_length(v_clinics) > 0,
      'center_name',  coalesce(v_name, ''),
      'clinics',      v_clinics,
      'clinic_count', jsonb_array_length(v_clinics),
      'setup_step',   null,
      'settings_rows', v_rows
    );
end;
$function$;

-- ── archive_rows (DEFINER + can_see_row) ──────────────────────────────────
CREATE OR REPLACE FUNCTION public.archive_rows(p_items jsonb, p_min_age_days integer DEFAULT 90, p_caller_txid bigint DEFAULT NULL::bigint, p_abandon_days integer DEFAULT 180)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := app_private.my_tenant(); v_my text[] := app_private.my_clinics(); v_cut timestamptz; v_guard bigint;
  v_n integer := 0; v_ents jsonb; v_max bigint;
BEGIN
  IF v_uid IS NULL THEN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'auth required'; END IF;
    RAISE EXCEPTION 'membership_revoked' USING ERRCODE = '42501';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
     OR jsonb_array_length(p_items) = 0 THEN RETURN 0; END IF;
  IF jsonb_array_length(p_items) > 10000 THEN
    RAISE EXCEPTION 'too many items (max 10000)'; END IF;

  v_cut := now() - make_interval(days => GREATEST(coalesce(p_min_age_days, 90), 90));

  SELECT min(cursor_txid) INTO v_guard FROM (
    SELECT cursor_txid FROM public.device_sync_state
    WHERE user_id = v_uid
      AND last_seen_at > now() - make_interval(days => GREATEST(coalesce(p_abandon_days, 180), 30))
    UNION ALL
    SELECT coalesce(p_caller_txid, 0) WHERE p_caller_txid IS NOT NULL
  ) g;
  -- م224 — فشلٌ مغلق: غيابُ كلِّ مؤشر (لا جهازَ نشطاً ولا مؤشرَ
  -- متصل) كان يعطي الحارسَ أقصى قيمة فيُحذف كلُّ مؤهّل — ورأسُ
  -- cold_archive.dart ينصّ على «فشلٍ مغلقٍ في كل خطوة». صار صفراً:
  -- لا أرشفةَ إطلاقاً حتى يُعرَف تقدّمُ جهازٍ واحدٍ على الأقل.
  IF v_guard IS NULL THEN v_guard := 0; END IF;

  WITH req AS (
    SELECT DISTINCT it->>'entity' AS entity, it->>'id' AS id
    FROM jsonb_array_elements(p_items) it
    WHERE it->>'entity' IN ('records', 'appointments', 'xrays')
      AND coalesce(it->>'id', '') <> ''
  ),
  del AS (
    DELETE FROM public.sync_rows s USING req r
    WHERE s.user_id = v_uid AND s.entity = r.entity AND s.id = r.id
      AND s.updated_at < v_cut AND s.txid < v_guard
      AND (v_my IS NULL OR app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
    RETURNING s.entity, s.txid
  )
  SELECT coalesce(sum(cnt), 0)::int, jsonb_object_agg(entity, cnt), max(mx)
    INTO v_n, v_ents, v_max
    FROM (SELECT entity, count(*) AS cnt, max(txid) AS mx FROM del GROUP BY entity) x;

  v_n := coalesce(v_n, 0);
  IF v_n > 0 THEN
    INSERT INTO public.archive_log(user_id, n_rows, entities) VALUES (v_uid, v_n, v_ents);
    INSERT INTO public.archive_horizon(user_id, max_archived_txid, updated_at)
    VALUES (v_uid, coalesce(v_max, 0), now())
    ON CONFLICT (user_id) DO UPDATE
      SET max_archived_txid = GREATEST(public.archive_horizon.max_archived_txid, EXCLUDED.max_archived_txid),
          updated_at = now();
  END IF;
  RETURN v_n;
END $function$;

-- ── purge_expired (DEFINER + can_see_row) ─────────────────────────────────
CREATE OR REPLACE FUNCTION public.purge_expired(p_retain_days integer DEFAULT 7, p_abandon_days integer DEFAULT 180)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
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

  -- أدنى مؤشّر بين الأجهزة النشطة وحدها.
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
     -- الحارس: يُطبَّق فقط حين يوجد جهاز نشط مسجَّل.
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

-- ── purge_rows (DEFINER + can_see_row) — الجسمُ أُعيد تنسيقُه فقط (المنطقُ نفسُه) ───
create or replace function public.purge_rows(p_ops jsonb, p_retain_days integer DEFAULT 7)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_tenant uuid   := app_private.my_tenant();
  v_my     text[] := app_private.my_clinics();
  v_cut    timestamptz := now() - make_interval(days => greatest(coalesce(p_retain_days, 7), 7));  -- B-08 (م366): أرضيةٌ سبعةُ أيام (كانت 0 ⇒ حذفُ شواهدَ يحتاجها جهازٌ متأخّر)
  v_purged jsonb := '[]'::jsonb;
  op       jsonb;
  v_entity text;
  v_id     text;
begin
  if v_tenant is null then
    -- المنطقُ القديمُ كان `user_id = auth.uid()` فيحذف صفراً لمن لا هويةَ له: نبقى على ذلك.
    return jsonb_build_object('purged', v_purged);
  end if;
  for op in select * from jsonb_array_elements(coalesce(p_ops, '[]'::jsonb)) loop
    v_entity := op->>'entity';
    v_id     := op->>'id';
    if v_entity is null or v_id is null then
      continue;
    end if;

    delete from sync_rows
     where user_id  = v_tenant
       and entity   = v_entity
       and id       = v_id
       and _deleted = true
       and updated_at < v_cut
       and (v_my is null or app_private.can_see_row(entity, id, clinic_id, payload));

    if found then
      v_purged := v_purged || jsonb_build_array(jsonb_build_object('entity', v_entity, 'id', v_id));
    end if;
  end loop;

  return jsonb_build_object('purged', v_purged);
end;
$function$;

-- ── report_sync_state (DEFINER) ───────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.report_sync_state(p_device_id text, p_cursor_txid bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE v_uid uuid := app_private.my_tenant();   -- P10: مؤشّرُ الجهاز يُسجَّل على المستأجر (أفقُ pull_changes)
BEGIN
  IF v_uid IS NULL THEN
    IF auth.uid() IS NULL THEN RAISE EXCEPTION 'auth required'; END IF;
    RAISE EXCEPTION 'membership_revoked' USING ERRCODE = '42501';
  END IF;
  IF coalesce(p_device_id, '') = '' THEN RETURN; END IF;
  INSERT INTO public.device_sync_state(user_id, device_id, cursor_txid, last_seen_at)
  VALUES (v_uid, left(p_device_id, 64), GREATEST(coalesce(p_cursor_txid, 0), 0), now())
  ON CONFLICT (user_id, device_id) DO UPDATE
    SET cursor_txid  = GREATEST(public.device_sync_state.cursor_txid, EXCLUDED.cursor_txid),
        last_seen_at = now();
END $function$;

-- ── get_my_storage(text) (DEFINER) ────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_my_storage(p_device_id text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid   uuid := (select app_private.my_tenant());   -- P10: التخزينُ للمستأجر
  v_rep   bigint;
  v_repf  int;
  v_over  bigint;
  v_eff   jsonb;
  v_t     jsonb;
begin
  if v_uid is null then
    if (select auth.uid()) is null then
      raise exception 'not authenticated' using errcode = '28000';
    end if;
    raise exception 'membership_revoked' using errcode = '42501';
  end if;
  select coalesce(used_bytes, 0), coalesce(file_count, 0), quota_bytes
    into v_rep, v_repf, v_over
    from public.storage_usage where user_id = v_uid;
  v_eff := coalesce(public.effective_features(v_uid), '{}'::jsonb);
  v_t   := public.storage_truth_of(v_uid, p_device_id);

  return v_t || jsonb_build_object(
    'used_bytes',     (v_t->>'bytes')::bigint,
    'file_count',     (v_t->>'files')::int,
    'quota_bytes',    public.storage_quota_bytes(v_uid),
    'base_mb',        coalesce(nullif(v_eff->>'storage_mb', '')::bigint, 200),
    'extra_mb',       coalesce(nullif(v_eff->>'extra_storage_mb', '')::bigint, 0),
    'override_bytes', v_over,
    -- للتشخيص وحده: لا يشارك في الحكم (كان يُقيَّد بـgreatest فيصير أرضية).
    'reported_bytes', coalesce(v_rep, 0),
    'reported_files', coalesce(v_repf, 0)
  );
end;
$function$;

-- ── report_my_storage(bigint,integer,text) (DEFINER) ──────────────────────
CREATE OR REPLACE FUNCTION public.report_my_storage(p_used_bytes bigint, p_file_count integer, p_device_id text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid   uuid := (select app_private.my_tenant());   -- P10: التخزينُ للمستأجر (مساهمةُ الجهاز بمعرّفه)
  v_used  bigint := greatest(coalesce(p_used_bytes, 0), 0);
  v_files int := greatest(coalesce(p_file_count, 0), 0);
  v_dev   text := coalesce(nullif(trim(p_device_id), ''), 'legacy');
  v_t     jsonb;
  v_final bigint;
  v_finf  int;
begin
  if v_uid is null then
    if (select auth.uid()) is null then
      raise exception 'not authenticated' using errcode = '28000';
    end if;
    raise exception 'membership_revoked' using errcode = '42501';
  end if;

  -- مساهمة هذا الجهاز تُستبدل لجهازه وحده — لا تمسّ الآخرين. والاستبدال
  -- (لا greatest) هو ما يجعل الحذف ينزل: حذفنا يُنقص خريطتنا فينزل صفُّنا.
  insert into public.storage_by_device
    (user_id, device_id, used_bytes, file_count, updated_at)
  values (v_uid, v_dev, v_used, v_files, now())
  on conflict (user_id, device_id) do update
    set used_bytes = excluded.used_bytes,
        file_count = excluded.file_count,
        updated_at = now();

  v_t     := public.storage_truth_of(v_uid, v_dev);
  v_final := (v_t->>'bytes')::bigint;
  v_finf  := (v_t->>'files')::int;

  insert into public.storage_usage (user_id, used_bytes, file_count, updated_at)
  values (v_uid, v_final, v_finf, now())
  on conflict (user_id) do update
    set used_bytes = excluded.used_bytes,
        file_count = excluded.file_count,
        updated_at = now();

  insert into public.storage_usage_daily (user_id, day, used_bytes, file_count)
  values (v_uid, current_date, v_final, v_finf)
  on conflict (user_id, day) do update
    set used_bytes = excluded.used_bytes,
        file_count = excluded.file_count;

  return public.get_my_storage(v_dev);
end;
$function$;
