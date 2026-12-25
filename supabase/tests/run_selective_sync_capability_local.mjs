// Disposable PGlite witness. Uses the real capability and sparse control
// definitions, with mock auth/permission surfaces and synthetic account rows.
// node supabase/tests/run_selective_sync_capability_local.mjs <PGlite prefix>
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
const prefix=process.argv[2];
if (!prefix) throw new Error('PGlite npm prefix required');
const {PGlite}=await import(pathToFileURL(resolve(prefix,'node_modules/@electric-sql/pglite/dist/index.js')).href);
const db=new PGlite();
const owner='aaaaaaaa-0000-4000-8000-000000000001';
const member='aaaaaaaa-0000-4000-8000-000000000002';
const migration=async name=>readFile(new URL('../migrations/'+name,import.meta.url),'utf8');
const auth=async (uid,role='authenticated')=>{
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)",[uid]);
  await db.exec('set role '+role);
};
const capability=async ()=>(await db.query(
  'select public.selective_sync_capability_v1() as c')).rows[0].c;
try {
  await db.exec(`
create role anon; create role authenticated;
create schema auth; create schema app_private;
create function auth.uid() returns uuid language sql stable as
$$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create function app_private.my_tenant() returns uuid language sql stable as
$$select '${owner}'::uuid$$;
create function app_private.my_clinics() returns text[] language sql stable as
$$select case when auth.uid()='${owner}'::uuid then null::text[]
  else array['clinic-a'] end$$;
create function app_private.member_has_permission(text) returns boolean language sql stable as $$select true$$;
create function public.clinic_names(uuid) returns jsonb language sql stable as $$select '["clinic-a"]'::jsonb$$;
create table app_private.config(key text primary key,value jsonb);
create table public.member_sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,_deleted boolean,txid bigint,server_seq bigint);
grant usage on schema auth,app_private to authenticated;
grant select on member_sync_rows to authenticated;
insert into member_sync_rows values
('${owner}','settings','cfg:s:centerName','{"value":{"v":"Synthetic"}}',null,false,1,1),
('${owner}','settings','cfg:l:clinics:clinic-a','{"value":{"v":"clinic-a","o":0}}',null,false,2,2),
('${owner}','settings','cfg:s:setupStep','{"value":{"v":3}}',null,false,3,3);
create function public.list_thin_patients_v1(text,text[],text,text,integer) returns integer language sql as $$select 1$$;
create function public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[]) returns integer language sql as $$select 1$$;
create function public.selective_cache_revision_proof(uuid,text,jsonb) returns integer language sql as $$select 1$$;
create function public.fetch_patient_exact_view_summary(text,text) returns integer language sql as $$select 1$$;
create function public.fetch_patient_section_page(text,text,text,bigint,text,integer) returns integer language sql as $$select 1$$;
create function public.fetch_patient_visit_sync_page(text,text,bigint,text,integer) returns integer language sql as $$select 1$$;
create function public.fetch_patient_appointment_registry(text,text) returns integer language sql as $$select 1$$;
create function public.qa_appointment_note_cas_capability_v1() returns integer language sql as $$select 1$$;
create function public.treasury_month_summary(text) returns integer language sql as $$select 1$$;
  `);
  await db.exec(await migration('20261225051439_sparse_sync_scope.sql'));
  await db.exec(await migration('20261225103500_selective_sync_capability.sql'));
  await auth(owner);
  assert.equal((await capability()).supported,false,'no implicit enrollment');
  await db.exec('reset role');
  await db.query("insert into app_private.config values ('selective_sync_rollout_v1',$1::jsonb)",
    [JSON.stringify({protocol:1,owners:{[owner]:true}})]);
  await auth(owner);
  const enrolled=await capability();
  assert.equal(enrolled.supported,true);
  assert.equal(enrolled.contract,'owner_single_clinic_preview_v1');
  assert.equal(enrolled.actor,owner);
  assert.deepEqual(Object.keys(enrolled).sort(),['actor','contract','protocol','supported']);
  console.log('PASS explicit enrolled owner, bounded response');
  await auth(member);
  assert.equal((await capability()).supported,false,'clinic member remains unsupported');
  await db.exec('reset role');
  await db.query("insert into member_sync_rows values ($1,'settings','staff:admin','{\"value\":{\"hash\":\"PRIVATE\"}}',null,false,4,4)",[owner]);
  await auth(owner);
  const staff=await capability();
  assert.equal(staff.supported,false);
  assert.ok(!JSON.stringify(staff).includes('PRIVATE'));
  await db.exec('reset role');
  await db.exec("delete from member_sync_rows where id='staff:admin'");
  await db.exec('revoke execute on function public.fetch_patient_section_page(text,text,text,bigint,text,integer) from public,authenticated');
  await auth(owner);
  assert.equal((await capability()).supported,false,'missing execute grant remains unsupported');
  await db.exec('reset role');
  await db.exec('drop function public.fetch_patient_section_page(text,text,text,bigint,text,integer)');
  await auth(owner);
  assert.equal((await capability()).supported,false,'missing capability remains unsupported');
  await auth(owner,'anon');
  await assert.rejects(capability(), e=>e.code==='42501');
  console.log('PASS membership/staff/missing RPC/anonymous denied');
  await db.exec('reset role');
  await db.exec(await readFile(new URL('../rollback/20261225103500_selective_sync_capability.sql',import.meta.url),'utf8'));
  assert.equal((await db.query("select to_regprocedure('public.selective_sync_capability_v1()') as p")).rows[0].p,null);
  assert.notEqual((await db.query("select to_regprocedure('public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text)') as p")).rows[0].p,null);
  console.log('PASS rollback only drops admission handshake');
} finally { await db.close(); }
