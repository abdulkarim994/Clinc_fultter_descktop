-- ============================================================================
--  Rollback لـ 0123_isolation_sync_functions.sql و 0124_isolation_other_functions.sql
-- ============================================================================
--  التعريفاتُ أدناه **حرفيةٌ** من pg_get_functiondef على الخادم الحيّ (قراءة فقط،
--  project qajgqatflmiiwqznxfha) قبل التعديل — وقد طُوبق md5 لكلِّ تعريفٍ منها
--  مع md5(pg_get_functiondef(oid)) الحيّ: 28/28 مطابق.
--  create or replace يحفظ الـACL، فلا حاجة لإعادة المنح.
--
--  لا يُنفَّذ إلا لإلغاء الهجرتين. ⚠ إن كان في الحساب أعضاءُ عيادات فعّالون فالرجوعُ
--  يعيد السلوكَ الحاليَّ (auth.uid() ⇒ لا يرى العضوُ شيئاً) — عطّل الأعضاءَ أولاً.
--
--  دوالُّ الفرع غير الحيّة (search_patients_v2, search_debts) والنسخُ الجديدة من
--  search_patients_paged / fetch_entity_month / fetch_entity_range (0110–0115):
--  رجوعُها = إعادةُ تعريفها من ملفاتها الأصلية في full/new (أو drop للجديدتين).
-- ============================================================================
begin;

CREATE OR REPLACE FUNCTION public.pull_changes(p_lower bigint DEFAULT 0, p_page_txid bigint DEFAULT NULL::bigint, p_page_seq bigint DEFAULT 0, p_upto bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE v_uid uuid := auth.uid(); v_safe bigint; v_rows jsonb; v_hor bigint;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'pull_changes: not authenticated'; END IF;
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.txid, t.server_seq), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT * FROM sync_rows
    WHERE user_id = v_uid AND txid >= p_lower AND txid < v_safe
      AND (p_page_txid IS NULL OR txid > p_page_txid
           OR (txid = p_page_txid AND server_seq > p_page_seq))
    ORDER BY txid, server_seq
    LIMIT least(coalesce(p_limit, 500), 2000)
  ) t;
  SELECT max_archived_txid INTO v_hor FROM public.archive_horizon WHERE user_id = v_uid;
  RETURN jsonb_build_object('rows', v_rows, 'safe', v_safe,
                            'archive_horizon', coalesce(v_hor, 0),
    'horizon', coalesce((select min(cursor_txid) from public.device_sync_state where user_id = v_uid), 0));
END $function$;

CREATE OR REPLACE FUNCTION public.fetch_entity_month(p_entity text, p_month text, p_limit integer DEFAULT 5000)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from sync_rows
  where user_id = auth.uid() and entity = p_entity and _deleted = false
    and (payload->>'date') like p_month || '%'
  order by (payload->>'date') limit least(coalesce(p_limit, 5000), 20000)
$function$;

CREATE OR REPLACE FUNCTION public.fetch_entity_range(p_entity text, p_from text, p_to text, p_after_date text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select *
  from public.sync_rows
  where user_id = auth.uid()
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
$function$;

CREATE OR REPLACE FUNCTION public.fetch_patient_history(p_patient_id text, p_limit integer DEFAULT 5000)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from sync_rows
  where user_id = auth.uid() and _deleted = false
    and entity in ('records', 'prosthetics', 'debts', 'appointments', 'xrays')
    and payload->>'patient_id' = p_patient_id
  order by (payload->>'date') limit least(coalesce(p_limit, 5000), 50000)
$function$;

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
     and s.user_id = auth.uid()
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

CREATE OR REPLACE FUNCTION public.find_duplicate_phones()
 RETURNS TABLE(phone_norm text, patient_ids text[])
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select norm_phone(payload->>'phone'), array_agg(distinct id)
  from sync_rows
  where user_id = auth.uid() and entity = 'patients' and _deleted = false
    and nullif(norm_phone(payload->>'phone'), '') is not null
  group by 1 having count(distinct id) > 1
$function$;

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
    where r.user_id = auth.uid() and r.entity = 'records' and r._deleted = false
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

CREATE OR REPLACE FUNCTION public.hot_window_watermark()
 RETURNS bigint
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select coalesce(max(txid), 0)
    from public.sync_rows
   where user_id = auth.uid()
$function$;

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
     where s.user_id = auth.uid()
       and s.entity in ('records', 'prosthetics')
       and s._deleted = false
       and (s.payload->>'date') >= cut.cutoff
  )
  select p.* from public.sync_rows p
   where p.user_id = auth.uid()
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
     where s.user_id = auth.uid()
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

