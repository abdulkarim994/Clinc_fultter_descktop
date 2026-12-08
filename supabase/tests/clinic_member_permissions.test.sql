-- pgTAP contract tests for migration 0143. Fixture is rolled back.
\set ON_ERROR_STOP on
begin;
select plan(47);
select has_function('app_private','member_has_permission',ARRAY['text']);
select has_function('app_private','project_member_payload',ARRAY['text','text','jsonb']);
select has_function('app_private','can_see_row',ARRAY['text','text','text','jsonb']);
select has_function('app_private','can_write_row',ARRAY['text','text','text','text']);
select has_table('public','member_sync_rows');
select has_column('app_private','tenant_members','permissions');
select is((select count(*) from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='app_private' and p.proname='member_has_permission' and has_function_privilege('anon',p.oid,'EXECUTE')),0::bigint,'anonymous callers cannot execute permission helper');
select is((select count(*) from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname='public' and c.relname='sync_rows' and has_table_privilege('authenticated',c.oid,'SELECT')),0::bigint,'raw sync_rows is not direct authenticated read surface');
select is((select count(*) from pg_policies where tablename='sync_rows' and policyname='sync_rows_select'),1::bigint,'sync_rows SELECT policy exists');
select is((select count(*) from pg_policies where tablename='sync_rows' and policyname='sync_rows_update'),1::bigint,'sync_rows UPDATE policy exists');
insert into auth.users(id,email) values
 ('aaaaaaaa-0000-4000-8000-000000000001','owner@example.invalid'),
 ('aaaaaaaa-0000-4000-8000-000000000002','clinic-a@example.invalid'),
 ('aaaaaaaa-0000-4000-8000-000000000003','clinic-b@example.invalid'),
 ('aaaaaaaa-0000-4000-8000-000000000004','other-owner@example.invalid'),
 ('aaaaaaaa-0000-4000-8000-000000000005','other-clinic@example.invalid'),
 ('aaaaaaaa-0000-4000-8000-000000000006','finance-only@example.invalid');
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000001','role','authenticated')::text,true);
select ok(app_private.member_has_permission('finance'),'owner keeps finance permission');
select ok(app_private.can_write_row('appointments','a','clinic-a',null) is null,'owner can write appointment');
insert into app_private.tenant_members(user_id,tenant_id,role,permissions) values
 ('aaaaaaaa-0000-4000-8000-000000000002','aaaaaaaa-0000-4000-8000-000000000001','clinic','{"patients_records":true,"xrays":false,"finance":false,"inventory":false}'),
 ('aaaaaaaa-0000-4000-8000-000000000003','aaaaaaaa-0000-4000-8000-000000000001','clinic','{"patients_records":false,"xrays":false,"finance":false,"inventory":false}'),
 ('aaaaaaaa-0000-4000-8000-000000000005','aaaaaaaa-0000-4000-8000-000000000004','clinic','{"patients_records":true,"xrays":false,"finance":true,"inventory":false}'),
 ('aaaaaaaa-0000-4000-8000-000000000006','aaaaaaaa-0000-4000-8000-000000000001','clinic','{"patients_records":false,"xrays":false,"finance":true,"inventory":false}');
insert into app_private.member_clinics(user_id,clinic_id) values
 ('aaaaaaaa-0000-4000-8000-000000000002','clinic-a'),
 ('aaaaaaaa-0000-4000-8000-000000000003','clinic-b'),
 ('aaaaaaaa-0000-4000-8000-000000000005','clinic-a'),
 ('aaaaaaaa-0000-4000-8000-000000000006','clinic-a');
insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_hlc,_deleted) values
 ('aaaaaaaa-0000-4000-8000-000000000001','records','record-a','clinic-a','{"patient_id":"p1","patient_name":"Patient A","diagnosis":"clinical detail","amount":150,"payment":"cash","doctorShare":30}','0000000000001-0000-owner',false),
 -- record_saver writes reports and free-form clinical notes onto debt rows too.
 ('aaaaaaaa-0000-4000-8000-000000000001','debts','debt-a','clinic-a',
  '{"id":"debt-a","patient_id":"p1","patient_name":"Patient A","name":"Patient A","phone":"0912345678","clinic":"clinic-a","clinic_id":"clinic-a","date":"2026-12-08","type":"prosthetic","status":"partial","total":150,"totalAmount":150,"total_amount":150,"paidAmount":50,"paid_amount":50,"remaining":100,"labValue":40,"labPaid":40,"doctorEarned":3,"payment":"cash","recordId":"record-a","prostheticId":"prosthetic-a","notes":"clinical detail","service":"specific treatment","report":[{"tooth":"16","diagnosis":"clinical detail"}],"reportMeta":{"history":"clinical detail"},"data":"{\"diagnosis\":\"clinical detail\"}","audit":{"old":{"report":"clinical detail"}},"installments":[{"id":"payment-a","amount":50,"docAmount":3,"date":"2026-12-08","incomeDate":"2026-12-07","payment":"cash","recordId":"payment-record-a","createdAt":1000,"notes":"clinical detail","report":{"diagnosis":"clinical detail"},"extra":{"diagnosis":"clinical detail"}},{"id":"payment-deleted","amount":10,"_deleted":true}]}'::jsonb,
  '0000000000001-0000-owner',false),
 ('aaaaaaaa-0000-4000-8000-000000000001','debts','debt-b','clinic-b','{"id":"debt-b","total":20,"report":{"diagnosis":"other clinic"}}','0000000000001-0000-owner',false);
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000002','role','authenticated')::text,true);
select ok(not app_private.member_has_permission('finance'),'finance defaults closed');
select ok(app_private.can_see_row('records','record-a','clinic-a','{}'::jsonb),'clinical grant permits assigned records');
select is((select payload->>'amount' from public.member_sync_rows where user_id='aaaaaaaa-0000-4000-8000-000000000001' and entity='records' and id='record-a'),null,'clinical sync projection removes financial fields');
select is((select payload->>'diagnosis' from public.member_sync_rows where user_id='aaaaaaaa-0000-4000-8000-000000000001' and entity='records' and id='record-a'),'clinical detail','clinical sync projection preserves clinical fields');
select ok(app_private.can_write_row('records','r','clinic-a',null)='clinic_forbidden','records are not writable');
select ok(app_private.can_write_row('appointments','a','clinic-a',null) is null,'appointments writable in assigned clinic');
select ok(app_private.can_write_row('appointments','a','clinic-b',null)='clinic_forbidden','other clinic rejected');
select is(public.my_membership()->>'permission_epoch',public.my_membership()->>'epoch','membership exposes the permission epoch');
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000003','role','authenticated')::text,true);
select ok(not app_private.can_see_row('appointments','a','clinic-a','{}'::jsonb),'second clinic cannot read the first clinic');
select ok(app_private.can_see_row('appointments','b','clinic-b','{}'::jsonb),'second clinic can read its assigned clinic');
select ok(not app_private.can_see_row('records','r','clinic-b','{"amount":10}'::jsonb),'records hidden without grant');
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000005','role','authenticated')::text,true);
select is((select count(*) from public.member_sync_rows where user_id='aaaaaaaa-0000-4000-8000-000000000001' and entity='records' and id='record-a'),0::bigint,'member from another center cannot read tenant rows');
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000002','role','authenticated')::text,true);
select ok(app_private.can_see_row('appointments','a','clinic-a','{}'::jsonb),'appointments visible in assigned clinic');
select is(app_private.project_member_payload('records','r','{"amount":10,"patient_name":"A","clinic":"clinic-a"}'::jsonb)->>'amount',null,'finance key projected out');
select is(app_private.project_member_payload('records','r','{"patient_name":"A","clinic":"clinic-a"}'::jsonb)->>'patient_name','A','clinical identity survives');
select ok(app_private.can_see_row('settings','cfg:s:bookingSystem',null,'{"value":{"v":"queue"}}'::jsonb),
  'clinic receives the owner booking mode');
select is(app_private.project_member_payload('settings','app.config','{"value":{"bookingSystem":"queue","clinics":["clinic-a","clinic-b"],"staff":{"secret":"hidden"},"doctorPct":50}}'::jsonb)->'value'->>'bookingSystem','queue',
  'legacy aggregate carries the booking mode');
select is(app_private.project_member_payload('settings','app.config','{"value":{"bookingSystem":"queue","clinics":["clinic-a","clinic-b"],"staff":{"secret":"hidden"},"doctorPct":50}}'::jsonb)->'value',
  '{"centerName":"","bookingSystem":"queue","clinics":["clinic-a"],"setupStep":3}'::jsonb,
  'legacy aggregate strips sensitive settings and unassigned clinics');
select is((select count(*) from public.member_sync_rows where entity='debts'),0::bigint,
  'clinical permission alone does not disclose debts');

-- Financial permission must not disclose the clinical copies stored on debts.
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000006','role','authenticated')::text,true);
set local role authenticated;
select is((select payload from public.member_sync_rows where entity='debts' and id='debt-a'),
  '{"id":"debt-a","patient_id":"p1","patient_name":"Patient A","name":"Patient A","phone":"0912345678","clinic":"clinic-a","clinic_id":"clinic-a","date":"2026-12-08","type":"prosthetic","status":"partial","total":150,"totalAmount":150,"total_amount":150,"paidAmount":50,"paid_amount":50,"remaining":100,"labValue":40,"labPaid":40,"doctorEarned":3,"payment":"cash","recordId":"record-a","prostheticId":"prosthetic-a","installments":[{"id":"payment-a","amount":50,"docAmount":3,"date":"2026-12-08","incomeDate":"2026-12-07","payment":"cash","recordId":"payment-record-a","createdAt":1000},{"id":"payment-deleted","amount":10,"_deleted":true}]}'::jsonb,
  'finance-only debt view retains balances and payment history without clinical or arbitrary fields');
