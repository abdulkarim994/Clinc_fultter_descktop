-- Disposable EMPTY PostgreSQL fixture only: it deliberately supplies mock
-- tenant/member projection functions and a synthetic projected row table.
-- Never execute this witness against a connected or existing Supabase project.
\set ON_ERROR_STOP on
begin;
create role anon;
create role authenticated;
create schema auth;
create schema app_private;
create function auth.uid() returns uuid language sql stable as
$$select '11111111-1111-1111-1111-111111111111'::uuid$$;
create function app_private.my_tenant() returns uuid language sql stable as
$$select auth.uid()$$;
create function app_private.my_clinics() returns text[] language sql stable as
$$select null::text[]$$;
create function public.clinic_names(uuid) returns jsonb language sql stable as
$$select '["clinic-a"]'::jsonb$$;
create table public.member_sync_rows (
  user_id uuid, entity text, id text, payload jsonb, clinic_id text,
  _deleted boolean, txid bigint, server_seq bigint
);
grant usage on schema auth,app_private to authenticated;
grant select on member_sync_rows to authenticated;
insert into member_sync_rows values
(auth.uid(),'settings','app.config',jsonb_build_object('value',jsonb_build_object(
  'centerName','Clinic','clinics',jsonb_build_array('clinic-a'),'setupStep',3,
  'patientMedical',repeat('MEDICAL_PRIVATE',10000),
  'treatmentPlans',repeat('PLAN_PRIVATE',10000))),null,false,1,1),
(auth.uid(),'settings','cfg:s:patientMedical.p1','{"value":{"v":"MEDICAL_PRIVATE"}}',null,false,2,2),
(auth.uid(),'settings','tp:p1','{"value":{"v":"PLAN_PRIVATE"}}',null,false,3,3),
(auth.uid(),'settings','cfg:s:logo','{"value":{"v":"IMAGE_PRIVATE"}}',null,false,4,4),
(auth.uid(),'employees','payroll','{"note":"PAYROLL_PRIVATE"}',null,false,5,5);
\ir ../migrations/20261225051439_sparse_sync_scope.sql
set local role authenticated;
do $$
declare r jsonb := public.pull_sparse_scope_v1();
begin
  if r->>'error' is distinct from 'sparse_control_unsupported'
    or jsonb_array_length(r->'rows') <> 0
  then raise exception 'legacy-only config must fail closed'; end if;
end $$;
reset role;
insert into member_sync_rows values
(auth.uid(),'settings','cfg:s:centerName','{"id":"cfg:s:centerName","value":{"v":"Clinic"}}',null,false,6,6),
(auth.uid(),'settings','cfg:l:clinics:clinic-a','{"id":"cfg:l:clinics:clinic-a","value":{"v":"clinic-a","o":0}}',null,false,7,7),
(auth.uid(),'settings','cfg:s:setupStep','{"id":"cfg:s:setupStep","value":{"v":3}}',null,false,8,8),
(auth.uid(),'settings','cfg:s:bookingSystem','{"value":{"v":"queue"}}',null,false,9,9);
set local role authenticated;
do $$
declare r jsonb := public.pull_sparse_scope_v1();
begin
  if r ? 'error' or r->>'control_contract' is distinct from '2'
     or jsonb_array_length(r->'rows') <> 4
     or r::text like '%_PRIVATE%'
     or exists (select 1 from jsonb_array_elements(r->'rows') e
                where e->>'id' not in ('cfg:s:centerName','cfg:l:clinics:clinic-a',
                                       'cfg:s:setupStep','cfg:s:bookingSystem'))
  then raise exception 'safe control rows missing or sensitive payload transferred'; end if;
end $$;
reset role;
insert into member_sync_rows values
(auth.uid(),'settings','staff:admin','{"value":{"hash":"STAFF_PRIVATE"}}',null,false,10,10);
set local role authenticated;
do $$
declare r jsonb := public.pull_sparse_scope_v1();
begin
  if r->>'error' is distinct from 'sparse_control_unsupported'
    or jsonb_array_length(r->'rows') <> 0 or r::text like '%STAFF_PRIVATE%'
  then raise exception 'staff control bypass or credential transfer'; end if;
end $$;
reset role;
delete from member_sync_rows where id='staff:admin';
update member_sync_rows set payload='{"value":{"v":{"medical":"PRIVATE"}}}'
 where id='cfg:s:centerName';
set local role authenticated;
do $$
declare r jsonb := public.pull_sparse_scope_v1();
begin
  if r->>'error' is distinct from 'sparse_control_unsupported'
    or jsonb_array_length(r->'rows') <> 0
  then raise exception 'malformed allowed key was silently omitted'; end if;
end $$;
reset role;
rollback;
