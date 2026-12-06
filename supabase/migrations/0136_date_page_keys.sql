-- 0136: bounded, authorized date keys for the existing INVOKER RPCs.
-- JSON extraction cannot be pushed through RLS into expression-index bounds.
-- This private helper selects keys only; the public readers still rejoin sync_rows
-- as INVOKER, so RLS remains a second check on every returned full row.
CREATE OR REPLACE FUNCTION app_private.fetch_date_page_keys(
  p_entity text,
  p_from text,
  p_to text,
  p_after_date text,
  p_after_id text,
  p_limit integer,
  p_include_deleted boolean,
  p_to_inclusive boolean DEFAULT false,
  p_prefix text DEFAULT NULL,
  p_match_prefix boolean DEFAULT false,
  p_nonempty_date boolean DEFAULT true,
  p_force_visibility boolean DEFAULT true
)
RETURNS TABLE(row_user_id uuid, row_entity text, row_id text, row_date text)
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = ''
SET enable_sort = off
AS $function$
DECLARE
  v_tenant uuid := app_private.my_tenant();
  v_clinics text[];
  v_limit integer := least(coalesce(p_limit, 20001), 20001);
  v_sql text;
BEGIN
  -- Preserve the legacy month RPC's negative-LIMIT error, including no-session calls.
  IF v_limit < 0 THEN
    RAISE EXCEPTION 'LIMIT must not be negative' USING ERRCODE = '2201W';
  END IF;
  IF v_tenant IS NULL OR v_limit = 0 THEN
    RETURN;
  END IF;
  v_clinics := app_private.my_clinics();

  -- Only fixed SQL fragments are concatenated. Caller values are bound with USING.
  -- EXECUTE replans each bounded page, avoiding a generic plan that cannot resolve
  -- optional bounds and chooses a whole-tenant scan after repeated calls.
  v_sql := 'SELECT s.user_id, s.entity, s.id, s.payload->>''date''
              FROM public.sync_rows s
             WHERE s.user_id = $1 AND s.entity = $2
               AND s.payload->>''date'' IS NOT NULL';
  IF NOT coalesce(p_include_deleted, true) THEN
    v_sql := v_sql || ' AND NOT s._deleted';
  END IF;
  IF coalesce(p_nonempty_date, true) THEN
    v_sql := v_sql || ' AND s.payload->>''date'' <> ''''';
  END IF;
  IF p_from IS NOT NULL THEN
    v_sql := v_sql || ' AND s.payload->>''date'' >= $3';
  END IF;
  IF p_to IS NOT NULL THEN
    v_sql := v_sql || CASE WHEN coalesce(p_to_inclusive, false)
      THEN ' AND s.payload->>''date'' <= $4'
      ELSE ' AND s.payload->>''date'' < $4' END;
  END IF;
  IF p_after_date IS NOT NULL THEN
    v_sql := v_sql || ' AND (s.payload->>''date'', s.id) > ($5, $6)';
  END IF;
  IF coalesce(p_match_prefix, false) THEN
    v_sql := v_sql || ' AND s.payload->>''date'' LIKE $8 || ''%''';
  END IF;
  IF v_clinics IS NOT NULL AND
     (coalesce(p_force_visibility, true)
      OR current_setting('role', true) IS DISTINCT FROM 'service_role') THEN
    -- Exact current SELECT policy, including shared patients and special settings.
    v_sql := v_sql || ' AND app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload)';
  END IF;
  v_sql := v_sql || ' ORDER BY s.payload->>''date'', s.id LIMIT $7';
  RETURN QUERY EXECUTE v_sql
    USING v_tenant, p_entity, p_from, p_to, p_after_date,
          coalesce(p_after_id, ''), v_limit, p_prefix;
END
$function$;
REVOKE ALL ON FUNCTION app_private.fetch_date_page_keys(
  text,text,text,text,text,integer,boolean,boolean,text,boolean,boolean,boolean)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION app_private.fetch_date_page_keys(
  text,text,text,text,text,integer,boolean,boolean,text,boolean,boolean,boolean)
  TO authenticated, service_role;
COMMENT ON FUNCTION app_private.fetch_date_page_keys(
  text,text,text,text,text,integer,boolean,boolean,text,boolean,boolean,boolean)
  IS '0136: private authorized date-page keys only; tenant from JWT helpers, exact clinic visibility before LIMIT; public INVOKER readers retain RLS.';
