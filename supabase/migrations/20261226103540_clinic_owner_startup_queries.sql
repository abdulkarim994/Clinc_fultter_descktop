set local lock_timeout = '3s';
CREATE OR REPLACE FUNCTION public.bootstrap_window(p_since date, p_phase integer DEFAULT 0, p_after_a text DEFAULT NULL::text, p_after_b text DEFAULT NULL::text, p_hw bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 1000, p_appt_since date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_tenant  uuid;
  v_clinics text[];
  v_lim     integer := least(greatest(coalesce(p_limit, 1000), 1), 2000);
  v_phase   integer := coalesce(p_phase, 0);
  v_since   text;
  v_hw      bigint;
  v_maxtx   bigint;
  v_maxseq  bigint;
  v_maxfc   bigint;
  v_filter  constant text :=
    ' and ($6 is null or (s.entity <> ''settings'' and s.clinic_id = any ($6))
            or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))';
  v_inner   text;
  v_ent     text;
  v_proj    text;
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
  if v_phase < 0 or v_phase > 13 then
    raise exception 'bootstrap_window: bad phase %', v_phase using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'has_more', false, 'next', null,
                              'high_water', coalesce(p_hw, 0), 'max_file_seq', null);
  end if;
  v_clinics := app_private.my_clinics();

  v_hw := coalesce(p_hw, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);
  if p_hw is null and auth.uid() = v_tenant and v_clinics is null then
    select s.txid, s.server_seq into v_maxtx, v_maxseq
      from public.sync_rows s where s.user_id = v_tenant
     order by s.txid desc, s.server_seq desc limit 1;
  elsif p_hw is null then
    select s.txid, s.server_seq into v_maxtx, v_maxseq
      from public.member_sync_rows s
     where s.user_id = v_tenant
       and (v_clinics is null
            or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
            or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
     order by s.txid desc, s.server_seq desc
     limit 1;
  end if;

  if v_phase = 0 and p_after_a is null and p_after_b is null then
    select max((substring(upper(btrim(coalesce(s.payload ->> 'file_code', ''))) from '([0-9]{1,9})'))::bigint)
      into v_maxfc
      from public.member_sync_rows s
     where s.user_id = v_tenant
       and s.entity = 'patients'
       and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") ~>~ '';
  end if;

  v_since := to_char(case when v_phase = 6 then coalesce(p_appt_since, p_since) else p_since end,
                     'YYYY-MM-DD');

  if v_phase = 0 then
    -- T2 النظيف بلا تكرار: نجمع المعرّفات المؤهَّلة عبر UNION (فهرسياً) ثم keyset على id وحده.
    v_inner := format($q$
      with
      refs_raw as (
        select nullif(trim(r.payload ->> 'patient_id'), '')   as k_id,
               nullif(trim(r.payload ->> 'patient_name'), '') as k_nm,
               nullif(trim(r.payload ->> 'name'), '')         as k_n2
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'records' and not r._deleted
           and (r.payload ->> 'date') >= $2 collate "C"
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'prosthetics' and not r._deleted
           and (r.payload ->> 'date') >= $2 collate "C"
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'appointments' and not r._deleted
           and (r.payload ->> 'date') >= $7 collate "C"
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'debts' and not r._deleted
           and (r.payload ->> 'date') >= $2 collate "C"
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and r.entity = 'debts' and not r._deleted
           and public.debt_is_open(r.payload)
        union all
        select nullif(trim(r.payload ->> 'patient_id'), ''),
               nullif(trim(r.payload ->> 'patient_name'), ''),
               nullif(trim(r.payload ->> 'name'), '')
          from public.member_sync_rows r
         where r.user_id = $1 and not r._deleted
           and coalesce(r.payload ->> 'date', '') = ''
           and r.entity in ('records', 'prosthetics', 'appointments', 'debts')
      ),
      refs as materialized (
        select k_id, k_nm, k_n2 from refs_raw
      ),
      ref_ids as materialized (
        select distinct k_id as pid from refs where k_id is not null
      ),
      ref_names as materialized (
        select k_nm as pnm from refs where k_nm is not null
        union
        select k_n2 as pnm from refs where k_n2 is not null
      ),
      raw_ids as (
        select s.id
          from public.member_sync_rows s
         where s.user_id = $1 and s.entity = 'patients' and not s._deleted
           and s.updated_at >= now() - interval '30 days'
           and s.id > coalesce($4, '')
        union
        select s.id
          from public.member_sync_rows s
          join ref_ids ri on ri.pid = s.id
         where s.user_id = $1 and s.entity = 'patients' and not s._deleted
           and s.id > coalesce($4, '')
        union
        select s.id
          from public.member_sync_rows s
          join ref_names rn on rn.pnm = nullif(trim(s.payload ->> 'name'), '')
         where s.user_id = $1 and s.entity = 'patients' and not s._deleted
           and s.id > coalesce($4, '')
      )
      select s.*, ''::text as _ka, s.id as _kb
        from public.member_sync_rows s
        join raw_ids p on p.id = s.id
       where s.user_id = $1 and s.entity = 'patients' and not s._deleted
         %1$s
       order by s.id
       limit $5
    $q$, v_filter);
  elsif v_phase in (1, 2) then
    v_ent := (array['patients', 'settings', 'employees'])[v_phase + 1];
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = %L and not s._deleted
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_ent, v_filter);
  elsif v_phase between 3 and 8 then
    v_ent := (array['records', 'prosthetics', 'expenses', 'appointments', 'debts',
                    'queue_patients'])[v_phase - 2];
    v_inner := format(
      'select s.*, (s.payload ->> ''date'') as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = %L and not s._deleted
          and (s.payload ->> ''date'') >= $2 collate "C"
          and (((s.payload ->> ''date'') collate "C") > (coalesce($3, '''') collate "C")
               or (((s.payload ->> ''date'') collate "C") = (coalesce($3, '''') collate "C")
                   and s.id > coalesce($4, ''''))) %s
        order by (s.payload ->> ''date'') collate "C", s.id limit $5', v_ent, v_filter);
  elsif v_phase = 9 then
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = ''debts'' and not s._deleted
          and public.debt_is_open(s.payload)
          and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2 collate "C")
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_filter);
  elsif v_phase = 10 then
    v_inner :=
      'select l.*, d.id as _ka, l.id as _kb
         from public.member_sync_rows d
        cross join lateral (
          select s.* from public.member_sync_rows s
           where s.user_id = $1 and s.entity = ''records'' and not s._deleted
             and (s.payload ->> ''debtId'') = d.id
             and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2 collate "C")' || v_filter || '
        ) l
        where d.user_id = $1 and d.entity = ''debts'' and not d._deleted
          and public.debt_is_open(d.payload)
          and d.id >= coalesce($3, '''')
          and (d.id, l.id) > (coalesce($3, ''''), coalesce($4, ''''))
        order by d.id, l.id limit $5';
  elsif v_phase = 12 then
    v_inner := format(
      'select s.*, s.entity as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and not s._deleted
          and coalesce(s.payload ->> ''date'', '''') = ''''
          and s.entity in (''records'', ''prosthetics'', ''expenses'', ''appointments'',
                           ''debts'', ''queue_patients'')
          and (s.entity, s.id) > (coalesce($3, ''''), coalesce($4, '''')) %s
        order by s.entity, s.id limit $5', v_filter);
  elsif v_phase = 13 then
    -- مرحلة 13: بياناتُ xrays الوصفية الخفيفة (تجريد thumbnail_data المضمَّنة)
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = ''xrays'' and not s._deleted
          and s.id > coalesce($4, '''') %s
        order by s.id limit $5', v_filter);
  else
    v_inner := format(
      'select s.*, ''''::text as _ka, s.id as _kb from public.member_sync_rows s
        where s.user_id = $1 and s.entity = ''prosthetics'' and not s._deleted
          and s.id > coalesce($4, '''')
          and ((s.payload ->> ''date'') is null or (s.payload ->> ''date'') < $2 collate "C")
          and s.id in (select d.payload ->> ''prostheticId'' from public.member_sync_rows d
                        where d.user_id = $1 and d.entity = ''debts'' and not d._deleted
                          and public.debt_is_open(d.payload)
                          and (d.payload ->> ''prostheticId'') is not null) %s
        order by s.id limit $5', v_filter);
  end if;

  -- Only the unrestricted tenant owner has an identity projection.
  -- Every source is bound to the server-derived tenant, never a client ID.
  -- The inner SQL contains only constant templates. User values stay in USING.
  if auth.uid() = v_tenant and v_clinics is null then
    v_inner := replace(v_inner, 'public.member_sync_rows',
      '(select user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin, server_seq, updated_at, txid
          from public.sync_rows where user_id = $1)');
  end if;

  if v_phase = 13 then
    v_proj := 'jsonb_set(to_jsonb(r) - ''_ka'' - ''_kb'' - ''_k_rn'', ''{payload}'', coalesce(r.payload, ''{}''::jsonb) - ''thumbnail_data'')';
  else
    v_proj := 'to_jsonb(r) - ''_ka'' - ''_kb'' - ''_k_rn''';
  end if;

  execute format(
    'select coalesce(jsonb_agg((%3$s) order by r._k_rn)
                       filter (where r._k_rn <= %1$s), ''[]''::jsonb),
            count(*) > %1$s,
            (array_agg(jsonb_build_object(''a'', r._ka, ''b'', r._kb))
               filter (where r._k_rn = %1$s))[1]
       from (select q.*, row_number() over (order by q._ka, q._kb) as _k_rn
               from (%2$s) q) r', v_lim, v_inner, v_proj)
    into v_rows, v_more, v_last
    using v_tenant, v_since, p_after_a, p_after_b, v_lim + 1, v_clinics,
          to_char(coalesce(p_appt_since, p_since), 'YYYY-MM-DD');

  if v_more then
    v_next := jsonb_build_object('phase', v_phase, 'a', v_last -> 'a', 'b', v_last -> 'b');
  elsif v_phase < 13 then
    v_next := jsonb_build_object('phase', v_phase + 1, 'a', null, 'b', null);
  else
    v_next := null;
  end if;

  return jsonb_build_object('rows', v_rows, 'has_more', v_next is not null, 'next', v_next,
                            'high_water', v_hw, 'max_txid', v_maxtx, 'max_server_seq', v_maxseq,
                            'max_file_seq', v_maxfc);
end
$function$
;

CREATE OR REPLACE FUNCTION public.pull_changes_v2(p_lower bigint DEFAULT 0, p_page_txid bigint DEFAULT NULL::bigint, p_page_seq bigint DEFAULT 0, p_upto bigint DEFAULT NULL::bigint, p_limit integer DEFAULT 500)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  v_tenant      uuid;
  v_clinics     text[];
  v_safe        bigint;
  v_rows        jsonb;
  v_hor         bigint;
  v_horizon     bigint;
  v_seq_horizon bigint;
  v_lim         integer := least(greatest(coalesce(p_limit, 500), 1), 2000);
begin
  if auth.uid() is null then raise exception 'pull_changes: not authenticated'; end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'safe', coalesce(p_lower, 0), 'archive_horizon', 0,
                              'seq_horizon', 0);
  end if;
  v_clinics := app_private.my_clinics();
  v_safe := coalesce(p_upto, pg_snapshot_xmin(pg_current_snapshot())::text::bigint);

  if auth.uid() = v_tenant and v_clinics is null then
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin, server_seq, updated_at, txid
          from public.sync_rows
         where user_id = v_tenant
           and txid >= greatest(coalesce(p_lower, 0), p_page_txid) and txid < v_safe
           and (p_page_txid is null or (txid,server_seq) > (p_page_txid,coalesce(p_page_seq,0)))
         order by txid, server_seq limit v_lim
      ) t;
  elsif p_page_txid is null then
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid, t.server_seq), '[]'::jsonb)
      into v_rows
      from (
        select * from public.member_sync_rows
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
        select * from public.member_sync_rows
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

  select coalesce(min(cursor_txid), 0)
    into v_horizon
    from public.device_sync_state
   where user_id = v_tenant
     and last_seen_at > now() - interval '180 days';

  if v_horizon > 0 and auth.uid() = v_tenant and v_clinics is null then
    select coalesce((
      select s.server_seq from public.sync_rows s
       where s.user_id = v_tenant and s.txid < v_horizon
       order by s.txid desc, s.server_seq desc limit 1
    ), 0) into v_seq_horizon;
  elsif v_horizon > 0 then
    select coalesce((
      select s.server_seq
        from public.member_sync_rows s
       where s.user_id = v_tenant
         and s.txid < v_horizon
       order by s.txid desc, s.server_seq desc
       limit 1
    ), 0) into v_seq_horizon;
  else
    v_seq_horizon := 0;
  end if;

  return jsonb_build_object(
    'rows',            v_rows,
    'safe',            v_safe,
    'archive_horizon', coalesce(v_hor, 0),
    'horizon',         v_horizon,
    'seq_horizon',     v_seq_horizon
  );
end
$function$
;
