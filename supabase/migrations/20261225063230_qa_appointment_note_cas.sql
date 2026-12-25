-- Additive QA protocol only. Never changes legacy apply_changes. No row insert:
-- an owner can patch just notes on a still-current, ordinary exact appointment.
begin;
set local lock_timeout='3s';
-- Separate, privileged QA enrollment: selective sync rollout is NOT a
-- permission to perform this mutation. The migration enrolls nobody.
create table if not exists app_private.qa_appointment_note_cas_enrollment(
  tenant_id uuid primary key,
  enabled boolean not null default false,
  enrolled_at timestamptz not null default now(),
  expires_at timestamptz not null,
  reason text not null check(btrim(reason)<>'' and length(reason)<=200),
  check(isfinite(enrolled_at) and isfinite(expires_at)
    and expires_at>enrolled_at and expires_at<=enrolled_at+interval '30 days')
);
revoke all on app_private.qa_appointment_note_cas_enrollment from public,anon,authenticated;
alter table app_private.qa_appointment_note_cas_enrollment enable row level security;
comment on table app_private.qa_appointment_note_cas_enrollment is
  'Privileged temporary owner QA enrollment, default off; no enrollment is created by this migration. Never use selective_sync_rollout_v1 as permission for this mutation.';

create table if not exists app_private.qa_appointment_note_cas_receipts(
  tenant_id uuid not null,
  mutation_id text not null,
  appointment_id text not null,
  patient_id text not null,
  clinic_id text not null,
  expected_seq bigint not null,
  expected_hlc text not null,
  applied_seq bigint not null,
  applied_hlc text not null,
  notes_digest text not null,
  created_at timestamptz not null default now(),
  primary key(tenant_id,mutation_id)
);
revoke all on app_private.qa_appointment_note_cas_receipts from public,anon,authenticated;
alter table app_private.qa_appointment_note_cas_receipts enable row level security;

create or replace function public.qa_patch_appointment_note_v1(
  p_protocol integer,p_mutation_id text,p_patient_id text,p_clinic_id text,
  p_appointment_id text,p_expected_seq bigint,p_expected_hlc text,
  p_new_hlc text,p_origin text,p_notes text)
returns jsonb language plpgsql security definer set search_path=''
as $fn$
declare
  v_actor uuid := auth.uid(); v_tenant uuid;
  v_prior app_private.qa_appointment_note_cas_receipts%rowtype;
  v_row public.sync_rows%rowtype; v_payload jsonb; v_fmeta jsonb;
  v_ro jsonb; v_seq bigint; v_hlc text; v_enrolled_until timestamptz;
