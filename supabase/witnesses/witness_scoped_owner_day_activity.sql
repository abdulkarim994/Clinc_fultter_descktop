-- SOURCE-ONLY witness for a separately authorized DISPOSABLE migrated DB.
-- Synthetic actors/settings/rows; no production execution. Transaction rolls back.
\set ON_ERROR_STOP on
begin;
do $$
declare a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid(); r jsonb;
begin
  insert into auth.users(id,instance_id,aud,role,email) values
    (a,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',a::text||'@example.invalid'),
    (b,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',b::text||'@example.invalid');
  insert into public.sync_rows(user_id,entity,id,payload,_hlc,_deleted) values
    (a,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}','1700000000000:1',false),
    (b,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}','1700000000000:1',false);
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted) values
    (a,'appointments','qa-appt','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-31"}','1700000000000:1',false),
    (a,'appointments','qa-break','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-31","isBreak":true}','1700000000000:1',false),
    (a,'records','qa-record','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-31","amount":500}','1700000000000:1',false),
    (a,'records','qa-other-day','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2027-01-01","amount":500}','1700000000000:1',false),
    (a,'prosthetics','qa-pros','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-31","amount":500}','1700000000000:1',false),
    (a,'records','qa-other-clinic','Other Clinic','{"clinic":"Other Clinic","clinic_id":"Other Clinic","date":"2026-12-31"}','1700000000000:1',false),
    (b,'records','foreign-row','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-31"}','1700000000000:1',false),
    (a,'appointments','tombstone','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-31"}','1700000000000:1',true);
  perform set_config('request.jwt.claims',json_build_object('sub',a,'role','authenticated')::text,true);
  perform set_config('role','authenticated',true);
  r:=public.scoped_owner_day_activity_v1('QA Clinic','2026-12-31');
  if r->>'scope' is distinct from 'exact_assigned_live_rows_only' or
     r->'counts' is distinct from '{"appointment_rows":2,"record_rows":1,"prosthetic_rows":1}'::jsonb
     or r?'income' or r?'rows' then
    raise exception 'day activity count, tenant/clinic/date isolation or projection mismatch';
  end if;
  r:=public.scoped_owner_day_activity_v1('QA Clinic','2026-12-30');
  if r->'counts' is distinct from '{"appointment_rows":0,"record_rows":0,"prosthetic_rows":0}'::jsonb then
    raise exception 'verified empty exact-day count mismatch';
  end if;
  begin
    perform public.scoped_owner_day_activity_v1('Other Clinic','2026-12-31');
    raise exception 'wrong-clinic day activity allowed';
  exception when insufficient_privilege then null; end;
end $$;
rollback;
