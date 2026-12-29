set local lock_timeout='2s';
create or replace function public.list_patients_page(p_clinic text DEFAULT NULL::text, p_after_activity text DEFAULT NULL::text, p_after_key text DEFAULT NULL::text, p_limit integer DEFAULT 20)
returns TABLE(patient_key text, name text, file_code text, clinic_ids text[], last_activity text, registered boolean) language plpgsql stable security definer set search_path='' as $$
declare v_tenant uuid := app_private.my_tenant(); v_cl text[] := app_private.my_clinics();
        lim integer := greatest(1, least(coalesce(p_limit,20), 50));
begin
  if v_tenant is null then return; end if;
  -- عضو العيادة يرى فقط من تقاطعت clinic_ids مع عياداته (نفس قاعدة can_see_row للمرضى)
  return query
  select d.patient_key, d.display_name, d.file_code, d.clinic_ids, d.last_activity, d.registered
    from app_private.patient_directory d
   where d.tenant_id = v_tenant
     and (v_cl is null or d.clinic_ids && v_cl)
     and (p_clinic is null or p_clinic = any(d.clinic_ids))
     and (p_after_key is null
          or d.last_activity < p_after_activity
          or (d.last_activity = p_after_activity and d.patient_key > p_after_key))
   order by d.last_activity desc, d.patient_key
   limit lim;
end;
$$;

create or replace function public.search_patients_page(p_q text, p_clinic text DEFAULT NULL::text, p_after_bucket integer DEFAULT NULL::integer, p_after_name text DEFAULT NULL::text, p_after_key text DEFAULT NULL::text, p_limit integer DEFAULT 20)
returns TABLE(patient_key text, name text, file_code text, clinic_ids text[], last_activity text, bucket integer, sort_name text) language plpgsql stable security definer set search_path='' as $$
declare v_tenant uuid := app_private.my_tenant(); v_cl text[] := app_private.my_clinics();
        q text := public.norm_name(p_q); qd text := public.norm_phone(p_q); qc text := upper(btrim(coalesce(p_q,'')));
        lim integer := greatest(1, least(coalesce(p_limit,20), 50));
begin
  if v_tenant is null or char_length(btrim(coalesce(p_q,''))) < 2 then return; end if;
  perform set_config('pg_trgm.similarity_threshold', '0.35', true);
  return query
  with m as (
    select d.*,
           case when d.norm_name = q or (char_length(qd)>=3 and d.phone_norm = qd) or upper(d.file_code) = qc then 0
                when d.norm_name like q||'%' or d.norm_name like '% '||q||'%' or upper(d.file_code) like qc||'%' then 1
                when d.norm_name like '%'||q||'%' or (char_length(qd)>=3 and d.phone_norm like '%'||qd||'%') then 2
                else 3 end as b
      from app_private.patient_directory d
     where d.tenant_id = v_tenant
       and (v_cl is null or d.clinic_ids && v_cl)
       and (p_clinic is null or p_clinic = any(d.clinic_ids))
       and ( d.norm_name like '%'||q||'%'
          or (char_length(q) >= 3 and d.norm_name operator(extensions.%) q)
          or (char_length(qd) >= 3 and d.phone_norm like '%'||qd||'%')
          or (qc <> '' and upper(d.file_code) like qc||'%') )
  )
  select m.patient_key, m.display_name, m.file_code, m.clinic_ids, m.last_activity, m.b, m.norm_name
    from m
   where p_after_key is null
      or (m.b, m.norm_name collate "C", m.patient_key collate "C")
         > (p_after_bucket, p_after_name collate "C", p_after_key collate "C")
   order by m.b, m.norm_name collate "C", m.patient_key collate "C"
   limit lim;
end;
$$;

drop function app_private.visible_directory_v5(text);
create or replace function public.admin_get_config(p_key text DEFAULT NULL::text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_email text := public._admin_guard();
  v_res   jsonb;
begin
  if p_key is null then
    select coalesce(jsonb_object_agg(key, value), '{}'::jsonb) into v_res
      from app_private.config;
  else
    select value into v_res from app_private.config where key = p_key;
  end if;
  return v_res;
end;
$$;

create or replace function public.admin_set_config(p_key text, p_value jsonb)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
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

  -- These settings have distinct meanings. Keep 0 as an explicit choice.
  -- Reject negative, fractional, null and string values before any write.
  if (p_key = 'license' and p_value ? 'grace_days' and
      (jsonb_typeof(p_value->'grace_days') <> 'number' or
       p_value->>'grace_days' !~ '^[0-9]{1,8}$'))
     or (p_key = 'gate' and p_value ? 'grace_write_days' and
      (jsonb_typeof(p_value->'grace_write_days') <> 'number' or
       p_value->>'grace_write_days' !~ '^[0-9]{1,8}$')) then
    raise exception 'invalid_grace_days' using errcode = '22023';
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
$$;

CREATE OR REPLACE FUNCTION public.admin_panel_settings()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  with cfg as materialized (select public.admin_get_config(null::text) as v)
  select jsonb_build_object(
    'license', v->'license', 'trial', v->'trial', 'gate', v->'gate',
    'app_update', v->'app_update',
    'r2', jsonb_build_object('configured',
      coalesce(v#>>'{r2,account_id}', '') <> '' and
      coalesce(v#>>'{r2,api_token}', '') <> '')
  ) from cfg
$function$
;
notify pgrst,'reload schema';
