// Isolated synthetic PostgreSQL/WASM witness. No production credentials/data.
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
const {PGlite}=await import(pathToFileURL(resolve(process.argv[2]??'',
  'node_modules/@electric-sql/pglite/dist/index.js')).href);
const db=new PGlite();
const owner='aaaaaaaa-0000-4000-8000-000000000001';
const member='aaaaaaaa-0000-4000-8000-000000000002';
const other='aaaaaaaa-0000-4000-8000-000000000003';
const admin='aaaaaaaa-0000-4000-8000-000000000004';
const migration=async name=>readFile(new URL('../migrations/'+name,import.meta.url),'utf8');
let actor=owner;
const auth=async uid=>{
 actor=uid;await db.exec('reset role');
 await db.query("select set_config('request.jwt.claim.sub',$1,false)",[uid]);
 await db.exec('set role authenticated');
};
const append=async (...args)=>(await db.query(
 'select public.qa_append_exact_clinical_note_v1($1,$2,$3,$4,$5,$6,$7) as p',
 [args[0],actor,...args.slice(1)])).rows[0].p;
const page=async (pid='p',clinic='A',cursor=null,limit=20)=>(await db.query(
 'select public.fetch_exact_clinical_notes_v1($1,$2,$3,$4,$5,$6) as p',
 [actor,pid,clinic,cursor?.created_at??null,cursor?.id??null,limit])).rows[0].p;
