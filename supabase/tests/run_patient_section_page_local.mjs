// Isolated PostgreSQL/WASM fixture; no network or production data.
// node supabase/tests/run_patient_section_page_local.mjs <PGlite npm prefix>
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
const prefix=process.argv[2];
if (!prefix) throw new Error('PGlite npm prefix required');
const {PGlite}=await import(pathToFileURL(resolve(prefix,'node_modules/@electric-sql/pglite/dist/index.js')).href);
const db=new PGlite();
const owner='aaaaaaaa-0000-4000-8000-000000000001';
const clinic='aaaaaaaa-0000-4000-8000-000000000002';
const outsider='aaaaaaaa-0000-4000-8000-000000000003';
const finance='aaaaaaaa-0000-4000-8000-000000000004';
const revoked='aaaaaaaa-0000-4000-8000-000000000005';
const migration=async name=>readFile(new URL('../migrations/'+name,import.meta.url),'utf8');
let passed=0;
const check=(name,fn)=>{fn();passed++;console.log('PASS '+name)};
const auth=async uid=>{
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)",[uid]);
  await db.exec('set role authenticated');
};
const page=async (...args)=>(await db.query(
  "select public.fetch_patient_section_page($1,'records',$2,$3,$4,$5) as p",args)).rows[0].p;
