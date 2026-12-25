-- Additive QA-only immutable exact-ID journal. No legacy medical/treatment
-- settings are linked, migrated, interpreted, edited or deleted.
begin;
set local lock_timeout='3s';
create table if not exists app_private.qa_exact_clinical_note_enrollment(
 tenant_id uuid primary key, enabled boolean not null default false,
 enrolled_at timestamptz not null default now(), expires_at timestamptz not null,
 reason text not null check(btrim(reason)<>'' and length(reason)<=200),
 check(isfinite(enrolled_at) and isfinite(expires_at)
   and expires_at>enrolled_at and expires_at<=enrolled_at+interval '30 days')
);
create table if not exists app_private.qa_exact_clinical_notes(
 tenant_id uuid not null, note_id text not null check(note_id ~ '^[A-Za-z0-9_-]{16,96}$'),
 patient_id text not null, clinic_id text not null,
 registry_seq bigint not null check(registry_seq>0),
 body text not null check(length(body) between 1 and 2000 and body=btrim(body)),
 created_at timestamptz not null default clock_timestamp(),
 primary key(tenant_id,note_id)
);
create index if not exists qa_exact_clinical_notes_scope_page_idx
 on app_private.qa_exact_clinical_notes(tenant_id,clinic_id,patient_id,created_at desc,note_id collate "C" desc);
revoke all on app_private.qa_exact_clinical_note_enrollment,
 app_private.qa_exact_clinical_notes from public,anon,authenticated;
alter table app_private.qa_exact_clinical_note_enrollment enable row level security;
alter table app_private.qa_exact_clinical_notes enable row level security;

create or replace function app_private.exact_clinical_note_owner_v1(p_actor_id uuid)
returns uuid language plpgsql stable security definer set search_path=''
as $fn$
declare v_actor uuid := auth.uid();
begin
 if v_actor is null then raise exception 'authentication_required' using errcode='28000'; end if;
 if p_actor_id is distinct from v_actor then
   raise exception 'exact_clinical_note_actor_mismatch' using errcode='42501';
 end if;
 if app_private.my_tenant() is distinct from v_actor
   or app_private.my_clinics() is not null
   or app_private.member_has_permission('patients_records') is distinct from true then
   raise exception 'exact_clinical_note_forbidden' using errcode='42501';
 end if;
 return v_actor;
end
$fn$;
revoke all on function app_private.exact_clinical_note_owner_v1(uuid) from public,anon,authenticated;

create or replace function public.qa_exact_clinical_note_capability_v1(p_actor_id uuid)
returns jsonb language plpgsql stable security definer set search_path=''
as $fn$
declare v_actor uuid := app_private.exact_clinical_note_owner_v1(p_actor_id);
begin
 return jsonb_build_object('protocol',1,'actor',v_actor,'create_only',true,
   'enabled',exists(select 1 from app_private.qa_exact_clinical_note_enrollment
     where tenant_id=v_actor and enabled and expires_at>now()));
end
$fn$;

create or replace function public.qa_append_exact_clinical_note_v1(
 p_protocol integer,p_actor_id uuid,p_note_id text,p_patient_id text,p_clinic_id text,
 p_registry_seq bigint,p_body text)
returns jsonb language plpgsql security definer set search_path=''
as $fn$
declare
 v_actor uuid := app_private.exact_clinical_note_owner_v1(p_actor_id);
 v_enrolled_until timestamptz; v_registry_seq bigint; v_ro jsonb;
 v_saved app_private.qa_exact_clinical_notes%rowtype;
 v_inserted boolean := false;
begin
 if p_protocol is distinct from 1 or p_note_id is null
   or p_note_id !~ '^[A-Za-z0-9_-]{16,96}$'
   or p_patient_id is null or p_patient_id='' or p_patient_id<>btrim(p_patient_id)
   or length(p_patient_id)>512
   or p_clinic_id is null or p_clinic_id='' or p_clinic_id<>btrim(p_clinic_id)
   or length(p_clinic_id)>256 or p_registry_seq is null or p_registry_seq<=0
   or p_body is null or length(p_body) not between 1 and 2000
   or p_body<>btrim(p_body) then
   raise exception 'invalid_exact_clinical_note' using errcode='22023';
 end if;
 select expires_at into v_enrolled_until
   from app_private.qa_exact_clinical_note_enrollment
   where tenant_id=v_actor and enabled for share;
 if not found or v_enrolled_until<=clock_timestamp() then
   raise exception 'exact_clinical_note_qa_not_enrolled' using errcode='42501';
 end if;
 -- Share-lock authoritative registry PK+clinic; names/phones are never used.
 select s.server_seq into v_registry_seq from public.sync_rows s
   where s.user_id=v_actor and s.entity='patients' and s.id=p_patient_id
     and s.clinic_id=p_clinic_id and not s._deleted
     and (nullif(s.payload->>'id','') is null or s.payload->>'id'=s.id)
     and (nullif(s.payload->>'clinic_id','') is null or s.payload->>'clinic_id'=s.clinic_id)
     and (nullif(s.payload->>'clinic','') is null or s.payload->>'clinic'=s.clinic_id)
   for share;
 if not found or v_registry_seq is null or v_registry_seq<=0 then
   raise exception 'exact_clinical_note_registry_unavailable' using errcode='42501';
 end if;
 perform app_private.write_license_state();
 v_ro := public.clinic_readonly_set(v_actor);
 if v_ro is not null and exists(select 1 from jsonb_array_elements_text(v_ro) c(value)
   where c.value=p_clinic_id) then
   raise exception 'exact_clinical_note_readonly' using errcode='42501';
 end if;
 if v_enrolled_until<=clock_timestamp() then
   raise exception 'exact_clinical_note_qa_not_enrolled' using errcode='42501';
 end if;
 select * into v_saved from app_private.qa_exact_clinical_notes
   where tenant_id=v_actor and note_id=p_note_id;
 if not found then
   if v_registry_seq is distinct from p_registry_seq then
     return jsonb_build_object('protocol',1,'actor',v_actor,'state','conflict',
       'note_id',p_note_id,'patient_id',p_patient_id,'clinic_id',p_clinic_id);
   end if;
   insert into app_private.qa_exact_clinical_notes(tenant_id,note_id,clinic_id,patient_id,registry_seq,body)
    values(v_actor,p_note_id,p_clinic_id,p_patient_id,p_registry_seq,p_body)
    on conflict(tenant_id,note_id) do nothing returning * into v_saved;
   v_inserted := found;
   if not v_inserted then
     select * into strict v_saved from app_private.qa_exact_clinical_notes
       where tenant_id=v_actor and note_id=p_note_id;
   end if;
 end if;
 if v_saved.patient_id is distinct from p_patient_id
   or v_saved.clinic_id is distinct from p_clinic_id
   or v_saved.registry_seq is distinct from p_registry_seq
   or v_saved.body is distinct from p_body then
   raise exception 'exact_clinical_note_id_reused' using errcode='22023';
 end if;
 return jsonb_build_object('protocol',1,'actor',v_actor,
   'state',case when v_inserted then 'applied' else 'already_applied' end,
   'note_id',p_note_id,'patient_id',p_patient_id,'clinic_id',p_clinic_id,
   'created_at',v_saved.created_at);
