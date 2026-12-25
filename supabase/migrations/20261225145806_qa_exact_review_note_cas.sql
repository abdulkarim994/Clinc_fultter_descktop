-- QA-only notes patch on a proven existing zero-cost review. No new treatment,
-- accounting calculation, debt, payment, date, amount, or legacy identity edit.
begin;
set local lock_timeout='3s';
create table if not exists app_private.qa_review_note_cas_enrollment(
 tenant_id uuid primary key, enabled boolean not null default false,
 enrolled_at timestamptz not null default now(), expires_at timestamptz not null,
 reason text not null check(btrim(reason)<>'' and length(reason)<=200),
 check(isfinite(enrolled_at) and isfinite(expires_at) and expires_at>enrolled_at
    and expires_at<=enrolled_at+interval '30 days')
);
create table if not exists app_private.qa_review_note_cas_receipts(
 tenant_id uuid not null, mutation_id text not null, patient_id text not null,
 clinic_id text not null, record_id text not null, registry_seq bigint not null,
 expected_seq bigint not null, expected_txid bigint not null, expected_hlc text not null,
 applied_seq bigint not null, applied_hlc text not null, notes_digest text not null,
 created_at timestamptz not null default now(), primary key(tenant_id,mutation_id)
);
revoke all on app_private.qa_review_note_cas_enrollment,
 app_private.qa_review_note_cas_receipts from public,anon,authenticated;
alter table app_private.qa_review_note_cas_enrollment enable row level security;
alter table app_private.qa_review_note_cas_receipts enable row level security;

create or replace function app_private.qa_review_note_owner_v1(p_actor_id uuid)
returns uuid language plpgsql stable security definer set search_path=''
as $fn$
declare v_actor uuid := auth.uid();
begin
 if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_actor_id is distinct from v_actor or app_private.my_tenant() is distinct from v_actor
   or app_private.my_clinics() is not null
   or app_private.member_has_permission('patients_records') is distinct from true then
   raise exception 'review_note_owner_forbidden' using errcode='42501';
 end if;
 return v_actor;
end
$fn$;
revoke all on function app_private.qa_review_note_owner_v1(uuid) from public,anon,authenticated;

-- Only the modern fixed zero-cost clinical documentation service. No amount
-- coercion of ambiguous historical strings, no debt/analysis links, no report.
create or replace function app_private.qa_zero_review_payload_v1(p jsonb)
returns boolean language sql immutable set search_path=''
as $fn$
 select coalesce(p->>'service'='مراجعة'
   and case when jsonb_typeof(p->'amount')='number' then (p->>'amount')::numeric=0 else false end
   and coalesce(p->>'payment','')=''
   and coalesce(p->>'isDebt','') in ('','0','false')
   and coalesce(p->>'isPros','') in ('','0','false')
   and coalesce(p->>'isAnalysis','') in ('','0','false')
   and coalesce(p->>'isDebtPayment','') in ('','0','false')
   and coalesce(p->>'debtId','')='' and coalesce(p->>'analysisOf','')=''
   and coalesce(p->>'prostheticId','')='' and coalesce(p->>'incomeDate','')=''
   and jsonb_typeof(coalesce(p->'report','null'::jsonb))='null'
   and coalesce(p->>'date','')~ '^\d{4}-\d{2}-\d{2}$'
   and jsonb_typeof(coalesce(p->'notes','null'::jsonb)) in ('null','string'),false)
$fn$;
revoke all on function app_private.qa_zero_review_payload_v1(jsonb) from public,anon,authenticated;

-- One actual-save preflight returns only the two exact rows; never history.
create or replace function public.qa_fetch_exact_review_note_v1(
 p_actor_id uuid,p_patient_id text,p_clinic_id text,p_record_id text)
returns jsonb language plpgsql stable security definer set search_path=''
as $fn$
declare v_actor uuid := app_private.qa_review_note_owner_v1(p_actor_id);
 v_registry jsonb; v_record jsonb;
