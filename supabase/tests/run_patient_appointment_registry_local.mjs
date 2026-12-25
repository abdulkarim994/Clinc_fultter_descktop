// Isolated PostgreSQL/WASM fixture; no network or production data.
// node supabase/tests/run_patient_appointment_registry_local.mjs <PGlite npm prefix>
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
const read=async (...args)=>(await db.query('select public.fetch_patient_appointment_registry($1,$2) as p',args)).rows[0].p;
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
 await db.exec(await migration('20261225052830_patient_appointment_registry_preflight.sql'));
 await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
 values ($1,$2,'clinic','{"patients_records":true}',true),
 ($3,$2,'admin','{"patients_records":true}',true),
 ($4,$2,'clinic','{"patients_records":true}',false)`,[clinic,owner,finance,revoked]);
 await db.query("insert into app_private.member_clinics values ($1,'A'),($2,'A')",[clinic,revoked]);
 await db.query(`insert into sync_rows(user_id,entity,id,payload,clinic_id,txid,_deleted,_hlc,server_seq) values
 ($1,'patients','p1','{"id":"p1","name":"اسم اختبار","phone":"0910000000","clinic":"A","clinic_id":"A"}','A',11,false,'100:0:device',12),
 ($1,'patients','p2','{"id":"p2","name":"اسم اختبار"}','A',12,true,'101:0:device',13),
 ($1,'patients','p3','{"id":"p3","name":"مريض خاص"}','B',13,false,'101:0:device',14),
 ($1,'patients','inconsistent','{"id":"other","name":"خطأ"}','A',14,false,'101:0:device',15),
 ($1,'patients','old-hlc','{"name":"قديم"}','A',15,false,'legacy',16),
 ($2,'patients','p1','{"name":"مريض حساب آخر"}','A',16,false,'102:0:device',17),
 ($1,'records','p1','{"patient_id":"p1","name":"سجل"}','A',17,false,'103:0:device',18)`,[owner,outsider]);
 const before=(await db.query('select count(*)::int as n, sum(server_seq)::int as sum from sync_rows')).rows[0];
 await auth(owner);
 const verified=await read('p1','A');
 check('exact owner registry payload and server version, no extra column',()=>{
   assert.equal(verified.actor,owner);
   assert.equal(verified.tenant,owner);
   assert.equal(verified.scope,'exact_owner_registry');
   assert.equal(verified.registry.id,'p1');assert.equal(verified.registry.entity,'patients');
   assert.equal(verified.registry.payload.name,'اسم اختبار');assert.equal(verified.registry._hlc,'100:0:device');
   assert.equal(verified.registry.server_seq,12);assert.equal(verified.registry.txid,11);
   assert.equal(verified.registry.internal_secret,undefined);
 });
 await assert.rejects(read('p1','B'),/appointment_registry_unavailable/);
 await assert.rejects(read('اسم اختبار','A'),/appointment_registry_unavailable/);
 await assert.rejects(read('p2','A'),/appointment_registry_unavailable/);
 await assert.rejects(read('inconsistent','A'),/appointment_registry_unavailable/);
 await assert.rejects(read('old-hlc','A'),/appointment_registry_unavailable/);
 await assert.rejects(read('p1',''),/invalid_appointment_registry_scope/);
 check('wrong clinic, alias, tombstone, corrupt version and malformed scope rejected',()=>{});
 await auth(outsider);
 const different=await read('p1','A');
 check('tenant isolation with repeated registry ID',()=>{
   assert.equal(different.registry.payload.name,'مريض حساب آخر');
   assert.equal(different.tenant,outsider);
 });
 await auth(clinic);await assert.rejects(read('p1','A'),/appointment_registry_forbidden/);
 await auth(finance);await assert.rejects(read('p1','A'),/appointment_registry_forbidden/);
 await auth(revoked);await assert.rejects(read('p1','A'),/appointment_registry_forbidden/);
 await auth('');await assert.rejects(read('p1','A'),/authentication_required/);
 await db.exec('reset role; set role anon');await assert.rejects(read('p1','A'),/permission denied/);
 check('members/admins/revoked/unauthenticated/anonymous cannot hydrate full owner registry',()=>{});
 await db.exec('reset role');
 const after=(await db.query('select count(*)::int as n, sum(server_seq)::int as sum from sync_rows')).rows[0];
 check('preflight performed no domain write',()=>assert.deepEqual(after,before));
 const rollback=await readFile(new URL('../rollback/20261225052830_patient_appointment_registry_preflight.sql',import.meta.url),'utf8');
 await db.exec(rollback);await db.exec(rollback);
 assert.equal((await db.query("select to_regprocedure('public.fetch_patient_appointment_registry(text,text)') as fn")).rows[0].fn,null);
 check('rollback is idempotent and removes only the preflight API',()=>{
   assert.ok(after.n>0);
 });
 assert.deepEqual((await db.query('select count(*)::int as n, sum(server_seq)::int as sum from sync_rows')).rows[0],before);
 console.log(`PASS ${passed} groups: real permission functions, owner-only registry preflight.`);
} catch(error) {console.error('FAIL '+error.message);if(error.where)console.error(error.where);process.exitCode=1;} finally {await db.close();}