select is(app_private.project_member_payload('debts','malformed',
  '{"id":"malformed","amount":{"report":"hidden"},"payment":[{"notes":"hidden"}],"installments":[null,"hidden",{"id":"payment","amount":{"report":"hidden"},"payment":["hidden"],"notes":"hidden"}]}'::jsonb),
  '{"id":"malformed","installments":[{"id":"payment"}]}'::jsonb,
  'finance-only projection rejects containers in scalar fields and sanitizes every installment');
select is((select count(*) from public.member_sync_rows where entity='debts' and id='debt-b'),0::bigint,
  'finance-only debt reader cannot read an unassigned clinic');
reset role;
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000001','role','authenticated')::text,true);
select is((select payload from public.member_sync_rows where entity='debts' and id='debt-a'),
  (select payload from public.sync_rows where entity='debts' and id='debt-a'),
  'owner retains the complete debt payload');
update app_private.tenant_members set permissions=jsonb_set(permissions,'{patients_records}','true')
 where user_id='aaaaaaaa-0000-4000-8000-000000000006';
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000006','role','authenticated')::text,true);
select is((select payload from public.member_sync_rows where entity='debts' and id='debt-a'),
  (select payload from public.sync_rows where entity='debts' and id='debt-a'),
  'clinic with both finance and clinical permissions retains the complete debt payload');
select set_config('request.jwt.claims',json_build_object('sub','aaaaaaaa-0000-4000-8000-000000000002','role','authenticated')::text,true);

-- Exercise PostgREST-equivalent privileges as the authenticated database role,
-- rather than inferring behavior from catalog grants alone.
set local role authenticated;
select throws_ok($sql$select * from public.sync_rows limit 1$sql$,'42501',null,
  'authenticated cannot SELECT raw sync_rows');
select throws_ok($sql$insert into public.sync_rows(user_id,entity,id,payload) values ('aaaaaaaa-0000-4000-8000-000000000001','appointments','raw-insert','{}'::jsonb)$sql$,'42501',null,
  'authenticated cannot INSERT raw sync_rows');
select throws_ok($sql$update public.sync_rows set payload='{}'::jsonb where id='record-a'$sql$,'42501',null,
  'authenticated cannot UPDATE raw sync_rows');
select throws_ok($sql$delete from public.sync_rows where id='record-a'$sql$,'42501',null,
  'authenticated cannot DELETE raw sync_rows');
select is((select count(*) from public.member_sync_rows where user_id='aaaaaaaa-0000-4000-8000-000000000001' and entity='records' and id='record-a'),1::bigint,
  'authenticated can SELECT the projected member view');
select is((select payload->>'amount' from public.member_sync_rows where user_id='aaaaaaaa-0000-4000-8000-000000000001' and entity='records' and id='record-a'),null,
  'authenticated view response strips financial keys');
select is((select payload->>'diagnosis' from public.member_sync_rows where user_id='aaaaaaaa-0000-4000-8000-000000000001' and entity='records' and id='record-a'),'clinical detail',
  'authenticated view response keeps granted clinical fields');
select throws_ok($sql$update app_private.tenant_members set permissions='{"finance":true}'::jsonb where user_id='aaaaaaaa-0000-4000-8000-000000000002'$sql$,'42501',null,
  'authenticated cannot directly tamper with member permissions');
select is(public.apply_changes('[{"op_id":"sql-guard-record","entity":"records","id":"record-a","action":"upsert","row":{"id":"record-a","clinic_id":"clinic-a","clinic":"clinic-a","diagnosis":"tampered"}}]'::jsonb)->'results'->0->>'rejected','clinic_forbidden',
  'apply_changes rejects non-booking entity writes');
select is(public.apply_changes('[{"op_id":"sql-guard-config","entity":"settings","id":"cfg:s:finance","action":"upsert","row":{"id":"cfg:s:finance","clinic_id":"clinic-a","value":{"v":true}}}]'::jsonb)->'results'->0->>'rejected','clinic_forbidden',
  'apply_changes rejects settings-based permission tampering');
select is(public.apply_changes('[{"op_id":"sql-guard-membership","entity":"tenant_members","id":"aaaaaaaa-0000-4000-8000-000000000002","action":"upsert","row":{"id":"aaaaaaaa-0000-4000-8000-000000000002","clinic_id":"clinic-a","permissions":{"finance":true}}}]'::jsonb)->'results'->0->>'rejected','clinic_forbidden',
  'apply_changes rejects membership permission writes');
reset role;

select * from finish();
rollback;

