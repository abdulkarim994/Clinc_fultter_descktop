import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const {PGlite}=await import(process.env.PGLITE_MODULE||'@electric-sql/pglite');
const db=new PGlite();
const root=new URL('../../',import.meta.url);
const migration=readFileSync(new URL('supabase/migrations/20261225051433_patient_exact_view_summary.sql',root),'utf8');
try {
  await db.exec(`create role anon; create role authenticated; create schema auth; create schema app_private;
  create table sync_rows(user_id uuid,entity text,id text,clinic_id text,payload jsonb,_deleted bool default false);
  create function auth.uid() returns uuid language sql as $$select '11111111-1111-1111-1111-111111111111'::uuid$$;
  create function app_private.my_tenant() returns uuid language sql as $$select auth.uid()$$;
  create function app_private.my_clinics() returns text[] language sql as $$select array['A']::text[]$$;
  create function app_private.member_has_permission(text) returns bool language sql as $$select true$$;
  create function app_private.can_see_row(text,text,text,jsonb) returns bool language sql as $$select $3='A'$$;
  create function app_private.project_member_payload(text,text,jsonb) returns jsonb language sql as $$select $3$$;
  create function app_private.m_truthy(j jsonb) returns bool language sql as $$select case when j is null then false else case jsonb_typeof(j) when 'boolean' then j='true'::jsonb when 'number' then j<>'0'::jsonb when 'string' then (j#>>'{}')<>'' when 'null' then false else true end end$$;
  insert into sync_rows values
   (auth.uid(),'patients','p1','A','{"name":"synthetic patient","phone":"000","file_code":"T001"}',false),
   (auth.uid(),'records','r1','A','{"id":"r1","patient_id":"p1","amount":100.25}',false),
   (auth.uid(),'records','r2','A','{"id":"r2","patient_id":"p1","amount":200.30,"isDebt":true}',false),
   (auth.uid(),'records','r3','A','{"id":"r3","patient_id":"p1","amount":50.10,"isDebtPayment":true,"debtId":"d1"}',false),
   (auth.uid(),'records','r5','A','{"id":"r5","patient_id":"p1","amount":0,"isDebtPayment":true,"debtId":"d1"}',false),
   (auth.uid(),'records','r4','A','{"id":"r4","patient_id":"p1","amount":10.25,"isAnalysis":true}',false),
   (auth.uid(),'debts','d1','A','{"id":"d1","patient_id":"p1","recordId":"r2","totalAmount":200.30,"paidAmount":50.10,"remaining":150.20}',false),
   (auth.uid(),'prosthetics','p2','A','{"id":"p2","patient_id":"p1","total":150.40}',false),
   (auth.uid(),'debts','d2','A','{"id":"d2","patient_id":"p1","total":80.20,"paidAmount":20.10,"remaining":60.10}',false),
   (auth.uid(),'records','hidden','B','{"patient_id":"p1","amount":999}',false),
   (auth.uid(),'records','deleted','A','{"patient_id":"p1","amount":999}',true),
   (auth.uid(),'records','legacy','A','{"patient_name":"synthetic patient","amount":999}',false),
   ('22222222-2222-2222-2222-222222222222','records','other','A','{"patient_id":"p1","amount":999}',false);`);
  await db.exec(migration);
  const read=async()=>(await db.query("select public.fetch_patient_exact_view_summary('p1','A') s")).rows[0].s;
  let s=await read();
  assert.deepEqual(s.known_financial_cents,{gross:54140,paid:33110,remaining:21030});
  assert.equal(s.exact_visible_record_count,5); assert.equal(s.exact_visible_visit_count,3); assert.equal(s.financial_is_final,false); assert.equal(s.has_unlinked_name_matches,true); assert.equal(s.identity_scope,'exact_registry_id');
  assert.deepEqual(Object.keys(s.basic).sort(),['file_code','id','name','phone']);
  await assert.rejects(db.query("select public.fetch_patient_exact_view_summary('p1','B')"),/patient_summary_forbidden/);
  await assert.rejects(db.query("select public.fetch_patient_exact_view_summary('wrong','A')"),/patient_registry_unavailable/);
  await db.exec(`insert into sync_rows values (auth.uid(),'records','bad','A','{"patient_id":"p1","amount":"12abc"}',false);`);
  assert.equal((await read()).known_financial_cents,null);
  await db.exec("delete from sync_rows where id='bad'; update sync_rows set payload=jsonb_set(payload,'{remaining}','151.20') where id='d1'");
  assert.equal((await read()).known_financial_cents,null);
  await db.exec("update sync_rows set payload=jsonb_set(payload,'{remaining}','150.20') where id='d1'; update sync_rows set payload=jsonb_set(payload,'{amount}','201.30') where id='r2'");
  assert.equal((await read()).known_financial_cents,null);
  await db.exec("update sync_rows set payload=jsonb_set(payload,'{amount}','200.30') where id='r2'; create or replace function app_private.member_has_permission(text) returns bool language sql as $$select $1<>'finance'$$;");
  assert.equal((await read()).known_financial_cents,null);
  assert.equal((await db.query("select has_function_privilege('anon','public.fetch_patient_exact_view_summary(text,text)','execute') a")).rows[0].a,false);
  await db.exec(readFileSync(new URL('supabase/rollback/20261225051433_patient_exact_view_summary.sql',root),'utf8'));
  assert.equal((await db.query("select to_regprocedure('public.fetch_patient_exact_view_summary(text,text)') is null removed")).rows[0].removed,true);
  console.log('PASS: exact modern patient subtotal accounting (no double payment), tenant/clinic fence, tombstones, legacy uncertainty, basic projection, malformed amount and finance permission refusal, anon denial, rollback. Synthetic permission helpers only; not production or full legacy equivalence.');
} finally {await db.close();}