try {
 await db.exec(`
 create role authenticated; create role anon;
 create schema auth; create schema app_private;
 create function auth.uid() returns uuid language sql stable as $$
   select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
 $$;
 create table app_private.tenant_members(user_id uuid primary key,tenant_id uuid,role text,permissions jsonb,active boolean default true,revoked_at timestamptz);
 create table app_private.member_clinics(user_id uuid,clinic_id text);
 create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,
   _hlc text,_deleted boolean not null default false,_origin text,server_seq bigint default 1,
   updated_at timestamptz default now(),txid bigint not null,internal_secret text default 'do not leak',
   primary key(user_id,entity,id));
 `);
 // Exercise real permission + projection function definitions, not mocks.
 const tenantSql=await migration('0120_isolation_membership.sql');
 await db.exec(tenantSql.slice(tenantSql.indexOf('create or replace function app_private.my_tenant()'),
   tenantSql.indexOf('-- ───────────────────────── my_clinics()')));
 const grantsSql=await migration('0143_enforce_clinic_member_permissions.sql');
 await db.exec(grantsSql.slice(grantsSql.indexOf('create or replace function app_private.member_has_permission('),
   grantsSql.indexOf('-- RLS filters rows')));
 const indexSql=await migration('0139_patient_history_tombstones.sql');
 await db.exec(indexSql.slice(indexSql.indexOf('create index'), indexSql.indexOf('CREATE OR REPLACE FUNCTION')));
 await db.exec(await migration('20261225051515_patient_exact_sections.sql'));
 await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
 values ($1,$2,'clinic','{"patients_records":true,"finance":false}',true),
 ($3,$2,'clinic','{"patients_records":false,"finance":true}',true),
 ($4,$2,'clinic','{"patients_records":true}',false)`,[clinic,owner,finance,revoked]);
 await db.query("insert into app_private.member_clinics values ($1,'A'),($2,'A'),($3,'A')",[clinic,finance,revoked]);
 await db.query(`insert into sync_rows(user_id,entity,id,payload,clinic_id,txid,_deleted) values
 ($1,'patients','p1','{"name":"اسم اختبار مركب"}','A',1,false),
 ($1,'patients','p2','{"name":"اسم اختبار مركب"}','A',1,false),
 ($1,'patients','p3','{"name":"مريض خاص"}','B',1,false),
 ($1,'records','a','{"patient_id":"p1","patient_name":"اسم اختبار مركب","amount":100,"diagnosis":"synthetic"}','A',2,false),
 ($1,'records','b','{"patient_id":"p1","patient_name":"اسم اختبار مركب"}','A',2,true),
 ($1,'records','c','{"patient_id":"p1","patient_name":"اسم اختبار مركب"}','B',3,false),
 ($1,'records','other','{"patient_id":"p2","patient_name":"اسم اختبار مركب"}','A',3,false),
 ($1,'records','legacy','{"patient_name":"اسم اختبار مركب"}','A',3,false),
 ($1,'debts','debt','{"patient_id":"p1"}','A',2,false),
 ($1,'appointments','appt','{"patient_id":"p1","date":"2026-01-01"}','A',2,false),
 ($1,'xrays','xray','{"patient_id":"p1","file_key":"synthetic","thumbnail_data":"not allowed","data":{"image":"not allowed"},"name":"example"}','A',2,false),
 ($2,'patients','p1','{"name":"اسم مختلف"}','A',1,false),
 ($2,'records','external','{"patient_id":"p1"}','A',2,false)`,[owner,outsider]);
 await auth(owner);
 const section=async entity=>(await db.query('select public.fetch_patient_section_page($1,$2,$3,null,null,20) s',['p1',entity,'A'])).rows[0].s;
 assert.deepEqual((await section('debts')).rows.map(r=>r.id),['debt']);
 assert.deepEqual((await section('appointments')).rows.map(r=>r.id),['appt']);
 assert.deepEqual((await section('xrays')).rows[0].payload,{patient_id:'p1',file_key:'synthetic',name:'example'});
 await assert.rejects(section('settings'),/invalid_patient_section/);
 check('separate sections; xray metadata only; settings denied',()=>{});
 const first=await page('p1',null,null,null,1);
 check('exact ID, bounded first page, cursor and legacy marker',()=>{
   assert.deepEqual(first.rows.map(r=>r.id),['a']);assert.equal(first.has_more,true);
   assert.deepEqual(first.next,{txid:2,id:'a'});assert.equal(first.has_unlinked_name_matches,true);
   assert.equal(first.legacy_resolution,'unverified');assert.equal(first.rows[0].internal_secret,undefined);
 });
 const second=await page('p1',null,first.next.txid,first.next.id,1);
 check('same transaction ID tie-break and tombstone',()=>{
   assert.deepEqual(second.rows.map(r=>r.id),['b']);assert.equal(second.rows[0]._deleted,true);
 });
 const third=await page('p1',null,second.next.txid,second.next.id,1);
 check('terminal page excludes other patient, legacy, other entity and tenant',()=>{
   assert.deepEqual(third.rows.map(r=>r.id),['c']);assert.equal(third.has_more,false);assert.equal(third.next,null);
 });
 const byClinic=await page('p1','A',null,null,20);
 check('owner-selected clinic filter',()=>assert.deepEqual(byClinic.rows.map(r=>r.id),['a','b']));
 await db.exec('reset role');
 await db.query(`insert into sync_rows(user_id,entity,id,payload,clinic_id,txid)
 select $1,'patients','bulk','{"name":"اختبار كثيف"}','A',1`,[owner]);
 await db.query(`insert into sync_rows(user_id,entity,id,payload,clinic_id,txid)
 select $1,'records','bulk-'||lpad(i::text,4,'0'),'{"patient_id":"bulk"}','A',10
 from generate_series(1,125) i`,[owner]);
 await auth(owner);
 const defaultPage=await page('bulk',null,null,null,null);
 const cappedPage=await page('bulk',null,null,null,10000);
 const remaining=await page('bulk',null,cappedPage.next.txid,cappedPage.next.id,10000);
 check('default 20, hard cap 100, cursor carries final 25 without duplicates',()=>{
   assert.equal(defaultPage.rows.length,20);
   assert.equal(cappedPage.rows.length,100);assert.equal(remaining.rows.length,25);
   assert.equal(new Set([...cappedPage.rows,...remaining.rows].map(r=>r.id)).size,125);
   assert.equal(remaining.has_more,false);assert.equal(defaultPage.has_unlinked_name_matches,false);
   assert.equal(defaultPage.legacy_resolution,'unverified');
 });
 await auth(clinic);
 await assert.rejects(section('debts'),/patient_section_forbidden/);
 await assert.rejects(section('xrays'),/patient_section_forbidden/);
 assert.deepEqual((await section('appointments')).rows.map(r=>r.id),['appt']);
 check('restricted member section permissions enforced before page',()=>{});
 const member=await page('p1',null,null,null,20);
 check('clinic visibility and clinical-only projection',()=>{
   assert.deepEqual(member.rows.map(r=>r.id),['a','b']);assert.equal(member.rows[0].payload.diagnosis,'synthetic');
   assert.equal(member.rows[0].payload.amount,undefined);
 });
 await assert.rejects(page('p1','B',null,null,20),/patient_section_forbidden/);
 await assert.rejects(page('p3',null,null,null,20),/patient_registry_unavailable/);
 await assert.rejects(page('p1',null,2,null,20),/invalid_patient_section_cursor/);
 check('forbidden clinic, invisible registry, malformed cursor rejected',()=>{});
 await auth(outsider);
 const external=await page('p1',null,null,null,20);
 check('tenant isolation even when registry IDs repeat',()=>assert.deepEqual(external.rows.map(r=>r.id),['external']));
 await auth(finance);
 await assert.rejects(page('p1',null,null,null,20),/patient_section_forbidden/);
 await auth(revoked);
 await assert.rejects(page('p1',null,null,null,20),/membership_revoked/);
 await auth('');
 await assert.rejects(page('p1',null,null,null,20),/authentication_required/);
 await db.exec('reset role; set role anon');
 await assert.rejects(page('p1',null,null,null,20),/permission denied/);
 check('finance-only, revoked, anonymous and unauthenticated denied',()=>{});
 await db.exec('reset role');
 await db.exec(await readFile(new URL('../rollback/20261225051515_patient_exact_sections.sql',import.meta.url),'utf8'));
 assert.equal((await db.query("select to_regprocedure('public.fetch_patient_section_page(text,text,text,bigint,text,integer)') is null removed")).rows[0].removed,true);
 check('rollback removes only new endpoint',()=>{});
 console.log(`PASS ${passed} groups; real permission/projection functions and section migration executed locally.`);
} catch(error) {console.error('FAIL '+error.message);if(error.where)console.error(error.where);process.exitCode=1;} finally {await db.close();}
