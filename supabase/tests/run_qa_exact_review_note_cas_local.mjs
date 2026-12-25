import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
const {PGlite}=await import(pathToFileURL(resolve(process.argv[2]??'','node_modules/@electric-sql/pglite/dist/index.js')).href);
const db=new PGlite();
const owner='aaaaaaaa-0000-4000-8000-000000000001',other='aaaaaaaa-0000-4000-8000-000000000002',
 member='aaaaaaaa-0000-4000-8000-000000000003';
const migration=name=>readFile(new URL('../migrations/'+name,import.meta.url),'utf8');
const auth=async actor=>{
 await db.exec('reset role');
 await db.query("select set_config('request.jwt.claim.sub',$1,false)",[actor]);
 await db.exec('set role authenticated');
};
const patch=async req=>(await db.query('select public.qa_patch_exact_review_note_v1($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13) p',req)).rows[0].p;
const proof=(actor=owner,record='r')=>db.query('select public.qa_fetch_exact_review_note_v1($1,$2,$3,$4) p',[actor,'p','A',record]);
const req=[1,owner,'synthetic-review-0001','p','A','r',1,2,2,'100:0:base','200:0:device','device','new note'];
try{
 await db.exec(`
 create role authenticated;create role anon;create schema auth;create schema app_private;
 create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
 create table app_private.tenant_members(user_id uuid primary key,tenant_id uuid,role text,permissions jsonb,active boolean default true,revoked_at timestamptz);
 create table app_private.member_clinics(user_id uuid,clinic_id text);
 create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,_hlc text,
 _deleted boolean default false,_origin text,server_seq bigint,txid bigint,primary key(user_id,entity,id));`);
 const tenant=await migration('0120_isolation_membership.sql');
 await db.exec(tenant.slice(tenant.indexOf('create or replace function app_private.my_tenant()'),tenant.indexOf('-- ───────────────────────── my_clinics()')));
 const grants=await migration('0143_enforce_clinic_member_permissions.sql');
 await db.exec(grants.slice(grants.indexOf('create or replace function app_private.member_has_permission('),grants.indexOf('-- RLS filters rows')));
 // Real owner/tenant roles; synthetic HLC, sequence and license boundaries.
 await db.exec(`create function app_private.write_license_state() returns void language plpgsql as $$
 begin if current_setting('qa.license',true)='off' then raise exception 'license denied';end if;end$$;
 create function public.clinic_readonly_set(uuid) returns jsonb language sql as $$
 select case when current_setting('qa.readonly',true)='yes' then '["A"]'::jsonb else '[]'::jsonb end$$;
 create function public.hlc_is_newer(a text,b text) returns boolean language sql as $$
 select (split_part(a,':',1)::bigint,split_part(a,':',2)::bigint,split_part(a,':',3)) >
 (split_part(b,':',1)::bigint,split_part(b,':',2)::bigint,split_part(b,':',3))$$;
 create function public.hlc_clamp_future(a text) returns text language sql as $$select a$$;
 create function public.qa_seq() returns trigger language plpgsql as $$begin NEW.server_seq:=OLD.server_seq+1;NEW.txid:=OLD.txid+1;return NEW;end$$;
 create trigger qa_seq before update on public.sync_rows for each row execute function public.qa_seq();`);
 await db.exec(await migration('20261225145806_qa_exact_review_note_cas.sql'));
 await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
 values($1,$2,'clinic','{"patients_records":true}',true)`,[member,owner]);
 await db.query("insert into app_private.member_clinics values($1,'A')",[member]);
 const payload={id:'r',patient_id:'p',clinic_id:'A',service:'مراجعة',amount:0,payment:'',
  isDebt:0,isPros:0,date:'2026-12-25',notes:'old note',_rateSnapshot:{doctorPct:50},
  _fmeta:{date:'100:0:base'},unknown:{preserve:true}};
 await db.query(`insert into sync_rows(user_id,entity,id,payload,clinic_id,_hlc,server_seq,txid)
 values($1,'patients','p','{"name":"Synthetic"}','A','100:0:base',1,1),
 ($1,'records','r',$2::jsonb,'A','100:0:base',2,2),
 ($1,'records','money',$3::jsonb,'A','100:0:base',3,3),
 ($4,'patients','p','{"name":"Other"}','A','100:0:base',1,1)`,
 [owner,JSON.stringify(payload),JSON.stringify({...payload,id:'money',amount:100,payment:'كاش',service:'حشو'}),other]);
 await auth(owner);await assert.rejects(proof(),/qa_not_enrolled/);await assert.rejects(patch(req),/qa_not_enrolled/);
 await db.exec('reset role');
 await db.query("insert into app_private.qa_review_note_cas_enrollment(tenant_id,enabled,expires_at,reason) values($1,true,now()+interval '1 day','synthetic')",[owner]);
 await auth(owner);
 const read=(await proof()).rows[0].p;
 assert.equal(read.record.id,'r');assert.equal(read.registry.id,'p');assert.equal(read.actor,owner);
 await assert.rejects(proof(owner,'money'),/record_unavailable/);
 await db.query("select set_config('qa.readonly','yes',false)");
 await assert.rejects(patch(req),/clinic_readonly/);
 await db.query("select set_config('qa.readonly','no',false)");
 await db.query("select set_config('qa.license','off',false)");
 await assert.rejects(patch(req),/license denied/);
 await db.query("select set_config('qa.license','on',false)");
 // Concurrent edit changes note before CAS, not just before a client read.
 await db.exec('reset role');
 await db.query("update sync_rows set payload=payload||'{\"notes\":\"concurrent note\"}'::jsonb,_hlc='150:0:remote' where user_id=$1 and entity='records' and id='r'",[owner]);
 await auth(owner);assert.equal((await patch(req)).state,'conflict');
 const fresh=[1,owner,'synthetic-review-0002','p','A','r',1,3,3,'150:0:remote','210:0:device','device','verified note'];
 const ack=await patch(fresh);assert.equal(ack.state,'applied');assert.equal(ack.server_seq,4);
 const replay=await patch(fresh);assert.equal(replay.state,'already_applied');assert.equal(replay.server_seq,4);
 await assert.rejects(patch([...fresh.slice(0,12),'different note']),/mutation_id_reused/);
 await db.exec('reset role');
 const saved=(await db.query("select * from sync_rows where user_id=$1 and entity='records' and id='r'",[owner])).rows[0];
 for(const key of Object.keys(payload).filter(k=>!['notes','_fmeta'].includes(k))) assert.deepEqual(saved.payload[key],payload[key]);
 assert.equal(saved.payload.notes,'verified note');assert.equal(saved.payload._fmeta.date,'100:0:base');
 assert.equal(saved.payload._fmeta.notes,'210:0:device');
 assert.equal(saved.payload.amount,0);assert.equal(saved.payload.payment,'');
 assert.equal((await db.query("select count(*)::int n from sync_rows where user_id=$1 and entity='records'",[owner])).rows[0].n,2);
 await auth(other);await assert.rejects(proof(owner),/owner_forbidden/);await assert.rejects(patch(fresh),/owner_forbidden/);
 await auth(member);await assert.rejects(proof(member),/owner_forbidden/);await assert.rejects(patch([...fresh.slice(0,1),member,...fresh.slice(2)]),/owner_forbidden/);
 await db.exec('reset role;set role anon');await assert.rejects(proof(owner),/permission denied/);
 await db.exec('reset role');
 const rollback=await readFile(new URL('../rollback/20261225145806_qa_exact_review_note_cas.sql',import.meta.url),'utf8');
 await db.exec(rollback);await db.exec(rollback);
 assert.equal((await db.query('select count(*)::int n from app_private.qa_review_note_cas_receipts')).rows[0].n,1);
 console.log('PASS exact review notes-only CAS: QA/owner/actor/clinic, stale revision, idempotence, financial invariants, rollback.');
}finally{await db.close();}
