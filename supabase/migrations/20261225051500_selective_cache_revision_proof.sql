-- Read-only, bounded exact revision proof for materialized local cache rows.
-- Does not prove inventory completeness or permit automatic eviction alone.
begin;
set local lock_timeout = '3s';

create or replace function public.selective_cache_revision_proof(
  p_owner uuid,
  p_clinic text,
  p_rows jsonb
)
returns table (
  owner_uid uuid,
  clinic_id text,
  entity text,
  id text,
  server_seq bigint,
  _hlc text,
  _deleted boolean
)
language plpgsql
stable
security invoker
set search_path = ''
as $fn$
declare
  v_tenant uuid;
  v_clinics text[];
  v_row jsonb;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode = '28000';
  end if;
  v_tenant := app_private.my_tenant();
  v_clinics := app_private.my_clinics();
  if v_tenant is null or p_owner is distinct from v_tenant
    or p_clinic is null or btrim(p_clinic) = ''
    or length(p_clinic) > 256
    or (v_clinics is not null and not(p_clinic = any(v_clinics)))
  then
    raise exception 'cache_proof_scope_forbidden' using errcode = '42501';
  end if;

  -- Keep planning, transport and proof work bounded. Never accept arbitrary
  -- tables or arbitrary fields. No images, financial ledger, settings or blobs.
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'invalid_cache_proof_rows' using errcode = '22023';
  end if;
  if jsonb_array_length(p_rows) not between 1 and 100
    or pg_column_size(p_rows) > 65536 then
    raise exception 'invalid_cache_proof_rows' using errcode = '22023';
  end if;
  for v_row in select value from jsonb_array_elements(p_rows) loop
    if jsonb_typeof(v_row) <> 'object'
      or jsonb_typeof(v_row->'entity') is distinct from 'string'
      or jsonb_typeof(v_row->'id') is distinct from 'string'
      or v_row - array['entity','id'] <> '{}'::jsonb
      or v_row->>'entity' not in ('patients','records','prosthetics','appointments')
      or btrim(v_row->>'id') = ''
      or length(v_row->>'id') > 256
    then
      raise exception 'invalid_cache_proof_identity' using errcode = '22023';
    end if;
  end loop;
  if (select count(distinct (v->>'entity',v->>'id'))
      from jsonb_array_elements(p_rows) v) <> jsonb_array_length(p_rows)
  then
    raise exception 'duplicate_cache_proof_identity' using errcode = '22023';
  end if;

  -- Only clinical-access sessions may request proof, even though the booking
  -- projection can otherwise expose a limited patient identity.
  if not app_private.member_has_permission('patients_records') then
    raise exception 'cache_proof_scope_forbidden' using errcode = '42501';
  end if;

  -- Read the restricted existing member view (0143/0146), not raw sync_rows.
  -- Explicit clinic equality excludes shared/unstamped rows; explicit tenant
  -- equality prevents probing another account; visibility remains enforced by
  -- the member view. A missing or inaccessible row has no proof.
  return query
    select s.user_id,s.clinic_id,s.entity,s.id,s.server_seq,s._hlc,s._deleted
      from jsonb_to_recordset(p_rows) as r(entity text,id text)
      join public.member_sync_rows s
        on s.user_id = v_tenant and s.entity = r.entity and s.id = r.id
     where s.clinic_id = p_clinic
       and not s._deleted and s.server_seq > 0
       and nullif(btrim(s._hlc),'') is not null
     order by s.entity,s.id;
end
$fn$;

revoke all on function public.selective_cache_revision_proof(uuid,text,jsonb)
  from public,anon,authenticated;
grant execute on function public.selective_cache_revision_proof(uuid,text,jsonb)
  to authenticated;
comment on function public.selective_cache_revision_proof(uuid,text,jsonb) is
  'Read-only exact live-row metadata proof for up to 100 owner/clinic-scoped clinical identities. Missing proof is unsafe; this endpoint does not establish completeness or authorize deletion.';
commit;
