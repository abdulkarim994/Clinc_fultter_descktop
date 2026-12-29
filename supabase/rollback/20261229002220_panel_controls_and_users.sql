set local lock_timeout = '3s';
CREATE OR REPLACE FUNCTION public.admin_users_page(p_limit integer, p_offset integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_email  text := public._admin_guard();  -- raises unless admin
  v_limit  int  := least(greatest(coalesce(p_limit, 50), 1), 200);
  v_offset int  := greatest(coalesce(p_offset, 0), 0);
  v_total  int;
  v_rows   jsonb;
begin
  select count(*) into v_total from public.profiles;

  -- م346 — الصفُّ من المساعد المشترك نفسِه الذي تعتمده admin_user_row، فلا
  -- ينحرف شكلُ الصفحة عن شكل الصفِّ الواحد أبداً.
  select coalesce(jsonb_agg(r.j), '[]'::jsonb) into v_rows
  from (
    select public._user_row_json(pr.id) as j
    from public.profiles pr
    order by pr.created_at asc
    limit v_limit offset v_offset
  ) r;

  return jsonb_build_object(
    'total',  v_total,
    'limit',  v_limit,
    'offset', v_offset,
    'rows',   v_rows
  );
end;
$function$
;

CREATE OR REPLACE FUNCTION public.admin_set_config(p_key text, p_value jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_actor uuid := (select auth.uid());
  v_email text := public._admin_guard();
  v_res   jsonb;
begin
  if p_key not in ('gate','trial','r2','license','app_update') then
    raise exception 'unknown config key: %', p_key using errcode = 'P0001';
  end if;
  if p_value is null or jsonb_typeof(p_value) <> 'object' then
    raise exception 'value must be a json object' using errcode = 'P0001';
  end if;

  insert into app_private.config (key, value, updated_at)
  values (p_key, p_value, now())
  on conflict (key) do update set
    value = app_private.config.value || excluded.value,  -- merge patch onto existing
    updated_at = now()
  returning value into v_res;

  -- Never log secrets: redact r2 token in the audit detail.
  insert into public.admin_audit (actor, actor_email, action, detail)
  values (v_actor, v_email, 'set_config',
          jsonb_build_object('key', p_key,
            'value', case when p_key = 'r2'
                          then (p_value - 'api_token') || jsonb_build_object('api_token','***')
                          else p_value end));
  return v_res;
end;
$function$
;

drop function if exists public.admin_panel_settings();
notify pgrst, 'reload schema';
