-- Read-only owner diagnostic, deliberately NOT a legacy identity resolver.
-- Current registry payload.patient_id is itself derivable from a display name
-- (cacheFromRecords), and p:/n: keys encode name/phone, not a persisted link.
-- Neither constitutes proof that historical rows belong to today's registry ID.
-- This bounded API returns counts only, never candidate IDs, names, phone values,
-- medical details, monetary amounts, or permission to attach historical rows.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

-- Index the exact clinic + identity and name predicates used in the seeks below.
-- The name normalization is solely a candidate hint, never an identity grant.
create index if not exists idx_sync_rows_legacy_diag_name
  on public.sync_rows (user_id, entity, clinic_id,
    (public.norm_name(coalesce(nullif(btrim(payload->>'patient_name'),''),payload->>'name')) collate "C"),
    (id collate "C"))
  where not _deleted and entity in ('records','prosthetics','debts');

create index if not exists idx_sync_rows_legacy_diag_key
  on public.sync_rows (user_id, entity, clinic_id,
    (nullif(btrim(payload->>'patient_id'),'')), (id collate "C"))
  where not _deleted and entity in ('records','prosthetics','debts');

create or replace function public.diagnose_patient_legacy_identity_v1(
  p_patient_id text,
  p_clinic_id text,
  p_entity text,
  p_limit integer default 100
)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $fn$
declare
  v_actor uuid := auth.uid();
  v_tenant uuid := app_private.my_tenant();
  v_key text := nullif(btrim(p_patient_id),'');
  v_clinic text := nullif(btrim(p_clinic_id),'');
  v_raw_name text;
  v_name text;
  v_phone text;
  v_name_alias text;
  v_registry_alias text;
  v_phone_alias text;
  v_home text;
  v_cap integer := least(greatest(coalesce(p_limit,100),1),200);
  v_competing integer;
  v_seen integer;
  v_truncated boolean;
  v_excluded integer;
  v_missing integer;
  v_name_id integer;
  v_phone_id integer;
  v_phone_unconfirmed integer;
  v_orphan integer;
  v_phone_conflicts integer;
  v_registry_alias_hints integer;