begin
  if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is distinct from v_actor or app_private.my_clinics() is not null
      or not app_private.member_has_permission('patients_records') then
    raise exception 'appointment_note_forbidden' using errcode='42501';
  end if;
  -- Hold the enrollment row through this transaction so administrative
  -- revocation and the QA mutation have a well-defined order. No table row,
  -- disabled or expired entry fails before any receipt or appointment lookup.
  select e.expires_at into v_enrolled_until
    from app_private.qa_appointment_note_cas_enrollment e
   where e.tenant_id=v_actor and e.enabled for share;
  if not found or v_enrolled_until<=clock_timestamp() then
    raise exception 'appointment_note_qa_not_enrolled' using errcode='42501';
  end if;
  if p_protocol is distinct from 1 or nullif(btrim(p_mutation_id),'') is null
      or length(p_mutation_id)>128 or nullif(btrim(p_patient_id),'') is null
      or nullif(btrim(p_clinic_id),'') is null or nullif(btrim(p_appointment_id),'') is null
      or p_expected_seq is null or p_expected_seq<=0
      or p_expected_hlc is null or p_expected_hlc !~ '^[0-9]+:[0-9]+:[^:]+$'
      or p_new_hlc is null or p_new_hlc !~ '^[0-9]+:[0-9]+:[^:]+$'
      or nullif(btrim(p_origin),'') is null or length(p_origin)>256
      or p_notes is null or length(p_notes)>2000 then
    raise exception 'invalid_appointment_note_request' using errcode='22023';
  end if;
  -- Serialize retries of one mutation without relying on row existence.
  perform pg_advisory_xact_lock(hashtextextended(v_actor::text||':'||p_mutation_id,0));
  if v_enrolled_until<=clock_timestamp() then
    raise exception 'appointment_note_qa_not_enrolled' using errcode='42501';
  end if;
  select * into v_prior from app_private.qa_appointment_note_cas_receipts
   where tenant_id=v_actor and mutation_id=p_mutation_id;
  if found then
    if v_prior.appointment_id is distinct from p_appointment_id or
       v_prior.patient_id is distinct from p_patient_id or
       v_prior.clinic_id is distinct from p_clinic_id or
       v_prior.expected_seq is distinct from p_expected_seq or
       v_prior.expected_hlc is distinct from p_expected_hlc or
       v_prior.applied_hlc is distinct from p_new_hlc or
       v_prior.notes_digest is distinct from md5(p_mutation_id||':'||p_notes) then
      raise exception 'appointment_note_mutation_id_reused' using errcode='22023';
    end if;
    return jsonb_build_object('protocol',1,'state','already_applied',
      'mutation_id',p_mutation_id,'appointment_id',p_appointment_id,
      'server_seq',v_prior.applied_seq,'applied_hlc',v_prior.applied_hlc);
  end if;

  perform app_private.write_license_state();
  v_ro := public.clinic_readonly_set(v_actor);
  if v_ro is not null and exists(select 1 from jsonb_array_elements_text(v_ro) c(value)
      where btrim(c.value)=p_clinic_id) then
    raise exception 'appointment_note_clinic_readonly' using errcode='42501';
  end if;
  if not exists(select 1 from public.sync_rows p where p.user_id=v_actor
      and p.entity='patients' and p.id=p_patient_id and p.clinic_id=p_clinic_id
      and not p._deleted) then
    raise exception 'appointment_note_registry_unavailable' using errcode='42501';
  end if;

  select * into v_row from public.sync_rows a where a.user_id=v_actor
      and a.entity='appointments' and a.id=p_appointment_id
      and a.clinic_id=p_clinic_id and a.payload->>'patient_id'=p_patient_id
      and not a._deleted
    for update;
  if not found or v_row.server_seq is distinct from p_expected_seq
      or v_row._hlc is distinct from p_expected_hlc then
    return jsonb_build_object('protocol',1,'state','conflict',
      'mutation_id',p_mutation_id,'appointment_id',p_appointment_id);
  end if;
  if v_row.payload->>'uid' is distinct from v_actor::text or
     v_row.payload->>'status' is distinct from 'pending' or
     v_row.payload->>'booking_kind' is distinct from 'new' or
     coalesce(v_row.payload->>'time','')<>'' or
     coalesce(v_row.payload->>'isBreak','') not in ('','0','false') or
     coalesce(v_row.payload->>'repeatGroup','')<>'' or
     coalesce(v_row.payload->>'repeat','') not in ('','none') or
     coalesce(v_row.payload->>'repeatMode','')<>'' or
     coalesce(v_row.payload->>'repeatIndex','')<>'' or
     coalesce(v_row.payload->>'repeatCount','')<>'' or
     (nullif(v_row.payload->>'id','') is not null and v_row.payload->>'id'<>p_appointment_id) or
     (nullif(v_row.payload->>'clinic','') is not null and v_row.payload->>'clinic'<>p_clinic_id) or
     (nullif(v_row.payload->>'clinic_id','') is not null and v_row.payload->>'clinic_id'<>p_clinic_id) or
     (nullif(v_row.payload->>'owner_uid','') is not null and v_row.payload->>'owner_uid'<>v_actor::text) or
     jsonb_typeof(coalesce(v_row.payload->'notes','null'::jsonb)) not in ('string','null') then
    raise exception 'unsupported_appointment_note_edit' using errcode='42501';
  end if;
  if coalesce(v_row.payload->>'notes','')=p_notes or
     public.hlc_clamp_future(p_new_hlc) is distinct from p_new_hlc or
     not public.hlc_is_newer(p_new_hlc,p_expected_hlc) then
    raise exception 'invalid_appointment_note_mutation' using errcode='22023';
  end if;

  -- Recheck wall-clock expiry after waiting for the appointment row lock.
  if v_enrolled_until<=clock_timestamp() then
    raise exception 'appointment_note_qa_not_enrolled' using errcode='42501';
  end if;

  -- Under the row lock, patch ONLY notes plus causal metadata. Leave all
  -- identity, schedule, status, recurrence fields and foreign payload intact.
  v_fmeta := case when jsonb_typeof(v_row.payload->'_fmeta')='object'
    then v_row.payload->'_fmeta' else '{}'::jsonb end;
  v_payload := v_row.payload || jsonb_build_object(
    'notes',p_notes,'_hlc',p_new_hlc,'_origin',p_origin,
    '_fmeta',v_fmeta||jsonb_build_object('notes',p_new_hlc));
  update public.sync_rows a set payload=v_payload,_hlc=p_new_hlc,_origin=p_origin
    where a.user_id=v_actor and a.entity='appointments' and a.id=p_appointment_id
      and a.server_seq=p_expected_seq and a._hlc=p_expected_hlc
    returning a.server_seq,a._hlc into v_seq,v_hlc;
  if not found or v_seq is null or v_seq<=p_expected_seq or v_hlc is distinct from p_new_hlc then
    raise exception 'appointment_note_revision_not_advanced';
  end if;
  insert into app_private.qa_appointment_note_cas_receipts
   (tenant_id,mutation_id,appointment_id,patient_id,clinic_id,expected_seq,
    expected_hlc,applied_seq,applied_hlc,notes_digest)
    values(v_actor,p_mutation_id,p_appointment_id,p_patient_id,p_clinic_id,
      p_expected_seq,p_expected_hlc,v_seq,v_hlc,md5(p_mutation_id||':'||p_notes));
  return jsonb_build_object('protocol',1,'state','applied',
    'mutation_id',p_mutation_id,'appointment_id',p_appointment_id,
    'server_seq',v_seq,'applied_hlc',v_hlc);
