-- 0137: fetch only authorized indexed date keys, then recheck full rows under RLS.
-- Public signatures, ordering/cursors, limits, ACLs and INVOKER security are retained.
-- OFFSET 0 keeps each full-row lookup bounded by the composite primary key.
-- Depends on 0136_date_page_keys.sql. No table data or RLS policy is changed.
SET lock_timeout = '5s';

CREATE OR REPLACE FUNCTION public.fetch_entity_month(p_entity text, p_month text, p_limit integer DEFAULT 5000)
RETURNS SETOF public.sync_rows
LANGUAGE plpgsql STABLE SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_lim integer := least(coalesce(p_limit, 5000), 20000);
  v_lo text;
  v_hi text;
BEGIN
  IF p_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
     AND left(p_month, 4) <> '0000' AND p_month <> '9999-12' THEN
    v_lo := p_month;
    v_hi := to_char(to_date(p_month || '-01', 'YYYY-MM-DD') + interval '1 month', 'YYYY-MM');
  END IF;
  RETURN QUERY
    SELECT s.*
      FROM app_private.fetch_date_page_keys(
        p_entity, v_lo, v_hi, NULL, NULL, v_lim, false,
        false, p_month, true, false, false) k
      CROSS JOIN LATERAL (
        SELECT r.* FROM public.sync_rows r
         WHERE r.user_id = k.row_user_id
           AND r.entity = k.row_entity AND r.id = k.row_id
         OFFSET 0
      ) s
     ORDER BY k.row_date, k.row_id;
END
$function$;

CREATE OR REPLACE FUNCTION public.fetch_entity_range(
  p_entity text, p_from text, p_to text,
  p_after_date text DEFAULT NULL, p_after_id text DEFAULT NULL,
  p_limit integer DEFAULT 1000)
RETURNS SETOF public.sync_rows
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path = ''
AS $function$
  SELECT s.*
    FROM app_private.fetch_date_page_keys(
      CASE WHEN p_entity IN ('records','prosthetics','expenses','debts','appointments')
           THEN p_entity ELSE NULL END,
      coalesce(p_from,''), coalesce(p_to,'9999-12-31'),
      p_after_date, p_after_id,
      greatest(1,least(coalesce(p_limit,1000),2000)), true,
      true, NULL, false, true, false) k
    CROSS JOIN LATERAL (
      SELECT r.* FROM public.sync_rows r
       WHERE r.user_id = k.row_user_id
         AND r.entity = k.row_entity AND r.id = k.row_id
       OFFSET 0
    ) s
   ORDER BY k.row_date,k.row_id;
$function$;

CREATE OR REPLACE FUNCTION public.fetch_entity_range_v2(
  p_entity text, p_from text, p_to text,
  p_after_date text DEFAULT NULL, p_after_id text DEFAULT NULL,
  p_limit integer DEFAULT 1000, p_include_deleted boolean DEFAULT true)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER
SET search_path = ''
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
  WITH page AS (
    SELECT s.*,k.row_date AS _k_date
      FROM app_private.fetch_date_page_keys(
        p_entity, coalesce(p_from,''), coalesce(p_to,'9999-12-31'),
        coalesce(p_after_date,''), coalesce(p_after_id,''), v_lim+1,
        coalesce(p_include_deleted,true), false, NULL, false, true) k
      CROSS JOIN LATERAL (
        SELECT r.* FROM public.sync_rows r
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
  RETURN jsonb_build_object('rows',v_rows,'has_more',v_more,
                           'next',CASE WHEN v_more THEN v_next ELSE NULL END);
END
$function$;

RESET lock_timeout;