begin
  if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
  -- A tenant admin/member is not the tenant owner; no diagnostics for them.
  if v_actor is distinct from v_tenant or app_private.my_clinics() is not null then
    raise exception 'owner_only' using errcode='42501';
  end if;
  if v_key is null or v_clinic is null or p_entity is null or
      p_entity not in ('records','prosthetics','debts') then
    raise exception 'invalid_legacy_diagnostic_scope' using errcode='22023';
  end if;

  select nullif(btrim(s.payload->>'name'),''), s.clinic_id,
    public.norm_phone(s.payload->>'phone'),
    case when jsonb_typeof(s.payload->'patient_id')='string'
      then nullif(btrim(s.payload->>'patient_id'),'') end
    into v_raw_name,v_home,v_phone,v_registry_alias
    from public.sync_rows s
   where s.user_id=v_tenant and s.entity='patients' and s.id=v_key and not s._deleted;
  if not found then raise exception 'patient_registry_unavailable' using errcode='42501'; end if;
  v_name := public.norm_name(v_raw_name);
  if v_name = '' then raise exception 'patient_registry_name_unavailable' using errcode='22023'; end if;

  -- A requested clinic must already be linked to the exact registry identity.
  -- No name-based clinic discovery, cross-tenant probe, or wildcard clinic.
  if v_home is distinct from v_clinic and not exists (
    select 1 from public.sync_rows h
    where h.user_id=v_tenant and not h._deleted
      and h.entity in ('records','prosthetics','debts') and h.clinic_id=v_clinic
      and nullif(btrim(h.payload->>'patient_id'),'')=v_key
  ) then raise exception 'patient_clinic_unavailable' using errcode='42501'; end if;

  v_name_alias := 'n:'||v_name;
  if coalesce(v_phone,'') <> '' then v_phone_alias := 'p:'||v_phone||':'||v_name; end if;

  -- At most two competing live registry names, tenant-wide (not just home
  -- clinic). A same-name registry is an ambiguity hint; no match is proof.
  select count(*)::integer into v_competing from (
    select s.id from public.sync_rows s
    where s.user_id=v_tenant and s.entity='patients' and not s._deleted
      and public.norm_name(s.payload->>'name') collate "C" = v_name collate "C"
      and s.id<>v_key
    order by s.id collate "C" limit 2
  ) competing;

  -- Two separate indexed seek families; no wildcard, fuzzy or unbounded
  -- scan. Each family is capped + one lookahead. UNION removes overlap before
  -- the final bounded sample. Even if all sampled IDs are linked elsewhere,
  -- truncation is reported and the unsampled rows are never called absent.
  with raw_name_seek as materialized (
    select h.id, nullif(btrim(h.payload->>'patient_id'),'') as pid
      from public.sync_rows h
     where h.user_id=v_tenant and h.entity=p_entity and not h._deleted
       and h.entity in ('records','prosthetics','debts') and h.clinic_id=v_clinic
       and public.norm_name(coalesce(nullif(btrim(h.payload->>'patient_name'),''),h.payload->>'name')) collate "C" = v_name collate "C"
     order by h.id collate "C" limit v_cap+1
  ), name_seek as materialized (
    -- Apply the raw cap before discarding exact-ID children, so thousands of
    -- already-linked visits cannot force an unbounded name scan. Truncation
    -- stays true even when all sampled name rows were already exact.
    select id from raw_name_seek where pid is distinct from v_key
  ), alias_seek as materialized (
    select x.id
      from (select distinct a from unnest(array[v_raw_name,v_name_alias,v_phone_alias,v_registry_alias]) a
              where a is not null and a <> v_key) aliases
      cross join lateral (
        select h.id from public.sync_rows h
         where h.user_id=v_tenant and h.entity=p_entity and not h._deleted
           and h.entity in ('records','prosthetics','debts') and h.clinic_id=v_clinic
           and nullif(btrim(h.payload->>'patient_id'),'')=aliases.a
         order by h.id collate "C" limit v_cap+1
      ) x
  ), limited as materialized (
    select a.id from (
      select id from name_seek union select id from alias_seek
    ) a order by a.id collate "C" limit v_cap+1
  ), sampled as materialized (
    select l.id from limited l order by l.id collate "C" limit v_cap
  ), inspected as materialized (
    select nullif(btrim(h.payload->>'patient_id'),'') as pid,
      public.norm_phone(h.payload->>'phone') as phone
      from sampled s join public.sync_rows h
        on h.user_id=v_tenant and h.entity=p_entity and h.id=s.id
  ), classified as materialized (
    select i.*,
      i.pid is not null and exists (
        select 1 from public.sync_rows r
         where r.user_id=v_tenant and r.entity='patients' and r.id=i.pid and not r._deleted
      ) as linked_elsewhere
      from inspected i
  )
  select count(*)::integer,
    ((select count(*)>v_cap from raw_name_seek) or (select count(*)>v_cap from limited)),
    count(*) filter (where linked_elsewhere)::integer,
    count(*) filter (where not linked_elsewhere and pid is null)::integer,
    count(*) filter (where not linked_elsewhere and pid in (v_raw_name,v_name_alias))::integer,
    count(*) filter (where not linked_elsewhere and pid=v_phone_alias and phone=v_phone)::integer,
    count(*) filter (where not linked_elsewhere and pid=v_phone_alias and phone is distinct from v_phone)::integer,
    count(*) filter (where not linked_elsewhere and pid is not null
      and pid<>v_raw_name and pid<>v_name_alias and pid is distinct from v_phone_alias)::integer,
    count(*) filter (where not linked_elsewhere and coalesce(v_phone,'')<>'' and coalesce(phone,'')<>''
      and phone<>v_phone)::integer,
    count(*) filter (where not linked_elsewhere and pid=v_registry_alias)::integer
    into v_seen,v_truncated,v_excluded,v_missing,v_name_id,v_phone_id,v_phone_unconfirmed,
      v_orphan,v_phone_conflicts,v_registry_alias_hints from classified;

  return jsonb_build_object(
    'version',1,'contract','legacy_identity_diagnostic_v1',
    'identity_scope','exact_registry_id','patient_id',v_key,
    'clinic_id',v_clinic,'entity',p_entity,
    'legacy_resolution','unresolved_only','may_attach',false,'historical_complete',false,
    'candidate_scan_limit',v_cap,'candidate_scan_truncated',v_truncated,
    'sampled_hint_count',v_seen,
    'competing_registry_name_count_lower_bound',v_competing,
    'linked_elsewhere_excluded_count',v_excluded,
    'unresolved_count_lower_bound',v_seen-v_excluded,
    'unresolved_counts',jsonb_build_object(
      'missing_patient_id',v_missing,
      'name_derived_id',v_name_id,
      'phone_derived_id_matching_phone_hint',v_phone_id,
      'phone_derived_id_unconfirmed_phone',v_phone_unconfirmed,
      'other_orphan_id',v_orphan
    ),
    'unresolved_phone_conflict_count',v_phone_conflicts,
    'unresolved_registry_patient_id_hint_count',v_registry_alias_hints
  );
end
$fn$;

revoke all on function public.diagnose_patient_legacy_identity_v1(text,text,text,integer) from public,anon;
grant execute on function public.diagnose_patient_legacy_identity_v1(text,text,text,integer) to authenticated;
comment on function public.diagnose_patient_legacy_identity_v1(text,text,text,integer) is
'Owner-only counts of bounded exact-clinic legacy identity hints. Neither same name, derived key, phone match nor absence of candidates certifies identity or historical completeness. Never returns candidate payload/IDs and never writes links.';
notify pgrst,'reload schema';
commit;
