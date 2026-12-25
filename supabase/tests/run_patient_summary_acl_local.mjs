// Isolated PostgreSQL/WASM fixture; no network or production data.
// node supabase/tests/run_patient_summary_acl_local.mjs <PGlite npm prefix>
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
const summary=async (id,cl) => (await db.query('select public.fetch_patient_exact_view_summary($1,$2) s',[id,cl])).rows[0].s;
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

 const moneySql=await migration('0132_money_month_compute.sql');
 await db.exec(moneySql.slice(moneySql.indexOf('create or replace function app_private.m_truthy(j jsonb)'),moneySql.indexOf('-- jsNumber')));
 await db.exec(await migration('20261225051433_patient_exact_view_summary.sql'));
 const both='aaaaaaaa-0000-4000-8000-000000000006';
 await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
 values ($1,$2,'clinic','{"patients_records":true,"finance":false}',true),
 ($3,$2,'clinic','{"patients_records":false,"finance":true}',true),
 ($4,$2,'clinic','{"patients_records":true}',false),
 ($5,$2,'clinic','{"patients_records":true,"finance":true}',true)`,[clinic,owner,finance,revoked,both]);
 await db.query("insert into app_private.member_clinics values ($1,'A'),($2,'A'),($3,'A'),($4,'A')",[clinic,finance,revoked,both]);
 await db.query(`insert into sync_rows(user_id,entity,id,payload,clinic_id,txid,_deleted) values
 ($1,'patients','p1','{"name":"Synthetic patient","phone":"000","file_code":"TEST","secret":"private","amount":999}','A',1,false),
 ($1,'patients','p2','{"name":"Same synthetic name"}','B',1,false),
 ($1,'records','r1','{"id":"r1","patient_id":"p1","amount":100.25}','A',2,false),
 ($1,'records','r2','{"id":"r2","patient_id":"p1","amount":800}','B',3,false),
 ($1,'records','r3','{"id":"r3","patient_id":"p1","amount":900}','A',4,true),
 ($1,'records','legacy','{"patient_name":"Synthetic patient","amount":999}','A',5,false),
 ($2,'patients','p1','{"name":"Other tenant synthetic"}','A',1,false),
 ($2,'records','outside','{"patient_id":"p1","amount":753}','A',2,false)`,[owner,outsider]);
 await auth(owner);
 const a=await summary('p1','A');
 check('owner requested clinic only, exact cents, no PHI except narrow basic',()=>{
   assert.deepEqual(a.known_financial_cents,{gross:10025,paid:10025,remaining:0});
   assert.equal(a.exact_visible_record_count,1);
   assert.equal(a.financial_is_final,false); assert.equal(a.has_unlinked_name_matches,true);
   assert.deepEqual(Object.keys(a.basic).sort(),['file_code','id','name','phone']);
 });
 const all=await summary('p1',null);
 check('owner all allowed clinics',()=>assert.equal(all.known_financial_cents.gross,90025));
 await auth(both);
 const limited=await summary('p1',null);
 check('member with both permissions no unauthorized clinics or rows',()=>{
   assert.equal(limited.known_financial_cents.gross,10025);
   assert.equal(limited.exact_visible_record_count,1);
 });
 await assert.rejects(summary('p1','B'),/patient_summary_forbidden/);
 await assert.rejects(summary('p2',null),/patient_registry_unavailable/);
 check('member cannot choose hidden clinic or read other registry',()=>{});
 await auth(clinic);
 const clinical=await summary('p1','A');
 check('clinical without finance sees no financial subtotal',()=>{
   assert.equal(clinical.known_financial_cents,null);assert.equal(clinical.basic.name,'Synthetic patient');
 });
 await auth(finance); await assert.rejects(summary('p1','A'),/patient_summary_forbidden/);
 await auth(revoked); await assert.rejects(summary('p1','A'),/patient_summary_forbidden/);
 await auth(''); await assert.rejects(summary('p1','A'),/not_authenticated/);
 await db.exec('reset role; set role anon'); await assert.rejects(summary('p1','A'),/permission denied/);
 check('finance-only, revoked, unauthenticated and anon denied',()=>{});
 await auth(outsider);
 const external=await summary('p1','A');
 check('identical registry ID in other tenant fenced',()=>assert.equal(external.known_financial_cents.gross,75300));
 console.log(`PASS ${passed} actual permission groups; no production data.`);
} catch(error) {console.error('FAIL '+error.message);if(error.where)console.error(error.where);process.exitCode=1;} finally {await db.close();}