begin
 if not exists(select 1 from app_private.qa_review_note_cas_enrollment
   where tenant_id=v_actor and enabled and expires_at>now()) then
   raise exception 'review_note_qa_not_enrolled' using errcode='42501';
 end if;
 if p_patient_id is null or p_patient_id='' or p_patient_id<>btrim(p_patient_id)
   or p_clinic_id is null or p_clinic_id='' or p_clinic_id<>btrim(p_clinic_id)
   or p_record_id is null or p_record_id='' or p_record_id<>btrim(p_record_id) then
   raise exception 'invalid_review_note_scope' using errcode='22023';
 end if;
 select jsonb_build_object('entity',s.entity,'id',s.id,'clinic_id',s.clinic_id,
   '_hlc',s._hlc,'_origin',s._origin,'_deleted',s._deleted,
   'server_seq',s.server_seq,'txid',s.txid,'payload',s.payload) into v_registry
 from public.sync_rows s
 where s.user_id=v_actor and s.entity='patients' and s.id=p_patient_id
   and s.clinic_id=p_clinic_id and not s._deleted
   and (nullif(s.payload->>'id','') is null or s.payload->>'id'=s.id)
   and (nullif(s.payload->>'clinic_id','') is null or s.payload->>'clinic_id'=s.clinic_id)
   and (nullif(s.payload->>'clinic','') is null or s.payload->>'clinic'=s.clinic_id)
   and (nullif(s.payload->>'owner_uid','') is null or s.payload->>'owner_uid'=v_actor::text);
 if not found then raise exception 'review_note_registry_unavailable' using errcode='42501'; end if;
 select jsonb_build_object('user_id',s.user_id,'entity',s.entity,'id',s.id,'clinic_id',s.clinic_id,
   '_hlc',s._hlc,'_origin',s._origin,'_deleted',s._deleted,
   'server_seq',s.server_seq,'txid',s.txid,'payload',s.payload) into v_record
 from public.sync_rows s
 where s.user_id=v_actor and s.entity='records' and s.id=p_record_id
   and s.clinic_id=p_clinic_id and s.payload->>'patient_id'=p_patient_id and not s._deleted
   and (nullif(s.payload->>'id','') is null or s.payload->>'id'=s.id)
   and (nullif(s.payload->>'clinic_id','') is null or s.payload->>'clinic_id'=s.clinic_id)
   and (nullif(s.payload->>'clinic','') is null or s.payload->>'clinic'=s.clinic_id)
   and (nullif(s.payload->>'owner_uid','') is null or s.payload->>'owner_uid'=v_actor::text)
   and app_private.qa_zero_review_payload_v1(s.payload);
 if not found then raise exception 'review_note_record_unavailable' using errcode='42501'; end if;
 return jsonb_build_object('protocol',1,'actor',v_actor,'tenant',v_actor,
   'registry',v_registry,'record',v_record);
end
$fn$;

create or replace function public.qa_patch_exact_review_note_v1(
 p_protocol integer,p_actor_id uuid,p_mutation_id text,p_patient_id text,p_clinic_id text,
 p_record_id text,p_registry_seq bigint,p_expected_seq bigint,p_expected_txid bigint,
 p_expected_hlc text,p_new_hlc text,p_origin text,p_notes text)
returns jsonb language plpgsql security definer set search_path=''
as $fn$
declare v_actor uuid := app_private.qa_review_note_owner_v1(p_actor_id);
 v_until timestamptz; v_registry_seq bigint; v_ro jsonb;
 v_prior app_private.qa_review_note_cas_receipts%rowtype;
 v_row public.sync_rows%rowtype; v_payload jsonb; v_fmeta jsonb;
 v_seq bigint; v_hlc text; v_digest text;
 v_base jsonb;
