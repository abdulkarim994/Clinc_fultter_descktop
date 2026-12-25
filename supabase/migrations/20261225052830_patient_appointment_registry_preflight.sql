-- QA-only first append mutation preflight. One exact owner registry row;
-- no patient history, appointment slot claim or writes. The local append will
-- use existing durable sync and must not report this read as server approval.
begin;
set local lock_timeout='3s';
create or replace function public.fetch_patient_appointment_registry(
  p_patient_id text, p_clinic_id text)
returns jsonb language plpgsql stable security definer set search_path=''
as $fn$
declare
  v_actor uuid := auth.uid();
  v_tenant uuid;
  v_key text := nullif(btrim(p_patient_id),'');
  v_clinic text := nullif(btrim(p_clinic_id),'');
  v_row jsonb;
begin
  if v_actor is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  v_tenant := app_private.my_tenant();
  -- Initially owner-only: a clinic member's partial projection must never be
  -- persisted as a complete local clinical registry. Admins also stay off
  -- until the account's explicit mutation/replica policy is established.
  if v_tenant is distinct from v_actor or app_private.my_clinics() is not null
      or not app_private.member_has_permission('patients_records') then
    raise exception 'appointment_registry_forbidden' using errcode='42501';
  end if;
  if v_key is null or v_clinic is null then
    raise exception 'invalid_appointment_registry_scope' using errcode='22023';
  end if;
  select jsonb_build_object(
      'entity',s.entity,'id',s.id,'clinic_id',s.clinic_id,
      '_hlc',s._hlc,'_origin',s._origin,'_deleted',s._deleted,
      'server_seq',s.server_seq,'txid',s.txid,
      'payload',app_private.project_member_payload(s.entity,s.id,s.payload)
    ) into v_row
    from public.sync_rows s
   where s.user_id=v_tenant and s.entity='patients' and s.id=v_key
     and s.clinic_id=v_clinic and not s._deleted
     and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
     and nullif(btrim(s.payload->>'name'),'') is not null
     and (nullif(btrim(s.payload->>'id'),'') is null or s.payload->>'id'=v_key)
     and (nullif(btrim(s.payload->>'clinic_id'),'') is null or s.payload->>'clinic_id'=v_clinic)
     and (nullif(btrim(s.payload->>'clinic'),'') is null or s.payload->>'clinic'=v_clinic)
     and s._hlc ~ '^[0-9]+:[0-9]+:[^:]+$'
     and s.server_seq > 0 and s.txid > 0;
  if not found then
    raise exception 'appointment_registry_unavailable' using errcode='42501';
  end if;
  return jsonb_build_object('version',1,'actor',v_actor,'tenant',v_tenant,
    'scope','exact_owner_registry','registry',v_row);
end
$fn$;
revoke all on function public.fetch_patient_appointment_registry(text,text) from public,anon;
grant execute on function public.fetch_patient_appointment_registry(text,text) to authenticated;
comment on function public.fetch_patient_appointment_registry(text,text)
is 'Owner-only exact clinic registry preflight for untimed local appointment append; does not reserve a slot or acknowledge the subsequent mutation.';
notify pgrst,'reload schema';
commit;
