// Isolated PostgreSQL/WASM synthetic permission witness; no production access.
// node supabase/tests/run_selective_cache_revision_proof_local.mjs <PGlite prefix>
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
const outsider='aaaaaaaa-0000-4000-8000-000000000003';
const finance='aaaaaaaa-0000-4000-8000-000000000004';
const revoked='aaaaaaaa-0000-4000-8000-000000000005';
const migration=async name=>readFile(new URL('../migrations/'+name,import.meta.url),'utf8');
let passed=0;
const check=(name,fn)=>{fn();passed++;console.log('PASS '+name)};
const auth=async (uid,role='authenticated')=>{
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)",[uid]);
  await db.exec('set role '+role);
};
const proof=async (tenant,clinic,rows)=>(await db.query(
  'select * from public.selective_cache_revision_proof($1,$2,$3::jsonb)',
  [tenant,clinic,JSON.stringify(rows)])).rows;
const row=(entity,id)=>({entity,id});
async function reject(name,call,code) {
  await assert.rejects(call,e=>e.code===code,
    name);
  passed++;console.log('PASS '+name);
}
try {
  await db.exec(`
    create role authenticated; create role anon;
    create schema auth; create schema app_private;
    create function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
    $$;
    grant usage on schema auth,app_private to authenticated;
    create table app_private.tenant_members(user_id uuid primary key,tenant_id uuid,
      role text,permissions jsonb,active boolean default true,revoked_at timestamptz);
    create table app_private.member_clinics(user_id uuid,clinic_id text);
    create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,
      _hlc text,_deleted boolean not null default false,_origin text,server_seq bigint default 1,
      updated_at timestamptz default now(),txid bigint not null,
      primary key(user_id,entity,id));
    revoke all on public.sync_rows from public,anon,authenticated;
  `);
  // Actual current membership helpers, permission projection, and member view.
  const tenantSql=await migration('0120_isolation_membership.sql');
  await db.exec(tenantSql.slice(tenantSql.indexOf('create or replace function app_private.my_tenant()'),
    tenantSql.indexOf('-- ───────────────────────── my_clinics()')));
  const grantsSql=await migration('0143_enforce_clinic_member_permissions.sql');
  await db.exec(grantsSql.slice(grantsSql.indexOf('create or replace function app_private.member_has_permission('),
    grantsSql.indexOf('-- RLS filters rows')));
  const viewSql=await migration('0146_rls_owner_fast_path.sql');
  await db.exec(viewSql.slice(viewSql.indexOf('create or replace view public.member_sync_rows')));
  await db.exec('grant select on public.member_sync_rows to authenticated');
  await db.exec(await migration('20261225051500_selective_cache_revision_proof.sql'));
  await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
    values ($1,$2,'clinic','{"patients_records":true,"finance":false}',true),
    ($3,$2,'clinic','{"patients_records":false,"finance":true}',true),
    ($4,$2,'clinic','{"patients_records":true}',false)`,[member,owner,finance,revoked]);
  await db.query("insert into app_private.member_clinics values ($1,'A'),($2,'A'),($3,'A')",
    [member,finance,revoked]);
  await db.query(`insert into public.sync_rows
    (user_id,entity,id,payload,clinic_id,_hlc,server_seq,txid,_deleted) values
    ($1,'patients','p1','{"name":"اسم اختبار"}','A','h1',1,1,false),
    ($1,'records','r1','{"patient_id":"p1","medical":"synthetic"}','A','h2',2,2,false),
    ($1,'records','r2','{"patient_id":"p1"}','B','h3',3,3,false),
    ($1,'records','deleted','{}','A','h4',4,4,true),
    ($1,'records','unnumbered','{}','A','h5',0,5,false),
    ($1,'records','unstamped','{}',null,'h6',6,6,false),
    ($1,'records','no-clock','{}','A',null,7,7,false),
    ($1,'debts','debt','{}','A','h8',8,8,false),
    ($2,'records','r1','{}','A','h9',9,9,false),
    ($2,'records','external','{}','A','h10',10,10,false)`,[owner,outsider]);
  await auth(owner);
  const exact=await proof(owner,'A',[row('records','r1'),row('patients','p1')]);
  check('owner gets only exact requested metadata, no payload or secret',()=>{
    assert.deepEqual(exact,[
      {owner_uid:owner,clinic_id:'A',entity:'patients',id:'p1',server_seq:1,_hlc:'h1',_deleted:false},
      {owner_uid:owner,clinic_id:'A',entity:'records',id:'r1',server_seq:2,_hlc:'h2',_deleted:false}
    ]);
  });
  const noProof=await proof(owner,'A',['r2','deleted','unnumbered','unstamped','no-clock','external','absent']
    .map(id=>row('records',id)));
  check('no proof for cross-clinic/tenant, deleted, missing revision or absent row',()=>{
    assert.deepEqual(noProof,[]);
  });
  await reject('owner cannot request other tenant',()=>proof(outsider,'A',[row('records','r1')]),'42501');
  await reject('input must have strict identity shape',()=>proof(owner,'A',[{...row('records','r1'),payload:{}}]),'22023');
  await reject('duplicate identities rejected',()=>proof(owner,'A',[row('records','r1'),row('records','r1')]),'22023');
  await reject('non-clinical entity denied',()=>proof(owner,'A',[row('debts','debt')]),'22023');
  await reject('more than 100 identities denied',()=>proof(owner,'A',Array.from({length:101},(_,i)=>row('records','r'+i))),'22023');
  await reject('empty identity denied',()=>proof(owner,'A',[row('records','')]),'22023');
  await reject('null clinic denied',()=>proof(owner,null,[row('records','r1')]),'42501');
  await auth(member);
  const memberProof=await proof(owner,'A',[row('records','r1')]);
  check('authorized clinical member receives owner-scoped metadata',()=>assert.deepEqual(memberProof,[exact[1]]));
  await reject('raw sync table remains inaccessible',()=>db.query('select * from public.sync_rows'),'42501');
  await reject('clinical member cannot request unassigned clinic',()=>proof(owner,'B',[row('records','r2')]),'42501');
  await reject('clinical member cannot change tenant to self',()=>proof(member,'A',[row('records','r1')]),'42501');
  await auth(finance);
  await reject('finance-only member lacks clinical permission',()=>proof(owner,'A',[row('records','r1')]),'42501');
  await auth(revoked);
  await reject('revoked member cannot obtain proof',()=>proof(owner,'A',[row('records','r1')]),'42501');
  await auth('', 'anon');
  await reject('anon has no endpoint execution permission',()=>proof(owner,'A',[row('records','r1')]),'42501');
  await db.exec('reset role');
  const n=(await db.query('select count(*)::int as n from public.sync_rows')).rows[0].n;
  check('proof never mutates remote rows',()=>assert.equal(n,10));
  console.log('PASS total '+passed);
} finally { await db.close(); }