begin
 if p_protocol is distinct from 1 or p_mutation_id is null
   or p_mutation_id !~ '^[A-Za-z0-9_-]{16,96}$'
   or p_patient_id is null or p_patient_id='' or p_patient_id<>btrim(p_patient_id)
   or p_clinic_id is null or p_clinic_id='' or p_clinic_id<>btrim(p_clinic_id)
   or p_record_id is null or p_record_id='' or p_record_id<>btrim(p_record_id)
   or p_registry_seq is null or p_registry_seq<=0
   or p_expected_seq is null or p_expected_seq<=0
   or p_expected_txid is null or p_expected_txid<=0
   or p_expected_hlc is null or p_expected_hlc !~ '^[0-9]+:[0-9]+:[^:]+$'
   or p_new_hlc is null or p_new_hlc !~ '^[0-9]+:[0-9]+:[^:]+$'
   or p_origin is null or btrim(p_origin)='' or length(p_origin)>256
   or p_notes is null or length(p_notes)>2000 or p_notes<>btrim(p_notes) then
   raise exception 'invalid_review_note_request' using errcode='22023';
 end if;
 v_base:=jsonb_build_object('protocol',1,'actor',v_actor,'patient_id',p_patient_id,
    'clinic_id',p_clinic_id,'record_id',p_record_id,'mutation_id',p_mutation_id);
 select expires_at into v_until from app_private.qa_review_note_cas_enrollment
   where tenant_id=v_actor and enabled for share;
 if not found or v_until<=clock_timestamp() then
   raise exception 'review_note_qa_not_enrolled' using errcode='42501';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(v_actor::text||':'||p_mutation_id,0));
 if v_until<=clock_timestamp() then
   raise exception 'review_note_qa_not_enrolled' using errcode='42501';
 end if;
 v_digest:=encode(sha256(convert_to(p_mutation_id||':'||p_notes,'UTF8')),'hex');
 select * into v_prior from app_private.qa_review_note_cas_receipts
   where tenant_id=v_actor and mutation_id=p_mutation_id;
 if found then
   if v_prior.patient_id is distinct from p_patient_id or v_prior.clinic_id is distinct from p_clinic_id
     or v_prior.record_id is distinct from p_record_id or v_prior.registry_seq is distinct from p_registry_seq
     or v_prior.expected_seq is distinct from p_expected_seq or v_prior.expected_txid is distinct from p_expected_txid
     or v_prior.expected_hlc is distinct from p_expected_hlc or v_prior.applied_hlc is distinct from p_new_hlc
     or v_prior.notes_digest is distinct from v_digest then
     raise exception 'review_note_mutation_id_reused' using errcode='22023';
   end if;
   return v_base||jsonb_build_object('state','already_applied','server_seq',v_prior.applied_seq,
      'applied_hlc',v_prior.applied_hlc);
 end if;
 perform app_private.write_license_state();
 v_ro:=public.clinic_readonly_set(v_actor);
 if v_ro is not null and exists(select 1 from jsonb_array_elements_text(v_ro)c(value) where c.value=p_clinic_id) then
   raise exception 'review_note_clinic_readonly' using errcode='42501';
 end if;
 select s.server_seq into v_registry_seq from public.sync_rows s
   where s.user_id=v_actor and s.entity='patients' and s.id=p_patient_id
     and s.clinic_id=p_clinic_id and not s._deleted
     and (nullif(s.payload->>'id','') is null or s.payload->>'id'=s.id)
     and (nullif(s.payload->>'clinic_id','') is null or s.payload->>'clinic_id'=s.clinic_id)
     and (nullif(s.payload->>'clinic','') is null or s.payload->>'clinic'=s.clinic_id)
   for share;
 if not found or v_registry_seq is distinct from p_registry_seq then
   return v_base||jsonb_build_object('state','conflict');
 end if;
 select * into v_row from public.sync_rows s
   where s.user_id=v_actor and s.entity='records' and s.id=p_record_id
     and s.clinic_id=p_clinic_id and s.payload->>'patient_id'=p_patient_id and not s._deleted
   for update;
 if not found or v_row.server_seq is distinct from p_expected_seq
   or v_row.txid is distinct from p_expected_txid or v_row._hlc is distinct from p_expected_hlc then
   return v_base||jsonb_build_object('state','conflict');
 end if;
 if not app_private.qa_zero_review_payload_v1(v_row.payload)
   or (nullif(v_row.payload->>'id','') is not null and v_row.payload->>'id'<>p_record_id)
   or (nullif(v_row.payload->>'clinic_id','') is not null and v_row.payload->>'clinic_id'<>p_clinic_id)
   or (nullif(v_row.payload->>'clinic','') is not null and v_row.payload->>'clinic'<>p_clinic_id)
   or (nullif(v_row.payload->>'owner_uid','') is not null and v_row.payload->>'owner_uid'<>v_actor::text) then
   raise exception 'unsupported_review_note_record' using errcode='42501';
 end if;
 if coalesce(v_row.payload->>'notes','')=p_notes
   or public.hlc_clamp_future(p_new_hlc) is distinct from p_new_hlc
   or not public.hlc_is_newer(p_new_hlc,p_expected_hlc) then
   raise exception 'invalid_review_note_mutation' using errcode='22023';
 end if;
 if v_until<=clock_timestamp() then
   raise exception 'review_note_qa_not_enrolled' using errcode='42501';
 end if;
 v_fmeta:=case when jsonb_typeof(v_row.payload->'_fmeta')='object'
   then v_row.payload->'_fmeta' else '{}'::jsonb end;
 v_payload:=v_row.payload||jsonb_build_object('notes',p_notes,'_hlc',p_new_hlc,'_origin',p_origin,
   '_fmeta',v_fmeta||jsonb_build_object('notes',p_new_hlc));
 update public.sync_rows s set payload=v_payload,_hlc=p_new_hlc,_origin=p_origin
   where s.user_id=v_actor and s.entity='records' and s.id=p_record_id
     and s.server_seq=p_expected_seq and s.txid=p_expected_txid and s._hlc=p_expected_hlc
   returning s.server_seq,s._hlc into v_seq,v_hlc;
 if not found or v_seq is null or v_seq<=p_expected_seq or v_hlc is distinct from p_new_hlc then
   raise exception 'review_note_revision_not_advanced';
 end if;
 insert into app_private.qa_review_note_cas_receipts(
   tenant_id,mutation_id,patient_id,clinic_id,record_id,registry_seq,
   expected_seq,expected_txid,expected_hlc,applied_seq,applied_hlc,notes_digest)
 values(v_actor,p_mutation_id,p_patient_id,p_clinic_id,p_record_id,p_registry_seq,
   p_expected_seq,p_expected_txid,p_expected_hlc,v_seq,v_hlc,v_digest);
 return v_base||jsonb_build_object('state','applied','server_seq',v_seq,'applied_hlc',v_hlc);
end
$fn$;
revoke all on function public.qa_fetch_exact_review_note_v1(uuid,text,text,text),
 public.qa_patch_exact_review_note_v1(integer,uuid,text,text,text,text,bigint,bigint,bigint,text,text,text,text)
 from public,anon;
grant execute on function public.qa_fetch_exact_review_note_v1(uuid,text,text,text),
 public.qa_patch_exact_review_note_v1(integer,uuid,text,text,text,text,bigint,bigint,bigint,text,text,text,text)
 to authenticated;
notify pgrst,'reload schema';
commit;