end
$fn$;
revoke all on function public.qa_patch_appointment_note_v1(integer,text,text,text,text,bigint,text,text,text,text) from public,anon;
grant execute on function public.qa_patch_appointment_note_v1(integer,text,text,text,text,bigint,text,text,text,text) to authenticated;
-- Read-only capability handshake so a QA edit cannot be staged against an
-- older server that has only the unsafe ordinary full-row LWW endpoint.
create or replace function public.qa_appointment_note_cas_capability_v1()
returns jsonb language plpgsql stable security definer set search_path=''
as $fn$
declare v_actor uuid := auth.uid();
begin
  if v_actor is null or app_private.my_tenant() is distinct from v_actor
      or app_private.my_clinics() is not null
      or not app_private.member_has_permission('patients_records') then
    raise exception 'appointment_note_forbidden' using errcode='42501';
  end if;
  if not exists(select 1 from app_private.qa_appointment_note_cas_enrollment e
      where e.tenant_id=v_actor and e.enabled and e.expires_at>statement_timestamp()) then
    raise exception 'appointment_note_qa_not_enrolled' using errcode='42501';
  end if;
  return jsonb_build_object('protocol',1,'actor',v_actor,'mutation','exact_appointment_note_cas');
end
$fn$;
revoke all on function public.qa_appointment_note_cas_capability_v1() from public,anon;
grant execute on function public.qa_appointment_note_cas_capability_v1() to authenticated;
notify pgrst,'reload schema';
commit;
