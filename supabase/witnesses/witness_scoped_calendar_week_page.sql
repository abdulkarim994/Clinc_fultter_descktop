-- SOURCE WITNESS, for separately authorized disposable migrated DB only.
-- Synthetic rows/roles only; do not run against production. Rollback fixtures.
\set ON_ERROR_STOP on
begin;
do $$
declare
  a uuid:=gen_random_uuid(); b uuid:=gen_random_uuid();
  r jsonb; n jsonb; i int;
begin
  insert into auth.users(id,instance_id,aud,role,email) values
    (a,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',a::text||'@example.invalid'),
    (b,'00000000-0000-0000-0000-000000000000','authenticated','authenticated',b::text||'@example.invalid');
  insert into public.sync_rows(user_id,entity,id,payload,_hlc,_deleted) values
    (a,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}','1700000000000:1',false),
    (b,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}','1700000000000:1',false);
  for i in 1..21 loop
    insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted)
      values (a,'appointments','qa-'||lpad(i::text,3,'0'),'QA Clinic',
        '{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-28","patient_name":"Synthetic","notes":"not projected"}',
        '1700000000000:1',false);
  end loop;
  insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted) values
    (b,'appointments','foreign','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-28"}','1700000000000:1',false),
    (a,'appointments','wrong-clinic','Other Clinic','{"clinic":"Other Clinic","clinic_id":"Other Clinic","date":"2026-12-28"}','1700000000000:1',false),
    (a,'appointments','tombstone','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2026-12-28"}','1700000000000:1',true),
    (a,'appointments','outside','QA Clinic','{"clinic":"QA Clinic","clinic_id":"QA Clinic","date":"2027-01-02"}','1700000000000:1',false);
  perform set_config('request.jwt.claims',json_build_object('sub',a,'role','authenticated')::text,true);
  perform set_config('role','authenticated',true);
  r:=public.scoped_calendar_week_page_v1('QA Clinic','2026-12-26','2027-01-02');
  if jsonb_array_length(r->'rows')<>20 or r->>'has_more'<>'true'
     or r->'next'->>'id'<>'qa-020' or r->'rows'->0->>'id'<>'qa-001'
     or exists(select 1 from jsonb_array_elements(r->'rows') j where j ? 'notes') then
    raise exception 'calendar first page, projection, or boundary mismatch';
  end if;
  n:=public.scoped_calendar_week_page_v1('QA Clinic','2026-12-26','2027-01-02','2026-12-28','qa-020');
  if jsonb_array_length(n->'rows')<>1 or n->'rows'->0->>'id'<>'qa-021'
     or n->>'has_more'<>'false' then
    raise exception 'calendar keyset, foreign tenant/clinic, tombstone or date mismatch';
  end if;
  begin
    perform public.scoped_calendar_week_page_v1('Other Clinic','2026-12-26','2027-01-02');
    raise exception 'calendar wrong clinic allowed';
  exception when insufficient_privilege then null; end;
end $$;
rollback;