try{
 await db.exec(`
 create role authenticated;create role anon;create schema auth;create schema app_private;
 create function auth.uid() returns uuid language sql stable as $$
   select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
 create table app_private.tenant_members(user_id uuid primary key,tenant_id uuid,role text,permissions jsonb,active boolean default true,revoked_at timestamptz);
 create table app_private.member_clinics(user_id uuid,clinic_id text);
 create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,
  _hlc text,_deleted boolean not null default false,_origin text,server_seq bigint,
  txid bigint,primary key(user_id,entity,id));`);
 const tenantSql=await migration('0120_isolation_membership.sql');
 await db.exec(tenantSql.slice(tenantSql.indexOf('create or replace function app_private.my_tenant()'),
   tenantSql.indexOf('-- ───────────────────────── my_clinics()')));
 const grants=await migration('0143_enforce_clinic_member_permissions.sql');
 await db.exec(grants.slice(grants.indexOf('create or replace function app_private.member_has_permission('),
   grants.indexOf('-- RLS filters rows')));
 // Actual role functions; platform license/readonly boundaries are synthetic stand-ins.
 await db.exec(`create function app_private.write_license_state() returns void language plpgsql as $$
 begin if current_setting('qa.license',true)='off' then raise exception 'license denied'; end if; end $$;
 create function public.clinic_readonly_set(uuid) returns jsonb language sql as $$
 select case when current_setting('qa.readonly',true)='yes' then '["A"]'::jsonb else '[]'::jsonb end $$;`);
 await db.exec(await migration('20261225121209_qa_exact_clinical_notes.sql'));
 await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
  values($1,$2,'clinic','{"patients_records":true}',true),($3,$2,'admin','{"patients_records":true}',true)`,
  [member,owner,admin]);
 await db.query("insert into app_private.member_clinics values($1,'A')",[member]);
 await db.query(`insert into sync_rows(user_id,entity,id,payload,clinic_id,_deleted,server_seq)
 values($1,'patients','p','{"name":"Same synthetic name"}','A',false,1),
 ($1,'patients','other-p','{"name":"Same synthetic name"}','B',false,2),
 ($2,'patients','p','{"name":"Same synthetic name"}','A',false,1)`,[owner,other]);
 const req=[1,'synthetic-note-0001','p','A',1,'synthetic observation'];
 await auth(owner);
 assert.equal((await db.query('select public.qa_exact_clinical_note_capability_v1($1) as p',[owner])).rows[0].p.enabled,false);
 await assert.rejects(append(...req),/qa_not_enrolled/);
 await db.exec('reset role');
 await db.query(`insert into app_private.qa_exact_clinical_note_enrollment(
 tenant_id,enabled,expires_at,reason) values($1,true,now()+interval '1 day','synthetic'),
 ($2,true,now()+interval '1 day','synthetic')`,[owner,other]);
 await auth(owner);
 const first=await append(...req), replay=await append(...req);
 assert.equal(first.state,'applied');assert.equal(replay.state,'already_applied');
 assert.equal(replay.created_at,first.created_at);assert.equal('body' in first,false);
 await assert.rejects(append(...req.slice(0,5),'altered body'),/id_reused/);
 await assert.rejects(append(1,req[1],'other-p','B',2,req[5]),/id_reused/);
 assert.equal((await append(1,'synthetic-stale-0001','p','A',999,'stale')).state,'conflict');
 await assert.rejects(append(1,'synthetic-wrong-0001','p','B',1,'wrong'),/registry_unavailable/);
 await db.query("select set_config('qa.readonly','yes',false)");
 await assert.rejects(append(1,'synthetic-ro-note-01','p','A',1,'readonly'),/readonly/);
 await db.query("select set_config('qa.readonly','no',false)");
 await db.query("select set_config('qa.license','off',false)");
 await assert.rejects(append(1,'synthetic-license-01','p','A',1,'license'),/license denied/);
 await db.query("select set_config('qa.license','on',false)");
 for(let i=2;i<=45;i++) await append(1,`synthetic-note-${String(i).padStart(4,'0')}`,'p','A',1,'safe synthetic');
 const p1=await page(),p2=await page('p','A',p1.next),p3=await page('p','A',p2.next);
 assert.deepEqual([p1.rows.length,p2.rows.length,p3.rows.length],[20,20,5]);
 assert.equal(new Set([...p1.rows,...p2.rows,...p3.rows].map(r=>r.id)).size,45);
 assert.equal(p3.next,null);assert.equal(p1.legacy_history_unverified,true);
 assert.equal((await page('other-p','B')).rows.length,0);
 await assert.rejects(page('p','B'),/registry_unavailable/);
 await assert.rejects(page('p','A',null,21),/invalid_exact_clinical_note_page/);
 await assert.rejects(db.query('select body from app_private.qa_exact_clinical_notes'),/permission denied/);
 await auth(other);
 await assert.rejects(db.query('select public.qa_append_exact_clinical_note_v1($1,$2,$3,$4,$5,$6,$7)',[1,owner,...req.slice(1)]),/actor_mismatch/);
 await assert.rejects(db.query('select public.fetch_exact_clinical_notes_v1($1,$2,$3)',[owner,'p','A']),/actor_mismatch/);
 await assert.rejects(db.query('select public.qa_exact_clinical_note_capability_v1($1)',[owner]),/actor_mismatch/);
 assert.equal((await page()).rows.length,0);assert.equal((await append(...req)).state,'applied');
 assert.equal((await page()).rows.length,1);
 for(const uid of [member,admin]){
   await auth(uid);await assert.rejects(page(),/forbidden/);await assert.rejects(append(...req),/forbidden/);
 }
 await db.exec('reset role;set role anon');await assert.rejects(page(),/permission denied/);
 await db.exec('reset role');
 await db.query("update app_private.qa_exact_clinical_note_enrollment set enabled=false where tenant_id=$1",[owner]);
 await auth(owner);assert.equal((await page()).rows.length,20);
 await assert.rejects(append(1,'synthetic-closed-001','p','A',1,'blocked'),/qa_not_enrolled/);
 await db.exec('reset role');
 const rollback=await readFile(new URL('../rollback/20261225121209_qa_exact_clinical_notes.sql',import.meta.url),'utf8');
 await db.exec(rollback);await db.exec(rollback);
 assert.equal((await db.query('select count(*)::int n from app_private.qa_exact_clinical_notes')).rows[0].n,46);
 console.log('PASS exact clinical notes: owner/enrollment, replay/conflict, actor/tenant, ACL, bounded 20+20+5, non-destructive rollback.');
}finally{await db.close();}
