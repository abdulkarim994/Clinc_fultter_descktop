-- Additive exact-registry-ID per-section read API. No data migration.
-- Legacy records without an explicit patient_id are deliberately not assigned
-- to a same-name patient; the page reports unresolved identity, not completeness.
-- Uses the tombstone-inclusive idx_sync_rows_history_patient_key (0139).
begin;
set local lock_timeout = '3s';

create or replace function public.fetch_patient_section_page(
    p_patient_id text,
    p_entity text,
    p_clinic_id text default null,
    p_after_txid bigint default null,
    p_after_id text default null,
    p_limit integer default 20)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $fn$
declare
  v_tenant uuid;
  v_clinics text[];
  v_key text := nullif(trim(coalesce(p_patient_id,'')), '');
  v_clinic text := nullif(trim(coalesce(p_clinic_id,'')), '');
  v_name text;
  v_limit integer := least(greatest(coalesce(p_limit,20),1),100);
  v_rows jsonb;
  v_more boolean;
  v_next jsonb;
  v_unlinked boolean;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;
  if p_entity is null or p_entity not in ('records','prosthetics','debts','appointments','xrays') then
    raise exception 'invalid_patient_section' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    raise exception 'membership_revoked' using errcode = '42501';
  end if;
  v_clinics := app_private.my_clinics();
  if not app_private.member_has_permission('patients_records')
    or (p_entity='debts' and not app_private.member_has_permission('finance'))
    or (p_entity='xrays' and v_clinics is not null)
    or (v_clinic is not null and v_clinics is not null and not(v_clinic=any(v_clinics))) then
    raise exception 'patient_section_forbidden' using errcode = '42501';
  end if;
  if v_key is null or (p_after_txid is null) <> (p_after_id is null)
      or (p_after_id is not null and p_after_id = '') then
    raise exception 'invalid_patient_section_cursor' using errcode = '22023';
  end if;

  -- Registry verification is mandatory. Do not infer ID from a display name
  -- or disclose whether a registry record exists outside the caller's grants.
  select nullif(trim(s.payload->>'name'),'') into v_name
  from public.sync_rows s
  where s.user_id = v_tenant and s.entity = 'patients' and s.id = v_key
    and not s._deleted
    and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload);
  if not found then
    raise exception 'patient_registry_unavailable' using errcode = '42501';
  end if;

  -- Definer deliberately uses raw indexed expressions for the page selection,
  -- with the same tenant, clinic, visibility and payload projection boundary as
  -- member_sync_rows (0143, 0146). Visibility is enforced *before* LIMIT.
  with page as materialized (
    select s.user_id,s.entity,s.id,s.payload,s.clinic_id,s._hlc,s._deleted,
      s._origin,s.server_seq,s.updated_at,s.txid
    from public.sync_rows s
    where s.user_id = v_tenant and s.entity = p_entity
      and nullif(trim(s.payload->>'patient_id'),'') = v_key
      and (v_clinic is null or s.clinic_id = v_clinic)
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
      and (p_after_txid is null or (s.txid,s.id collate "C") > (p_after_txid,p_after_id collate "C"))
    order by s.txid,s.id collate "C"
    limit v_limit + 1
  ), numbered as (
    select p.*,row_number() over(order by p.txid,p.id collate "C") as n
    from page p
  ), projected as (
    select n.n,n.id,n.txid,
      jsonb_build_object(
        'user_id',n.user_id,'entity',n.entity,'id',n.id,'clinic_id',n.clinic_id,
        '_hlc',n._hlc,'_deleted',n._deleted,'_origin',n._origin,
        'server_seq',n.server_seq,'updated_at',n.updated_at,'txid',n.txid,
        'payload',case when n.entity='xrays' then
          (select coalesce(jsonb_object_agg(k.key,k.value),'{}'::jsonb)
           from jsonb_each(app_private.project_member_payload(n.entity,n.id,n.payload)) k
           where k.key in ('id','patient_id','patient_name','clinic','clinic_id','file_key','name','created_at','upload_status','checksum','bytes')
             and jsonb_typeof(k.value) in ('string','number','boolean','null'))
          else app_private.project_member_payload(n.entity,n.id,n.payload) end
      ) as row_json
    from numbered n where n.n <= v_limit
  )
  select coalesce((select jsonb_agg(row_json order by n) from projected),'[]'::jsonb),
    (select count(*) > v_limit from page),
    (select jsonb_build_object('txid',txid,'id',id) from projected where n = v_limit)
  into v_rows,v_more,v_next;

  -- A hint, not a complete list of unidentified legacy records. Renamed
  -- patients/rows without a name may have further unresolved records. Never
  -- return those payloads or attach them based on name.
  select exists(
    select 1 from public.sync_rows s
    where s.user_id = v_tenant and s.entity = p_entity
      and v_name is not null and nullif(trim(s.payload->>'patient_name'),'') = v_name
      and nullif(trim(s.payload->>'patient_id'),'') is null
      and (v_clinic is null or s.clinic_id = v_clinic)
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
  ) into v_unlinked;
  return jsonb_build_object(
    'section',p_entity,
    'rows',v_rows,
    'has_more',v_more,
    'next',case when v_more then v_next else null end,
    'identity_scope','exact_registry_id',
    'legacy_resolution','unverified',
    'has_unlinked_name_matches',v_unlinked
  );
end
$fn$;
revoke all on function public.fetch_patient_section_page(text,text,text,bigint,text,integer) from public,anon;
grant execute on function public.fetch_patient_section_page(text,text,text,bigint,text,integer) to authenticated;
comment on function public.fetch_patient_section_page(text,text,text,bigint,text,integer)
is 'Bounded exact-ID read-only section page, including tombstones and metadata-only xrays; no name-based attachment. Mutable txid cursor is not a snapshot; restart after changes and deduplicate by entity/id. Legacy identity unverified; do not use as proof of complete archive.';
notify pgrst,'reload schema';
commit;
