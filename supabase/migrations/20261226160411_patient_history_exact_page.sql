set local lock_timeout='3s';
CREATE OR REPLACE FUNCTION public.fetch_patient_history_v2(p_key text, p_name text, p_after_txid bigint DEFAULT NULL::bigint, p_after_entity text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 1000)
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
  v_key     text := nullif(trim(coalesce(p_key, '')), '');
  v_nm      text := nullif(trim(coalesce(p_name, '')), '');
  v_ae      text := coalesce(p_after_entity, '');
  v_ai      text := coalesce(p_after_id, '');
  v_rows    jsonb;
  v_more    boolean;
  v_next    jsonb;
begin
  if auth.uid() is null then
    raise exception 'fetch_patient_history_v2: not authenticated' using errcode = '28000';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error', 'membership_revoked', 'rows', '[]'::jsonb,
                              'has_more', false, 'next', null);
  end if;
  if v_key is null and v_nm is null then
    return jsonb_build_object('rows', '[]'::jsonb, 'has_more', false, 'next', null);
  end if;
  v_clinics := app_private.my_clinics();

  -- Owner-only, exact registry key. Select index keys before reading JSON.
  -- Include deletion markers so an outdated device cannot revive a visit.
  if v_key is not null and v_nm is null
     and v_tenant = auth.uid() and v_clinics is null then
    with candidates as (
      select s.txid, s.entity, s.id
        from public.sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients' and s.id = v_key
         and (p_after_txid is null or
              (s.txid,s.entity,s.id) > (p_after_txid,v_ae,v_ai))
      union all
      select x.txid, x.entity, x.id
        from unnest(array['records','prosthetics','debts','appointments',
                          'xrays','queue_patients']) e(ent)
        cross join lateral (
          select s.txid, s.entity, s.id from public.sync_rows s
           where s.user_id = v_tenant and s.entity = e.ent
             and nullif(trim(s.payload->>'patient_id'), '') = v_key
             and (p_after_txid is null or
                  (s.txid,s.entity,s.id) > (p_after_txid,v_ae,v_ai))
           order by s.txid,s.id limit v_lim + 1
        ) x
    ), page as materialized (
      select c.txid,c.entity,c.id,
             row_number() over (order by c.txid,c.entity,c.id) as rn
        from candidates c order by c.txid,c.entity,c.id limit v_lim + 1
    )
    select coalesce(jsonb_agg(to_jsonb(r) order by p.rn)
                    filter (where p.rn <= v_lim), '[]'::jsonb),
           count(*) > v_lim,
           (array_agg(jsonb_build_object('txid',p.txid,'entity',p.entity,'id',p.id))
              filter (where p.rn = v_lim))[1]
      into v_rows,v_more,v_next
      from page p cross join lateral (
        select s.user_id,s.entity,s.id,coalesce(s.payload,'{}'::jsonb) payload,
               s.clinic_id,s._hlc,s._deleted,s._origin,s.server_seq,s.updated_at,s.txid
          from public.sync_rows s
         where s.user_id = v_tenant and s.entity = p.entity and s.id = p.id
         offset 0
      ) r;
    return jsonb_build_object('rows',v_rows,'has_more',v_more,
                              'next',case when v_more then v_next else null end);
  end if;

  -- M4: كلُّ OR مفصولٌ إلى فروع UNION ALL **مفصولةِ المجموعات** (لا تكرار): كلُّ فرعٍ يطابق فهرسه
  -- الجزئيّ ويتوقّف عند LIMIT بترتيب (txid, id). الفرعُ الثاني يستثني ما طابقه الأوّل
  -- (`v_key is null or … is distinct from v_key`) فلا صفَّ يظهر مرّتين؛ وranked يحذف أيَّ تكرارٍ
  -- متبقٍّ بـ (entity, id) احتياطاً (dedupe by id).
  with page as (
    (select s.*
        from public.member_sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients'
         and s.id = v_key
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
         and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    (select s.*
        from public.member_sync_rows s
       where s.user_id = v_tenant and s.entity = 'patients'
         and (v_key is null or s.id <> v_key)
         and nullif(trim(s.payload ->> 'name'), '') = v_nm
         and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and ('patients' > v_ae or ('patients' = v_ae and s.id > v_ai))))
         and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
       order by s.txid, s.id
       limit v_lim + 1)
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from public.member_sync_rows s
        where s.user_id = v_tenant
          and s.entity = e.ent
          and nullif(trim(s.payload ->> 'patient_id'), '') = v_key
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
          and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
    union all
    select l.*
      from unnest(array['records', 'prosthetics', 'debts', 'appointments',
                        'xrays', 'queue_patients']) as e(ent)
     cross join lateral (
       select s.*
         from public.member_sync_rows s
        where s.user_id = v_tenant
          and s.entity = e.ent
          and nullif(trim(s.payload ->> 'patient_name'), '') = v_nm
          and (v_key is null
               or nullif(trim(s.payload ->> 'patient_id'), '') is distinct from v_key)
          and (p_after_txid is null or s.txid > p_after_txid
              or (s.txid = p_after_txid
                  and (e.ent > v_ae or (e.ent = v_ae and s.id > v_ai))))
          and (v_clinics is null
              or (s.entity <> 'settings' and s.clinic_id = any (v_clinics))
              or app_private.can_see_row(s.entity, s.id, s.clinic_id, s.payload))
        order by s.txid, s.id
        limit v_lim + 1
     ) l
  ),
  dedup as (
    select distinct on (p.entity, p.id) p.* from page p
     order by p.entity, p.id
  ),
  ranked as (
    select p.*, row_number() over (order by p.txid, p.entity, p.id) as _k_rn
      from dedup p
  )
  select coalesce(jsonb_agg(to_jsonb(r) - '_k_rn' order by r._k_rn)
                    filter (where r._k_rn <= v_lim), '[]'::jsonb),
         count(*) > v_lim,
         (array_agg(jsonb_build_object('txid', r.txid, 'entity', r.entity, 'id', r.id))
            filter (where r._k_rn = v_lim))[1]
    into v_rows, v_more, v_next
    from ranked r
   where r._k_rn <= v_lim + 1;

  return jsonb_build_object('rows', v_rows, 'has_more', v_more,
                            'next', case when v_more then v_next else null end);
end
$function$;