CREATE OR REPLACE FUNCTION public.pull_tail(p_count integer)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from public.sync_rows
   where user_id = auth.uid()
   order by txid desc, server_seq desc
   limit least(greatest(coalesce(p_count, 1000), 1), 2000)
$function$;

CREATE OR REPLACE FUNCTION public.search_patients_by_file_code(p_code text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from public.sync_rows
   where user_id = auth.uid()
     and entity = 'patients'
     and _deleted = false
     -- مطابقةٌ تامّةٌ بعد تطبيعِ الحالة: العميلُ يطبّع الرقمَ (أرقامٌ عربيةٌ
     -- وشرطاتٌ وبادئةُ QR) ويرسله بأحرفٍ كبيرة، ويبقى `upper` هنا حرزاً
     -- من صفٍّ قديمٍ كُتب بأحرفٍ صغيرةٍ قبل التطبيع.
     and upper(nullif(trim(payload->>'file_code'), '')) = upper(nullif(trim(p_code), ''))
   limit 50
$function$;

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
     and s.user_id = auth.uid()
     and s.entity = 'patients'
     and s._deleted = false
     and s.payload->>'name' ilike '%' ||
         replace(replace(replace(q.needle, '\', '\\'), '%', '\%'), '_', '\_') ||
         '%' escape '\'
   order by s.txid desc
   limit 50
$function$;

CREATE OR REPLACE FUNCTION public.search_patients_by_phone(p_phone text)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select * from sync_rows
  where user_id = auth.uid() and entity = 'patients' and _deleted = false
    and norm_phone(payload->>'phone') = nullif(norm_phone(p_phone), '')
$function$;

CREATE OR REPLACE FUNCTION public.search_patients_paged(p_q text, p_kind text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 25)
 RETURNS SETOF sync_rows
 LANGUAGE sql
 STABLE
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
  select *
  from public.sync_rows
  where user_id = auth.uid()
    and entity = 'patients'
    and _deleted = false
    and (p_after_id is null or id > p_after_id)
    and char_length(btrim(coalesce(p_q, ''))) >= 2
    and (
      (public.norm_name(p_q) <> ''
         and public.norm_name(payload->>'name') like public.norm_name(p_q) || '%')
      or
      (char_length(public.norm_phone(p_q)) >= 3
         and public.norm_phone(payload->>'phone')
             like '%' || public.norm_phone(p_q) || '%')
      or
      (lower(btrim(coalesce(payload->>'file_code', '')))
         like lower(btrim(p_q)) || '%')
    )
  order by id
  limit greatest(1, least(coalesce(p_limit, 25), 50));
$function$;

CREATE OR REPLACE FUNCTION public.report_sync_state(p_device_id text, p_cursor_txid bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'auth required'; END IF;
  IF coalesce(p_device_id, '') = '' THEN RETURN; END IF;
  INSERT INTO public.device_sync_state(user_id, device_id, cursor_txid, last_seen_at)
  VALUES (v_uid, left(p_device_id, 64), GREATEST(coalesce(p_cursor_txid, 0), 0), now())
  ON CONFLICT (user_id, device_id) DO UPDATE
    SET cursor_txid  = GREATEST(public.device_sync_state.cursor_txid, EXCLUDED.cursor_txid),
        last_seen_at = now();
END $function$;

CREATE OR REPLACE FUNCTION public.clinic_readonly_set(p_uid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_enf    boolean;
  v_max    int;
  v_active jsonb;
  v_all    jsonb;
  v_ro     jsonb;
  v_feat   jsonb;
begin
  perform app_private.assert_self_or_admin(p_uid);

  v_enf := coalesce(
    (select (value ->> 'enforce_clinics')::boolean
       from app_private.config where key = 'gate'), false);
  v_feat := public.effective_features(p_uid);
  v_max := nullif(v_feat ->> 'max_clinics', '')::int;
  v_active := v_feat -> 'active_clinics';

  if not v_enf or v_max is null or v_max <= 0
     or v_active is null or jsonb_typeof(v_active) <> 'array'
     or jsonb_array_length(v_active) = 0
     or jsonb_array_length(v_active) > v_max then
    return null;
  end if;

  v_all := public.clinic_names(p_uid);          -- م193: التجميعُ الكامل

  if v_all is null or jsonb_array_length(v_all) <= v_max then
    return null;
  end if;

  select jsonb_agg(t.v) into v_ro
    from (
      select e.value #>> '{}' as v
        from jsonb_array_elements(v_all) e
       where not exists (
         select 1 from jsonb_array_elements(v_active) a
          where trim(both from a.value #>> '{}') = trim(both from e.value #>> '{}')
       )
    ) t;
  return v_ro;
end;
$function$;

CREATE OR REPLACE FUNCTION app_private.assert_self_or_admin(p_user uuid)
 RETURNS void
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_claims text := current_setting('request.jwt.claims', true);
begin
  if v_claims is null or v_claims = '' then
    return;                                    -- اتصالٌ مباشرٌ بالقاعدة
  end if;
  if coalesce((v_claims::jsonb ->> 'role') = 'service_role', false) then
    return;                                    -- دورُ الخدمة
  end if;
  if p_user is not null
     and coalesce(p_user = (select auth.uid()), false) then
    return;                                    -- الهدفُ هو المستدعي
  end if;
  if public.is_admin() then
    return;                                    -- مسؤولٌ موثَّق (admins.user_id)
  end if;
  raise exception 'forbidden: helper target is not the caller'
    using errcode = '42501';
end;
$function$;

CREATE OR REPLACE FUNCTION app_private.assert_write_licensed()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_claims text := current_setting('request.jwt.claims', true);
  v_uid    uuid;
  v_grace  int;
  v_exp    timestamptz;
begin
  -- م374 — الحكمُ يُكتب في **كلِّ** مسارٍ (ولو المعفى) كي لا تتسرّب قيمةٌ
  -- قديمةٌ من جملةٍ سابقةٍ في المعاملة نفسِها.
  perform set_config('app_private.write_gate', 'ok', true);

  if v_claims is null or v_claims = '' then
    return null;                                  -- اتصالٌ مباشرٌ بالقاعدة
  end if;
  if coalesce((v_claims::jsonb ->> 'role') = 'service_role', false) then
    return null;                                  -- دورُ الخدمة
  end if;
  v_uid := (select auth.uid());
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if public.is_admin() then
    return null;                                  -- مسؤولٌ موثّق
  end if;
  if public.license_allows_sync(v_uid) then
    return null;                                  -- اشتراكٌ سارٍ
  end if;

  -- م374 — منتهٍ: هل نحن داخل **نافذة الإتمام**؟
  -- طولُها من `app_private.config` مفتاح `gate` ⇒ `grace_write_days`
  -- (الغائبُ = 7؛ والصفرُ = **إطفاءُ طوارئٍ** يعيد السلوكَ القديم بلا DDL).
  v_grace := coalesce(
    (select (value ->> 'grace_write_days')::int
       from app_private.config where key = 'gate'), 7);
  if v_grace > 0 then
    select max(s.expires_at) into v_exp
      from public.subscriptions s where s.user_id = v_uid;
    if v_exp is not null
       and now() <= v_exp + make_interval(days => v_grace) then
      perform set_config('app_private.write_gate', 'grace', true);
      return null;                                -- المحفّزُ الصفّيُّ يحسم لكلِّ صفّ
    end if;
  end if;

  -- «حجبٌ بلا مخرجٍ ممنوع»: الرسالةُ تقول ما العمل، والقراءةُ **غيرُ
  --  ممنوعة** (تصديرُ بيانات المالك بعد الانتهاء باقٍ كما هو).
  raise exception 'subscription inactive: renew to sync (read/export remain available)'
    using errcode = '42501';
end;
$function$;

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
     where s.user_id = auth.uid()
       and s.entity = 'patients'
       and s._deleted = false
       and (
         exists (
           select 1 from public.sync_rows r, cut c2
            where r.user_id = auth.uid()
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
     where s.user_id = auth.uid()
       and s.entity in ('settings', 'doctors', 'clinics', 'templates', 'prices')
       and s._deleted = false
  ),
  -- السجلات المؤرخة داخل النافذة
  dated_rows as (
    select s.*
      from public.sync_rows s, cut
     where s.user_id = auth.uid()
       and s.entity in ('records', 'prosthetics', 'xrays', 'expenses')
       and s._deleted = false
       and (s.payload->>'date') >= (select cutoff from cut)
  ),
  -- المواعيد: من قبل 30 يوماً فصاعداً
  appointments as (
    select s.*
      from public.sync_rows s, cut
     where s.user_id = auth.uid()
       and s.entity = 'appointments'
       and s._deleted = false
       and (s.payload->>'date') >= (select appt_cutoff from cut)
  ),
  -- الديون المفتوحة مهما كان عمرها
  open_debts as (
    select s.*
      from public.sync_rows s
     where s.user_id = auth.uid()
       and s.entity = 'debts'
       and s._deleted = false
       and coalesce(s.payload->>'status', '') <> 'paid'
  ),
  -- آباء الديون: المرضى والسجلات المرتبطة
  debt_parents as (
    select s.*
      from public.sync_rows s
     where s.user_id = auth.uid()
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

CREATE OR REPLACE FUNCTION public.get_my_storage(p_device_id text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid   uuid := (select auth.uid());
  v_rep   bigint;
  v_repf  int;
  v_over  bigint;
  v_eff   jsonb;
  v_t     jsonb;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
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

CREATE OR REPLACE FUNCTION public.report_my_storage(p_used_bytes bigint, p_file_count integer, p_device_id text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid   uuid := (select auth.uid());
  v_used  bigint := greatest(coalesce(p_used_bytes, 0), 0);
  v_files int := greatest(coalesce(p_file_count, 0), 0);
  v_dev   text := coalesce(nullif(trim(p_device_id), ''), 'legacy');
  v_t     jsonb;
  v_final bigint;
  v_finf  int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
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

CREATE OR REPLACE FUNCTION public.purge_expired(p_retain_days integer DEFAULT 7, p_abandon_days integer DEFAULT 180)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_uid        uuid := auth.uid();
  v_min_cursor bigint;
  v_devices    int;
  n            int;
begin
  if v_uid is null then
    raise exception 'غير مصادَق';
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
     and (v_devices = 0 or txid < coalesce(v_min_cursor, 0));

  get diagnostics n = row_count;

  return jsonb_build_object(
    'purged', n,
    'active_devices', v_devices,
    'min_cursor', v_min_cursor
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.purge_rows(p_ops jsonb, p_retain_days integer DEFAULT 7)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_cut    timestamptz := now() - make_interval(days => greatest(coalesce(p_retain_days, 7), 7));  -- B-08 (م366): أرضيةٌ سبعةُ أيام (كانت 0 ⇒ حذفُ شواهدَ يحتاجها جهازٌ متأخّر)
    v_purged jsonb := '[]'::jsonb;
      op       jsonb;
        v_entity text;
          v_id     text;
          begin
            for op in select * from jsonb_array_elements(coalesce(p_ops, '[]'::jsonb)) loop
                v_entity := op->>'entity';
                    v_id     := op->>'id';
                        if v_entity is null or v_id is null then
                              continue;
                                  end if;

                                      delete from sync_rows
                                           where user_id  = auth.uid()
                                                  and entity   = v_entity
                                                         and id       = v_id
                                                                and _deleted = true
                                                                       and updated_at < v_cut;

                                                                           if found then
                                                                                 v_purged := v_purged || jsonb_build_array(jsonb_build_object('entity', v_entity, 'id', v_id));
                                                                                     end if;
                                                                                       end loop;

                                                                                         return jsonb_build_object('purged', v_purged);
                                                                                         end;
                                                                                         $function$;

CREATE OR REPLACE FUNCTION public.archive_rows(p_items jsonb, p_min_age_days integer DEFAULT 90, p_caller_txid bigint DEFAULT NULL::bigint, p_abandon_days integer DEFAULT 180)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid(); v_cut timestamptz; v_guard bigint;
  v_n integer := 0; v_ents jsonb; v_max bigint;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'auth required'; END IF;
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

CREATE OR REPLACE FUNCTION public.clinic_names(p_uid uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$ declare v_caller uuid := (select auth.uid()); v_out jsonb; begin   if p_uid is null then raise exception 'clinic_names: missing user' using errcode='22023'; end if;   if v_caller is not null and p_uid <> v_caller and not public.is_admin() then     raise exception 'clinic_names: forbidden' using errcode='42501'; end if;   v_out := (
  with blob as (
    select distinct trim(both from e.value #>> '{}') as name
      from public.sync_rows s,
           jsonb_array_elements(
             case when jsonb_typeof(s.payload->'value'->'clinics') = 'array'
                  then s.payload->'value'->'clinics'
                  else '[]'::jsonb end
           ) e
     where s.user_id = p_uid and s.entity = 'settings' and s.id = 'app.config'
       and coalesce(s._deleted, false) = false
       and trim(both from e.value #>> '{}') <> ''
  ),
  items as (
    select substr(s.id, char_length('cfg:l:clinics:') + 1) as slug,
           coalesce(s._deleted, false) as dead,
           nullif(trim(both from s.payload->'value'->>'v'), '') as name
      from public.sync_rows s
     where s.user_id = p_uid and s.entity = 'settings'
       and s.id like 'cfg:l:clinics:%'
  ),
  live as (
    select distinct name from items where not dead and name is not null
  ),
  survivors as (
    -- اسمٌ من الكتلة يسقط إن غطّاه صفُّ عنصرٍ بنفس السلاج (حي أو شاهدة):
    -- الحي يعوّضه (يظهر عبر live)، والشاهدة حذفٌ صريح له.
    select b.name from blob b
     where not exists (
       select 1 from items i
        where i.slug = replace(replace(replace(b.name, '~', '~0'),
                                       '.', '~1'), ':', '~2')
     )
  )
  select coalesce(
    (select jsonb_agg(name order by name)
       from (select name from survivors union select name from live) t),
    '[]'::jsonb
  )); return v_out; end; $function$;

CREATE OR REPLACE FUNCTION public.account_config_probe()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_uid     uuid := (select auth.uid());
  v_name    text;
  v_clinics jsonb;
  v_step    text;
  v_rows    int := 0;
  v_ok      boolean;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  -- اسم المركز: صفُّ الورقة المستقل أولاً (مصدرُ الحقيقة بعد v30)، ثم
  -- الكتلة القديمة تراجعاً لحسابٍ لم يُكتب منه شيءٌ بعد الترقية.
  select coalesce(
      (select nullif(btrim(s.payload->'value'->>'v'), '')
         from public.sync_rows s
        where s.user_id = v_uid and s.entity = 'settings'
          and s.id = 'cfg:s:centerName'
          and coalesce(s._deleted, false) = false),
      (select nullif(btrim(s.payload->'value'->>'centerName'), '')
         from public.sync_rows s
        where s.user_id = v_uid and s.entity = 'settings'
          and s.id = 'app.config'
          and coalesce(s._deleted, false) = false))
    into v_name;

  v_clinics := coalesce(public.clinic_names(v_uid), '[]'::jsonb);

  select nullif(btrim(s.payload->'value'->>'v'), '')
    into v_step
    from public.sync_rows s
   where s.user_id = v_uid and s.entity = 'settings'
     and s.id = 'cfg:s:setupStep'
     and coalesce(s._deleted, false) = false;
  if v_step is null then
    -- تراجعٌ للكتلة القديمة (حسابٌ كُتب قبل v30).
    select nullif(btrim(s.payload->'value'->>'setupStep'), '')
      into v_step
      from public.sync_rows s
     where s.user_id = v_uid and s.entity = 'settings'
       and s.id = 'app.config'
       and coalesce(s._deleted, false) = false;
  end if;

  select count(*) into v_rows
    from public.sync_rows s
   where s.user_id = v_uid and s.entity = 'settings'
     and coalesce(s._deleted, false) = false;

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

CREATE OR REPLACE FUNCTION public.apply_changes(ops jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_uid     uuid := auth.uid();
  op        jsonb;
  v_opid    text; v_entity text; v_action text; v_id text; v_hlc text;
  v_payload jsonb; v_clinic text; v_origin text;
  cur       sync_rows%rowtype;
  fin       sync_rows%rowtype;
  did_apply boolean;
  v_feat    jsonb;   -- m220: plan features computed once per batch
  results   jsonb := '[]'::jsonb;
  v_cc      int;
  v_guard   jsonb;
  v_ro      jsonb;
  v_ro_done boolean := false;
  v_active  jsonb;
  v_op_cl   text;
  v_cur_cl  text;           -- B-05 (م367): عيادةُ الصفِّ المخزون
  v_max     int;             -- م193: حد العيادات لحارس صفوف العناصر
  v_names   jsonb;           -- م193: التجميع الكامل (كسول)
  v_cl_done boolean := false;    -- م204: حُسبت أرقام الدفعة؟
  v_cl_live_start int := 0;      -- م204: العدد الحي عند بدء الدفعة
  v_cl_batch_dels int := 0;      -- م204: شواهد عيادات هذه الدفعة (لصفوف حية)
  v_cl_batch_adds int := 0;      -- م204: إضافات هذه الدفعة (عدّاد جارٍ)
begin
  if v_uid is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  if not public.license_allows_sync(v_uid) then
    raise exception 'license: subscription inactive — activate to sync'
      using errcode = 'P0001';
  end if;

  -- م204 — أرقامُ حارس العيادات تُحسب **قبل الحلقة**: بعد أول تطبيقٍ
  -- لشاهدةٍ يصير «الحيُّ الآن» ناقصاً والشاهدةُ المطبَّقة لا تستهدف صفاً
  -- حياً — فيختل الحساب (قيس: إعادةُ تسميةٍ رُفض نصفُها). هنا الصورةُ
  -- قبل أي تغيير: العددُ الحي، وشواهدُ هذه الدفعة المستهدفةُ صفوفاً حيّة.
  if exists (
    select 1 from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) c(op)
     where c.op->>'entity' = 'settings'
       and coalesce(c.op->>'id', c.op->'row'->>'id') like 'cfg:l:clinics:%'
  ) then
    v_names := public.clinic_names(v_uid);
    v_cl_live_start := jsonb_array_length(v_names);
    -- ══ B-07 (م368) — رصيدُ الحذف يُحسب على **الأهداف المميَّزة** التي
    --  ستُحذف فعلاً، لا على عددِ الطلبات. كان `count(*)` يمنح رصيداً
    --  لطلبٍ مكرَّرٍ أو لعمليةٍ **مسجَّلةٍ سلفاً** في applied_ops (ستُتخطّى)،
    --  فتُقبل إضافاتٌ لا يعوّضها حذفٌ حقيقيٌّ ⇒ نموٌّ فوق السقف.
    --  المتبقّي الموثَّق: حذفٌ سيُرفض لاحقاً بمقارنة HLC ما زال يُحتسب —
    --  علاجُه يستلزم تقييمَ HLC لكلِّ عمليةٍ قبل الحلقة (تكرارُ منطق الدمج).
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
                where a.user_id = v_uid and a.op_id = d.op->>'op_id')
           )
      ) t
     where exists (
       select 1 from sync_rows r
        where r.user_id = v_uid and r.entity = 'settings'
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

    -- حارس عدد العيادات على كتلة الإعدادات (كما في 0068).
    if v_entity = 'settings' and v_id = 'app.config' and v_action <> 'delete'
       and jsonb_typeof(v_payload->'value'->'clinics') = 'array' then
      v_cc := jsonb_array_length(v_payload->'value'->'clinics');
      if v_feat is null then v_feat := public.effective_features(v_uid); end if;
      v_active := v_feat->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(v_feat->>'max_clinics','')::int,
                      jsonb_array_length(v_active)) then
        null;
      else
        v_guard := public.clinics_guard(v_uid, v_cc);
        if (v_guard->>'block')::boolean then
          raise exception 'clinics_over_limit: % of %',
            v_guard->>'count', v_guard->>'max' using errcode = 'P0001';
        end if;
      end if;
    end if;

    -- م193 — سدّ ثغرة العدّ: إدراج صفِّ عيادةٍ **جديد** (cfg:l:clinics:%)
    -- يُحتسب على الحدّ المجمّع.
    --
    -- م204 — إصلاحان جذريان كشفهما بلاغُ «إعادة التسمية لا تصل الكمبيوتر»
    -- (قِيس على حساب المالك: حدُّه 1 وأسماؤه الحيّة 5 والإنفاذ مفعَّل):
    --
    --  ١) **الحارس صار يعي الدفعة.** إعادةُ التسمية زوجان في دفعةٍ واحدة:
    --     شاهدةُ الاسم القديم + صفُّ الاسم الجديد. الحارسُ القديم رأى الصفَّ
    --     الجديد «إضافةَ عيادةٍ» فحسبها فوق الحدّ — فصارت إعادةُ التسمية
    --     **مستحيلةً** على أي حسابٍ بلغ حدَّه أو تجاوزه، مع أن قاعدة م192
    --     تحفظ العيادات الزائدة (قراءةً فقط) ولا تحذفها، وإعادةُ تسميتها
    --     مشروعةٌ لا تزيد العدد. الآن: حذفٌ مرافق في الدفعة نفسها يقابل
    --     الإضافة، والمعيارُ ألا يتجاوز العددُ الحيُّ بعد الدفعة
    --     greatest(الحدّ، العددَ الحيَّ قبلها) — فلا نموَّ فوق الحدّ،
    --     وحسابٌ متجاوزٌ موروث لا يُمنع من إعادة التسمية.
    --
    --  ٢) **رفضٌ للعملية وحدها لا استثناءٌ يقتل الدفعة.** الاستثناء كان
    --     يُفشل دفعةَ الدفع كلَّها — ومعها صفوفٌ لا علاقة لها — فتُعاد
    --     المحاولةُ ثم تُحجَر بعد ثماني مرات («عناصر تحتاج انتباهاً»)
    --     وتتوقف مزامنةُ التغيير كلياً. وهذا حرفياً ما أصاب حساب المالك.
    --     الآن يُعامل كالرفض القراءة-فقط: علامةٌ في النتائج، والعميل يحجر
    --     هذه العملية وحدها ويكمل الباقي.
    if v_entity = 'settings' and v_id like 'cfg:l:clinics:%'
       and v_action <> 'delete'
       and (v_payload->'value'->>'v') is not null then
      if not exists (
        select 1 from sync_rows r
         where r.user_id = v_uid and r.entity = 'settings' and r.id = v_id
           and coalesce(r._deleted, false) = false
      ) then
        if v_feat is null then v_feat := public.effective_features(v_uid); end if;
        v_max := nullif(v_feat->>'max_clinics', '')::int;
        if v_max is not null and v_max > 0
           and public.clinics_enforcement_on() then
          -- الأرقامُ محسوبةٌ قبل الحلقة (v_cl_done) — لقطةُ ما قبل الدفعة.
          -- اسمٌ قائمٌ فعلاً (اختلافُ ترميزٍ لا إضافة) لا يُحتسب.
          if not v_cl_done then
            v_names := public.clinic_names(v_uid);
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

    -- م193 — عيادة قراءة-فقط: رفضٌ **لهذه العملية وحدها** بعلامةٍ في
    -- النتائج — لا استثناء يُسقط الدفعة. لا تُسجَّل في applied_ops فتُعاد
    -- محاولتها بعد ترقية الخطة أو تغيير النشطة (العميل يحجرها حتى ذلك).
    v_op_cl := coalesce(nullif(trim(both from v_payload->>'clinic'), ''),
                        nullif(trim(both from v_payload->>'clinic_id'), ''),
                        nullif(trim(both from v_clinic), ''));
    -- ══ B-05 (م367) — العيادةُ المحكومةُ هي عيادةُ **الصفِّ المخزون** وأيُّ
    --  وجهةٍ مقترحة، لا حقلَ الحمولة وحدَه. كان الحارسُ يُتخطّى كلَّه عند
    --  إغفال `clinic`/`clinic_id` من الحمولة (`if v_op_cl is not null`)،
    --  فصفُّ عيادةٍ مقيّدةٍ يصبح قابلاً للتعديل بحذف حقلٍ من الطلب.
    --  وإغفالُ الحقل **ليس إعفاءً**: يُقرأ الصفُّ القديمُ بأمانٍ ويُفحص.
    select * into cur from sync_rows
     where user_id = v_uid and entity = v_entity and id = v_id;
    v_cur_cl := nullif(trim(both from cur.clinic_id), '');
    if v_entity <> 'settings' and (v_op_cl is not null or v_cur_cl is not null) then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_uid);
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

    if v_opid is not null and exists (select 1 from applied_ops where user_id = v_uid and op_id = v_opid) then
      select * into fin from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
      results := results || jsonb_build_object(
        'op_id', v_opid, 'entity', v_entity, 'id', v_id,
        'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'skipped', true);
      continue;
    end if;

    select * into cur from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
    did_apply := false;

    if not found
       or hlc_is_newer(v_hlc, cur._hlc)
       or (cur._hlc is distinct from public.hlc_clamp_future(cur._hlc)
           and v_hlc = public.hlc_clamp_future(v_hlc)) then
      insert into sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
      values (v_uid, v_entity, v_id, v_payload, v_clinic, v_hlc, (v_action = 'delete'), v_origin)
      on conflict (user_id, entity, id) do update
        set payload   = excluded.payload,
            clinic_id = excluded.clinic_id,
            _hlc      = excluded._hlc,
            _deleted  = excluded._deleted,
            _origin   = excluded._origin;
      did_apply := true;
    end if;

    if v_opid is not null then
      insert into applied_ops (user_id, op_id) values (v_uid, v_opid)
      on conflict (user_id, op_id) do nothing;
    end if;

    select * into fin from sync_rows where user_id = v_uid and entity = v_entity and id = v_id;
    results := results || jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', fin.server_seq, 'applied_hlc', fin._hlc, 'applied', did_apply);
  end loop;

  return jsonb_build_object('results', results);
end;
$function$;


-- المساعداتُ الجديدة (لم تكن موجودة):
drop function if exists app_private.stored_clinic_of(uuid, text, text);
drop function if exists app_private.stored_row_hidden(uuid, text, text);
drop function if exists app_private.clinic_names_full(uuid);

commit;
