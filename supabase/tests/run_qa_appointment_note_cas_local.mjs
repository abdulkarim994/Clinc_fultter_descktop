// Isolated PostgreSQL/WASM fixture; no network or production data.
// node supabase/tests/run_qa_appointment_note_cas_local.mjs <PGlite npm prefix>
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
const cas=async (...args)=>(await db.query('select public.qa_patch_appointment_note_v1($1,$2,$3,$4,$5,$6,$7,$8,$9,$10) as p',args)).rows[0].p;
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
 // Local stand-ins for the platform sequence/license/HLC ordering boundaries.
 // Real owner/tenant permission functions and real CAS SQL are executed.
 await db.exec(`create function app_private.write_license_state() returns void language plpgsql as $$
 begin if current_setting('qa.license',true)='off' then raise exception 'license denied'; end if; end $$;
 create function public.clinic_readonly_set(uuid) returns jsonb language sql as $$
 select case when current_setting('qa.readonly',true)='yes' then '["A"]'::jsonb else '[]'::jsonb end $$;
 create function public.hlc_is_newer(a text,b text) returns boolean language sql as $$
 select (split_part(a,':',1)::bigint,split_part(a,':',2)::bigint,split_part(a,':',3)) >
 (split_part(b,':',1)::bigint,split_part(b,':',2)::bigint,split_part(b,':',3)) $$;
 create function public.qa_seq() returns trigger language plpgsql as $$
 begin NEW.server_seq:=OLD.server_seq+1; NEW.txid:=OLD.txid+1; return NEW; end $$;
 create trigger qa_seq before update on public.sync_rows for each row execute function public.qa_seq();`);
 const clamp=await migration('0029_clamp_future_hlc.sql');
 await db.exec(clamp.slice(clamp.indexOf('create or replace function public.hlc_clamp_future'),clamp.indexOf('-- ── apply_changes')));
 await db.exec(await migration('20261225063230_qa_appointment_note_cas.sql'));
 // Explicit, temporary enrollment only inside this disposable fixture.
 await db.query("insert into app_private.qa_appointment_note_cas_enrollment(tenant_id,enabled,expires_at,reason) values($1,true,now()+interval '1 day','synthetic QA'),($2,true,now()+interval '1 day','synthetic QA')",[owner,outsider]);
 await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
 values ($1,$2,'clinic','{"patients_records":true}',true),
 ($3,$2,'admin','{"patients_records":true}',true)`,[clinic,owner,finance]);
 await db.query("insert into app_private.member_clinics values ($1,'A')",[clinic]);
 await db.query(`insert into sync_rows(user_id,entity,id,payload,clinic_id,txid,_deleted,_hlc,server_seq)
 values ($1,'patients','p','{"name":"Synthetic"}','A',1,false,'100:0:base',1),
 ($1,'appointments','a',jsonb_build_object('id','a','uid',$1::text,'patient_id','p','clinic_id','A',
 'clinic','A','time','','date','2026-12-26','status','pending','booking_kind','new','notes','old',
 'service','ordinary','_fmeta',jsonb_build_object('date','100:0:base')),'A',2,false,'100:0:base',2),
 ($2,'patients','p','{"name":"Different tenant"}','A',1,false,'100:0:base',1)`,[owner,outsider]);
 await auth(owner);
 const cap=(await db.query('select public.qa_appointment_note_cas_capability_v1() as p')).rows[0].p;
 check('owner protocol handshake',()=>{assert.equal(cap.protocol,1);assert.equal(cap.actor,owner)});
 const req=[1,'mutation1','p','A','a',2,'100:0:base','200:0:editor','editor','new note'];
 await db.exec('reset role');
 // Simulate a concurrent device changing the schedule after preflight but before CAS.
 await db.query("update sync_rows set payload=payload||'{\"date\":\"2026-12-27\",\"notes\":\"other note\"}'::jsonb,_hlc='150:0:remote' where user_id=$1 and entity='appointments' and id='a'",[owner]);
 await auth(owner);
 const stale=await cas(...req);
 assert.equal(stale.state,'conflict');
 await db.exec('reset role');
 const afterRace=(await db.query("select * from sync_rows where user_id=$1 and entity='appointments' and id='a'",[owner])).rows[0];
 check('stale version refused; concurrent schedule/notes preserved',()=>{assert.equal(afterRace.payload.date,'2026-12-27');assert.equal(afterRace.payload.notes,'other note');assert.equal(afterRace.server_seq,3)});
 await auth(owner);
 const fresh=[1,'mutation2','p','A','a',3,'150:0:remote','210:0:editor','editor','verified note'];
 const accepted=await cas(...fresh);
 assert.equal(accepted.state,'applied');assert.equal(accepted.server_seq,4);
 const retried=await cas(...fresh);
 await assert.rejects(cas(...[...fresh.slice(0,9),'different note']),/appointment_note_mutation_id_reused/);
 assert.equal(retried.state,'already_applied');assert.equal(retried.server_seq,4);
 await db.exec('reset role');
 const saved=(await db.query("select * from sync_rows where user_id=$1 and entity='appointments' and id='a'",[owner])).rows[0];
 check('idempotent replay patches only notes and causal clocks, no duplicate/extra version',()=>{
 assert.equal(saved.payload.date,'2026-12-27');assert.equal(saved.payload.service,'ordinary');
 assert.equal(saved.payload.status,'pending');assert.equal(saved.payload.notes,'verified note');
 assert.equal(saved.payload._fmeta.date,'100:0:base');assert.equal(saved.payload._fmeta.notes,'210:0:editor');
 assert.equal(saved.server_seq,4);
 });
 await auth(owner);
 await assert.rejects(cas(...[2,'bad','p','A','a',4,'210:0:editor','220:0:editor','editor','bad']),/invalid_appointment_note_request/);
 await db.query("select set_config('qa.readonly','yes',false)");
 await assert.rejects(cas(...[1,'blocked','p','A','a',4,'210:0:editor','220:0:editor','editor','bad']),/appointment_note_clinic_readonly/);
 await db.query("select set_config('qa.readonly','no',false)");
 await db.query("select set_config('qa.license','off',false)");
 await assert.rejects(cas(...[1,'license','p','A','a',4,'210:0:editor','220:0:editor','editor','bad']),/license denied/);
 await db.query("select set_config('qa.license','on',false)");
 await auth(clinic);await assert.rejects(cas(...fresh),/appointment_note_forbidden/);
 await auth(finance);await assert.rejects(cas(...fresh),/appointment_note_forbidden/);
 await auth(outsider);const foreign=await cas(...req);assert.equal(foreign.state,'conflict');
 await db.exec('reset role; set role anon');await assert.rejects(cas(...fresh),/permission denied/);
 check('protocol, readonly, license, member/admin/tenant/anon gates',()=>{});
 await db.exec('reset role');
 const rollback=await readFile(new URL('../rollback/20261225063230_qa_appointment_note_cas.sql',import.meta.url),'utf8');
 await db.exec(rollback);await db.exec(rollback);
 const receipts=(await db.query('select count(*)::int as n from app_private.qa_appointment_note_cas_receipts')).rows[0].n;
 check('rollback twice disables CAS while retaining idempotency receipt',()=>{assert.equal(receipts,1)});
 console.log(`PASS ${passed} groups; synthetic interleaving, no production data.`);
}catch(e){console.error('FAIL '+e.message);if(e.where)console.error(e.where);process.exitCode=1;}finally{await db.close();}
