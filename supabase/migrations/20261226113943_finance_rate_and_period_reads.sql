set local lock_timeout='3s';
CREATE OR REPLACE FUNCTION app_private.money_doctor_pct(p_tenant uuid)
 RETURNS numeric
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare v_cfg jsonb; v_on boolean; v_dp float8; v_pct numeric := 0;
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
      v_dp := app_private.m_rate_js(v_cfg->'doctorPct');
      if v_dp not in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8) then
        v_pct := least(greatest(v_dp,0),100)::numeric;
      end if;
    end if;
  end if;
  return v_pct;
end; $function$
;

CREATE OR REPLACE FUNCTION app_private.money_has_activity(t uuid, m text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  hi text := app_private.m_next_month(m);
begin
 return exists (
   select 1 from public.sync_rows s where s.user_id=t and not s._deleted
   and s.entity in ('records','prosthetics','expenses')
   and (s.payload->>'date') >= m collate "C"
   and (s.payload->>'date') < hi collate "C"
 ) or exists (
   select 1 from public.sync_rows s where s.user_id=t and not s._deleted
   and s.entity='records' and (s.payload->>'incomeDate') >= m collate "C"
   and (s.payload->>'incomeDate') < hi collate "C"
 );
end
$function$
;

CREATE OR REPLACE FUNCTION app_private.money_verified_month_activity(p_tenant uuid, p_month text)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select app_private.money_has_activity(p_tenant,p_month)
$function$;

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
        from app_private.money_month_core_v2(v_tenant, m, v_pct::float8) c
       where (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
    else
      return query select m, ''::text, '{}'::jsonb, v_pct, 'unclosed'::text,
        null::timestamptz, 0, true;
    end if;
  end loop;
end $function$
;

CREATE OR REPLACE FUNCTION public.clinic_period_versions(p_months text[])
 RETURNS TABLE(period text, version_no integer)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare t uuid := app_private.my_tenant();
begin
  perform app_private.require_finance();
  if auth.uid() is null or t is null or app_private.my_clinics() is not null then
    raise exception 'finance scope required' using errcode='42501';
  end if;
  if cardinality(p_months) not between 1 and 12 then
    raise exception 'invalid period count' using errcode='22023';
  end if;
  return query
  select m,case
    when exists(select 1 from app_private.money_close_queue q where q.tenant_id=t and q.month=m)
      or exists(select 1 from app_private.money_month_reopen r
         where r.tenant_id=t and r.month=m and r.status in ('open','closing','verification_failed')) then -1
    when c.revision is not null then c.revision
    when app_private.money_has_activity(t,m) then -1
    else 0 end
  from unnest(p_months) as requested(m)
  left join app_private.money_month_close c on c.tenant_id=t and c.month=m and c.clinic_key='*'
  where m ~ '^[1-9][0-9]{3}-(0[1-9]|1[0-2])$';
end $function$
;

CREATE OR REPLACE FUNCTION public.read_profit_month(p_month text)
 RETURNS TABLE(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text, closed_at timestamp with time zone, revision integer, pending_reclose boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare t uuid;
begin
  perform app_private.require_finance();
  t := app_private.my_tenant();
  if t is null or p_month is null or p_month !~ '^[1-9][0-9]{3}-(0[1-9]|1[0-2])$' then
    raise exception 'Invalid month or account' using errcode='22023';
  end if;
  if p_month < app_private.money_live_from(now())
     and not exists (select 1 from app_private.money_month_close c where c.tenant_id=t and c.month=p_month)
     and t=auth.uid() and app_private.my_clinics() is null then
    perform pg_advisory_xact_lock(hashtextextended('money-close:'||t::text||':'||p_month,0));
    if not exists (select 1 from app_private.money_month_close c where c.tenant_id=t and c.month=p_month)
       and not exists (select 1 from app_private.money_close_queue q where q.tenant_id=t and q.month=p_month)
       and not exists (select 1 from app_private.money_month_reopen r where r.tenant_id=t and r.month=p_month and r.status in ('open','closing','verification_failed'))
       and app_private.money_has_activity(t,p_month) then
      perform app_private.close_money_month(t,p_month,'backfill');
    end if;
  end if;
  return query select r.month,r.clinic_key,r.fields,r.doctor_pct,r.source,r.closed_at,r.revision,r.pending_reclose
    from public.get_money_months(array[p_month]) r;
end $function$
;

CREATE OR REPLACE FUNCTION public.fetch_entity_range_v2(p_entity text, p_from text, p_to text, p_after_date text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000, p_include_deleted boolean DEFAULT true)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_tenant uuid;
  v_lim integer := least(greatest(coalesce(p_limit,1000),1),2000);
  v_rows jsonb;
  v_more boolean;
  v_next jsonb;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'fetch_entity_range_v2: not authenticated' USING ERRCODE = '28000';
  END IF;
  v_tenant := app_private.my_tenant();
  IF v_tenant IS NULL THEN
    RETURN jsonb_build_object('error','membership_revoked','rows','[]'::jsonb,
                             'has_more',false,'next',NULL);
  END IF;
  IF p_entity IS NULL OR p_entity NOT IN ('records','prosthetics','expenses','debts','appointments') THEN
    RETURN jsonb_build_object('rows','[]'::jsonb,'has_more',false,'next',NULL);
  END IF;
  IF auth.uid() = v_tenant AND app_private.my_clinics() IS NULL THEN
  WITH page AS (
    SELECT s.*, s.payload->>'date' AS _k_date
      FROM public.sync_rows s
     WHERE s.user_id=v_tenant AND s.entity=p_entity
       AND s.payload->>'date' IS NOT NULL AND s.payload->>'date' <> ''
       AND (s.payload->>'date') >= coalesce(p_from,'')
       AND (s.payload->>'date') < coalesce(p_to,'9999-12-31')
       AND (s.payload->>'date',s.id) > (coalesce(p_after_date,''),coalesce(p_after_id,''))
       AND (coalesce(p_include_deleted,true) OR NOT s._deleted)
     ORDER BY s.payload->>'date',s.id LIMIT v_lim+1
  ), ranked AS (
    SELECT p.*,row_number() OVER (ORDER BY p._k_date,p.id) AS _k_rn FROM page p
  )
  SELECT coalesce(jsonb_agg(to_jsonb(r)-'_k_rn'-'_k_date' ORDER BY r._k_rn)
                    FILTER (WHERE r._k_rn<=v_lim),'[]'::jsonb),
         count(*)>v_lim,
         (array_agg(jsonb_build_object('date',r._k_date,'id',r.id))
            FILTER (WHERE r._k_rn=v_lim))[1]
    INTO v_rows,v_more,v_next FROM ranked r;
  ELSE
  WITH page AS (
    SELECT s.*,k.row_date AS _k_date
      FROM app_private.fetch_date_page_keys(
        p_entity, coalesce(p_from,''), coalesce(p_to,'9999-12-31'),
        coalesce(p_after_date,''), coalesce(p_after_id,''), v_lim+1,
        coalesce(p_include_deleted,true), false, NULL, false, true) k
      CROSS JOIN LATERAL (
        SELECT r.* FROM public.member_sync_rows r
         WHERE r.user_id = k.row_user_id
           AND r.entity = k.row_entity AND r.id = k.row_id
         OFFSET 0
      ) s
  ), ranked AS (
    SELECT p.*,row_number() OVER (ORDER BY p._k_date,p.id) AS _k_rn FROM page p
  )
  SELECT coalesce(jsonb_agg(to_jsonb(r)-'_k_rn'-'_k_date' ORDER BY r._k_rn)
                    FILTER (WHERE r._k_rn<=v_lim),'[]'::jsonb),
         count(*)>v_lim,
         (array_agg(jsonb_build_object('date',r._k_date,'id',r.id))
            FILTER (WHERE r._k_rn=v_lim))[1]
    INTO v_rows,v_more,v_next FROM ranked r;
  END IF;
  RETURN jsonb_build_object('rows',v_rows,'has_more',v_more,
                           'next',CASE WHEN v_more THEN v_next ELSE NULL END);
END
$function$
;

CREATE OR REPLACE FUNCTION public.fetch_entity_month(p_entity text, p_month text, p_limit integer DEFAULT 5000)
 RETURNS SETOF sync_rows
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
DECLARE
  v_lim integer := least(coalesce(p_limit, 5000), 20000);
  v_lo text;
  v_hi text;
  t uuid := app_private.my_tenant();
BEGIN
  IF p_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
     AND left(p_month, 4) <> '0000' AND p_month <> '9999-12' THEN
    v_lo := p_month;
    v_hi := to_char(to_date(p_month || '-01', 'YYYY-MM-DD') + interval '1 month', 'YYYY-MM');
  END IF;
  IF v_lo IS NOT NULL AND t=auth.uid() AND app_private.my_clinics() IS NULL THEN
    RETURN QUERY
      SELECT s.* FROM public.sync_rows s
       WHERE s.user_id=t AND s.entity=p_entity AND NOT s._deleted
         AND s.payload->>'date' IS NOT NULL
         AND s.payload->>'date' >= v_lo AND s.payload->>'date' < v_hi
         AND s.payload->>'date' LIKE p_month || '%'
       ORDER BY s.payload->>'date',s.id LIMIT v_lim;
    RETURN;
  END IF;
  RETURN QUERY
    SELECT s.*
      FROM app_private.fetch_date_page_keys(
        p_entity, v_lo, v_hi, NULL, NULL, v_lim, false,
        false, p_month, true, false, false) k
      CROSS JOIN LATERAL (
        SELECT r.* FROM public.member_sync_rows r
         WHERE r.user_id = k.row_user_id
           AND r.entity = k.row_entity AND r.id = k.row_id
         OFFSET 0
      ) s
     ORDER BY k.row_date, k.row_id;
END
$function$
;

CREATE OR REPLACE FUNCTION public.fetch_money_analysis_income_month(p_month text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 200)
 RETURNS SETOF sync_rows
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare v_tenant uuid; v_next text;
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
  return query
    select m.* from public.sync_rows s
    cross join lateral (
      select r.* from public.member_sync_rows r
       where r.user_id=v_tenant and r.entity='records' and r.id=s.id
       offset 0
    ) m
    where s.user_id=v_tenant and s.entity='records'
      and s.payload->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb)
      and (s.payload->>'incomeDate') collate "C" >= p_month collate "C"
      and (s.payload->>'incomeDate') collate "C" < v_next collate "C"
      and not (coalesce(s.payload->>'date','') collate "C" >= p_month collate "C"
        and coalesce(s.payload->>'date','') collate "C" < v_next collate "C")
      and (p_after_id is null or s.id collate "C" > p_after_id collate "C")
    order by s.id collate "C"
    limit least(greatest(coalesce(p_limit,200),1),200);
end $function$
;

CREATE OR REPLACE FUNCTION public.fetch_money_debt_references(p_debt_ids text[], p_prosthetic_ids text[], p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 200)
 RETURNS SETOF sync_rows
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_tenant uuid;
  v_limit integer := least(greatest(coalesce(p_limit,200),1),200);
begin
  if auth.uid() is null then
    raise exception 'not_authenticated' using errcode='28000';
  end if;
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    raise exception 'membership_revoked' using errcode='42501';
  end if;
  if coalesce(cardinality(p_debt_ids),0) +
      coalesce(cardinality(p_prosthetic_ids),0) > 100 then
    raise exception 'debt_reference_batch_exceeded' using errcode='22023';
  end if;
  -- Restrict candidate keys before invoking the projection. The existing
  -- member_sync_rows view enforces can_see_row + project_member_payload;
  -- preserve both, and apply LIMIT only to rows visible to this caller.
  return query
    with candidate as (
      select s.id from public.sync_rows s
       where s.user_id=v_tenant and s.entity='debts'
         and s.id=any(coalesce(p_debt_ids,'{}'::text[]))
         and (p_after_id is null or s.id collate "C" > p_after_id collate "C")
      union
      select s.id from public.sync_rows s
       where s.user_id=v_tenant and s.entity='debts'
         and s.payload->>'prostheticId'=any(coalesce(p_prosthetic_ids,'{}'::text[]))
         and (p_after_id is null or s.id collate "C" > p_after_id collate "C")
    )
    select m.* from candidate k
    cross join lateral (
      select r.* from public.member_sync_rows r
       where r.user_id=v_tenant and r.entity='debts' and r.id=k.id
       offset 0
    ) m
    order by m.id collate "C"
    limit v_limit;
end $function$
;
