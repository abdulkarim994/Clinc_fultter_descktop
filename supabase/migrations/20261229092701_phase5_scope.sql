set local lock_timeout='2s';
-- A directory row is a tenant-wide aggregate. Never infer a member's
-- visibility, last activity or searchable contact from this aggregate.
create or replace function app_private.visible_directory_v5(p_clinic text)
returns table(patient_key text, display_name text, file_code text, clinic_ids text[],
  last_activity text, registered boolean, norm_name text, phone_norm text)
language sql stable security invoker set search_path='' as $member$
  with scope as materialized (
    select app_private.my_tenant() tenant, app_private.my_clinics() allowed,
      app_private.member_has_permission('patients_records') clinical,
      app_private.member_has_permission('finance') finance
  ), activity as (
    select app_private.patient_key_of(s.entity,s.id,s.payload) k, s.clinic_id,
      coalesce(left(s.payload->>'date',10),'') dt,
      coalesce(nullif(btrim(s.payload->>'patient_name'),''),btrim(s.payload->>'name')) nm
    from scope a join public.sync_rows s on s.user_id=a.tenant
     where not s._deleted and s.clinic_id=any(a.allowed)
       and (p_clinic is null or p_clinic=s.clinic_id)
       and (s.entity in ('appointments','queue_patients','patients')
         or (a.clinical and s.entity in ('records','prosthetics'))
         or (a.finance and s.entity='debts'))
  ), grouped as (
    select k, array_agg(distinct clinic_id order by clinic_id) ids,max(dt) dt,
      max(nm) visible_name
    from activity where k is not null group by k
  ), projected as (
    select g.*,p.id,coalesce(nullif(btrim(p.payload->>'name'),''),g.visible_name) nm,
      coalesce(p.payload->>'file_code','') fc, p.payload->>'phone' ph
    from grouped g cross join scope a left join public.sync_rows p
      on p.user_id=a.tenant and p.entity='patients' and p.id=g.k and not p._deleted
     and g.k not like 'n:%'
     and app_private.can_see_row(p.entity,p.id,p.clinic_id,p.payload)
  )
  select k,nm,fc,ids,dt,id is not null,public.norm_name(nm),public.norm_phone(ph)
    from projected where nullif(btrim(nm),'') is not null
$member$;
revoke all on function app_private.visible_directory_v5(text) from public,anon,authenticated;

create or replace function public.list_patients_page(p_clinic text DEFAULT NULL::text, p_after_activity text DEFAULT NULL::text, p_after_key text DEFAULT NULL::text, p_limit integer DEFAULT 20)
returns TABLE(patient_key text, name text, file_code text, clinic_ids text[], last_activity text, registered boolean) language plpgsql stable security definer set search_path='' as $$
declare v_tenant uuid := app_private.my_tenant(); v_cl text[] := app_private.my_clinics();
        lim integer := greatest(1, least(coalesce(p_limit,20), 50));
begin
  if v_tenant is null then return; end if;
  -- عضو العيادة يرى فقط من تقاطعت clinic_ids مع عياداته (نفس قاعدة can_see_row للمرضى)
  if v_cl is not null then
    return query
    select d.patient_key, d.display_name, d.file_code, d.clinic_ids, d.last_activity, d.registered
      from app_private.visible_directory_v5(p_clinic) d
     where (p_after_key is null
            or d.last_activity < p_after_activity
            or (d.last_activity = p_after_activity and d.patient_key > p_after_key))
     order by d.last_activity desc, d.patient_key
     limit lim;
    return;
  end if;
  return query
  select d.patient_key, d.display_name, d.file_code, d.clinic_ids, d.last_activity, d.registered
    from app_private.patient_directory d
   where d.tenant_id = v_tenant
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
  if v_cl is not null then
    return query
    with m as (
      select d.*,
             case when d.norm_name = q or (char_length(qd)>=3 and d.phone_norm = qd) or upper(d.file_code) = qc then 0
                  when d.norm_name like q||'%' or d.norm_name like '% '||q||'%' or upper(d.file_code) like qc||'%' then 1
                  when d.norm_name like '%'||q||'%' or (char_length(qd)>=3 and d.phone_norm like '%'||qd||'%') then 2
                  else 3 end as b
        from app_private.visible_directory_v5(p_clinic) d
       where ( d.norm_name like '%'||q||'%'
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
    return;
  end if;
  return query
  with m as (
    select d.*,
           case when d.norm_name = q or (char_length(qd)>=3 and d.phone_norm = qd) or upper(d.file_code) = qc then 0
                when d.norm_name like q||'%' or d.norm_name like '% '||q||'%' or upper(d.file_code) like qc||'%' then 1
                when d.norm_name like '%'||q||'%' or (char_length(qd)>=3 and d.phone_norm like '%'||qd||'%') then 2
                else 3 end as b
      from app_private.patient_directory d
     where d.tenant_id = v_tenant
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

-- Legacy admin RPCs must also keep R2 credentials server-side.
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
  if p_key is null then
    v_res := jsonb_set(v_res,'{r2}',jsonb_build_object('configured',
      coalesce(v_res#>>'{r2,account_id}','')<>'' and coalesce(v_res#>>'{r2,api_token}','')<>''));
  elsif p_key='r2' then
    v_res := jsonb_build_object('configured',
      coalesce(v_res->>'account_id','')<>'' and coalesce(v_res->>'api_token','')<>'');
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
  if p_key='r2' then
    return jsonb_build_object('configured',
      coalesce(v_res->>'account_id','')<>'' and coalesce(v_res->>'api_token','')<>'');
  end if;
  return v_res;
end;
$$;

create or replace function public.admin_panel_settings() returns jsonb
language sql stable security invoker set search_path='' as $$
  with cfg as materialized (select public.admin_get_config(null::text) as v)
  select jsonb_build_object('license',v->'license','trial',v->'trial','gate',v->'gate',
    'app_update',v->'app_update','r2',v->'r2') from cfg
$$;
notify pgrst,'reload schema';