end
$fn$;

-- Owner can read existing exact notes after QA write enrollment expires.
-- The page is not a complete medical history or a legacy identity proof.
create or replace function public.fetch_exact_clinical_notes_v1(
 p_actor_id uuid,p_patient_id text,p_clinic_id text,p_before_created timestamptz default null,
 p_before_id text default null,p_limit integer default 20)
returns jsonb language plpgsql stable security definer set search_path=''
as $fn$
declare v_actor uuid := app_private.exact_clinical_note_owner_v1(p_actor_id); v_page jsonb;
begin
 if p_patient_id is null or p_patient_id='' or p_patient_id<>btrim(p_patient_id)
   or length(p_patient_id)>512 or p_clinic_id is null or p_clinic_id=''
   or p_clinic_id<>btrim(p_clinic_id) or length(p_clinic_id)>256
   or p_limit is null or p_limit<1 or p_limit>20
   or (p_before_created is null)<>(p_before_id is null)
   or (p_before_created is not null and not isfinite(p_before_created))
   or (p_before_id is not null and p_before_id !~ '^[A-Za-z0-9_-]{16,96}$') then
   raise exception 'invalid_exact_clinical_note_page' using errcode='22023';
 end if;
 if not exists(select 1 from public.sync_rows s where s.user_id=v_actor
   and s.entity='patients' and s.id=p_patient_id and s.clinic_id=p_clinic_id
   and not s._deleted
   and (nullif(s.payload->>'id','') is null or s.payload->>'id'=s.id)
   and (nullif(s.payload->>'clinic_id','') is null or s.payload->>'clinic_id'=s.clinic_id)
   and (nullif(s.payload->>'clinic','') is null or s.payload->>'clinic'=s.clinic_id)) then
   raise exception 'exact_clinical_note_registry_unavailable' using errcode='42501';
 end if;
 with limited as materialized (
   select n.note_id,n.body,n.created_at from app_private.qa_exact_clinical_notes n
    where n.tenant_id=v_actor and n.clinic_id=p_clinic_id and n.patient_id=p_patient_id
      and (p_before_created is null or (n.created_at,n.note_id collate "C")<(p_before_created,p_before_id collate "C"))
    order by n.created_at desc,n.note_id collate "C" desc limit p_limit+1
 ), visible as (
   select * from limited order by created_at desc,note_id collate "C" desc limit p_limit
 )
 select jsonb_build_object('protocol',1,'actor',v_actor,'patient_id',p_patient_id,
   'clinic_id',p_clinic_id,'legacy_history_unverified',true,
   'rows',coalesce((select jsonb_agg(jsonb_build_object(
     'id',note_id,'body',body,'created_at',created_at)
     order by created_at desc,note_id collate "C" desc) from visible),'[]'::jsonb),
   'next',case when (select count(*) from limited)>p_limit
     then (select jsonb_build_object('created_at',created_at,'id',note_id)
       from visible order by created_at,note_id collate "C" limit 1) else null end)
 into v_page;
 return v_page;
end
$fn$;

revoke all on function public.qa_exact_clinical_note_capability_v1(uuid),
 public.qa_append_exact_clinical_note_v1(integer,uuid,text,text,text,bigint,text),
 public.fetch_exact_clinical_notes_v1(uuid,text,text,timestamptz,text,integer) from public,anon;
grant execute on function public.qa_exact_clinical_note_capability_v1(uuid),
 public.qa_append_exact_clinical_note_v1(integer,uuid,text,text,text,bigint,text),
 public.fetch_exact_clinical_notes_v1(uuid,text,text,timestamptz,text,integer) to authenticated;
notify pgrst,'reload schema';
commit;
