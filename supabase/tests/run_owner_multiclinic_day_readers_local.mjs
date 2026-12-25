// Local synthetic PostgreSQL/WASM witness; never connects to a hosted DB.
// node supabase/tests/run_owner_multiclinic_day_readers_local.mjs --fixture-only <PGlite prefix>
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';
if (process.argv.length!==4 || process.argv[2]!=='--fixture-only' || /:\/\//.test(process.argv[3])) {
  throw new Error('Explicit --fixture-only and local PGlite npm prefix required; URLs forbidden');
}
const {PGlite}=await import(pathToFileURL(resolve(process.argv[3],'node_modules/@electric-sql/pglite/dist/index.js')).href);
const db=new PGlite();
const migration=name=>readFile(new URL('../migrations/'+name,import.meta.url),'utf8');
const owner='aaaaaaaa-0000-4000-8000-000000000001';
const outsider='bbbbbbbb-0000-4000-8000-000000000002';
const member='aaaaaaaa-0000-4000-8000-000000000011';
const admin='aaaaaaaa-0000-4000-8000-000000000012';
const revoked='aaaaaaaa-0000-4000-8000-000000000013';
const finance='aaaaaaaa-0000-4000-8000-000000000014';
const clinical='aaaaaaaa-0000-4000-8000-000000000015';
const booking='aaaaaaaa-0000-4000-8000-000000000016';
const multi='cccccccc-0000-4000-8000-000000000003';
const missing='dddddddd-0000-4000-8000-000000000004';
const clinic='QA Clinic';
const day='2026-12-31';
const filename='20261225130000_scoped_owner_day_activity.sql';
let groups=0;
const pass=title=>{groups++;console.log('PASS '+title)};
const auth=async uid=>{
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)",[uid]);
  await db.exec('set role authenticated');
};
const counts=(a,r,p)=>({appointment_rows:a,record_rows:r,prosthetic_rows:p});
try {
  await db.exec(`
    create role authenticated; create role anon;
    create schema auth; create schema app_private;
    create function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
    $$;
    grant usage on schema auth,app_private to authenticated;
    create table app_private.tenant_members(user_id uuid primary key,tenant_id uuid,role text,
      permissions jsonb,active boolean default true,revoked_at timestamptz);
    create table app_private.member_clinics(user_id uuid,clinic_id text);
    create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,
      _hlc text,_deleted boolean not null default false,_origin text,server_seq bigint default 1,
      updated_at timestamptz default now(),txid bigint not null default 1,
      primary key(user_id,entity,id));
    revoke all on public.sync_rows from public,anon,authenticated;
    -- Global admin registry is outside this reduced fixture; deny it, never
    -- simulate a global admin grant. Day activity itself checks exact owner.
    create function public.is_admin() returns boolean language sql stable as $$select false$$;
  `);
  const v=(await db.query('select version() as v')).rows[0].v;
  assert.match(v,/PGlite .*wasm32/);
  const tenantSql=await migration('0120_isolation_membership.sql');
  await db.exec(tenantSql.slice(tenantSql.indexOf('create or replace function app_private.my_tenant()'),
    tenantSql.indexOf('-- ───────────────────────── my_clinics()')));
  const grantsSql=await migration('0143_enforce_clinic_member_permissions.sql');
  await db.exec(grantsSql.slice(grantsSql.indexOf('create or replace function app_private.member_has_permission('),
    grantsSql.indexOf('-- RLS filters rows')));
  const clinicSql=await migration('0123_isolation_sync_functions.sql');
  await db.exec(clinicSql.slice(clinicSql.indexOf('CREATE OR REPLACE FUNCTION app_private.clinic_names_full('),
    clinicSql.indexOf('-- حارسُ الاشتراك (clinic_readonly_set)')));
  const indexSql=await migration('0133_speed_scale_audit_fixes.sql');
  await db.exec(indexSql.slice(indexSql.indexOf('create index if not exists idx_sync_rows_user_entity_date_c'),
    indexSql.indexOf('-- فهرسٌ بترتيب "C" لتاريخ دخل التحاليل')));
  await db.exec(await migration(filename));
  const m=await migration('0132_money_month_compute.sql');
  await db.exec(m.slice(m.indexOf('create or replace function app_private.m_ws('),m.indexOf('-- jsNumber')));
  await db.exec(grantsSql.slice(grantsSql.indexOf('create or replace function app_private.require_finance('),
    grantsSql.indexOf('-- Fingerprints are a finance read path too.')));
  await db.exec(await migration('20261225131500_scoped_owner_day_finance_subset.sql'));
  await db.exec(await migration('20261225134000_owner_multiclinic_readers.sql'));
  const v2='20261225135000_owner_multiclinic_day_readers.sql';
  await db.exec(await migration(v2));
  await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
    values ($1,$2,'clinic','{"patients_records":true,"finance":true}',true),
      ($3,$2,'admin','{}',true),($4,$2,'clinic','{"patients_records":true}',false)`,[member,multi,admin,revoked]);
  await db.query('insert into app_private.member_clinics values ($1,$2),($3,$2)',[member,clinic,revoked]);
  await db.query(`insert into public.sync_rows(user_id,entity,id,payload)
    values ($1,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}'),
    ($2,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}'),
    ($3,'settings','app.config','{"value":{"clinics":["QA Clinic","Other Clinic"]}}')`,[owner,outsider,multi]);
  const other='Other Clinic';
  const put=async(entity,id,c,p,deleted=false,who=multi)=>db.query(
    'insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_deleted) values($1,$2,$3,$4,$5,$6)',
    [who,entity,id,c,p,deleted]);
  for(const c of [clinic,other]){
    const prefix=c===clinic?'a':'b';
    await put('appointments',prefix+'-appt',c,{date:day,notes:'private-marker'});
    if(c===other)await put('appointments','b-appt2',c,{date:day,isBreak:true});
    await put('records',prefix+'-cash',c,{date:day,clinic:c,service:'حشو',payment:'نقدي',amount:c===clinic?10.15:22.33});
    await put('records',prefix+'-transfer',c,{date:day,incomeDate:day,clinic:c,payment:'تحويل',amount:c===clinic?1.23:4.56});
    await put('records',prefix+'-cross',c,{date:'2026-10-01',incomeDate:day,clinic:c,payment:'كاش',amount:c===clinic?1.01:2.02});
    for(const flag of ['isDebt','isDebtPayment','isAnalysis']){
      await put('records',prefix+flag,c,{date:day,clinic:c,payment:'كاش',amount:999,[flag]:true});
    }
    await put('records',prefix+'-refund',c,{date:day,clinic:c,payment:'كاش',amount:-999});
    await put('records',prefix+'-future-income',c,{date:day,incomeDate:'2027-01-01',clinic:c,payment:'كاش',amount:999});
    await put('prosthetics',prefix+'-pros',c,{date:day,clinic:c,total:999,payment:'كاش'});
    await put('expenses',prefix+'-expense',c,{date:day,amount:c===clinic?2:5,payment:c===clinic?'نقد':'تحويل'});
  }
  await put('records','unassigned',null,{date:day,clinic,payment:'كاش',amount:10000});
  await put('records','conflicting-label',clinic,{date:day,clinic:other,payment:'كاش',amount:10000});
  await put('records','deleted',clinic,{date:day,clinic,payment:'كاش',amount:10000},true);
  await put('records','foreign',clinic,{date:day,clinic,payment:'كاش',amount:10000},false,outsider);
  await put('expenses','shared',null,{date:day,payment:'كاش',amount:10000});
  await db.query(`insert into public.sync_rows(user_id,entity,id,clinic_id,payload)
     select $1,'records','history-'||i,$2,jsonb_build_object('date','2020-01-01','clinic',$2::text,'amount',10000,'payment','كاش')
     from generate_series(1,12000)i`,[multi,clinic]);
  await db.exec('analyze public.sync_rows');
  const rowCount=(await db.query('select count(*)::int n from sync_rows')).rows[0].n;
  const fingerprint=async()=> (await db.query(`select md5(string_agg(md5(to_jsonb(s)::text),''
      order by user_id,entity,id)) hash from sync_rows s`)).rows[0].hash;
  const before=await fingerprint();
  const activity=async(c,d=day,version=2)=>(await db.query(
    'select public.scoped_owner_day_activity_v'+version+'($1,$2) j',[c,d])).rows[0].j;
  const money=async(c,d=day,version=2)=>(await db.query(
    'select public.scoped_owner_day_finance_subset_v'+version+'($1,$2) j',[c,d])).rows[0].j;
  await auth(multi);
  const a=await activity(clinic),b=await activity(other);
  assert.deepEqual(a.counts,counts(1,8,1));
  assert.deepEqual(b.counts,counts(2,7,1));
  assert.equal(a.clinic,clinic);assert.equal(b.clinic,other);
  assert.equal(a.actor,multi);assert.equal(b.actor,multi);
  const ma=await money(clinic),mb=await money(other);
  assert.deepEqual(ma.amounts,{record_cash:1116,record_transfer:123,expense_cash:200,expense_transfer:0});
  assert.deepEqual(mb.amounts,{record_cash:2435,record_transfer:456,expense_cash:0,expense_transfer:500});
  assert.ok(!JSON.stringify([a,b,ma,mb]).includes('private-marker'));
  pass('distinct selected clinic physical day counts and exact effective-day cent subsets');
  for(const c of [null,'',' QA Clinic','QA Clinic ','all','Unknown','x'.repeat(513)]){
    await assert.rejects(activity(c),/day_activity_scope_unavailable/);
    await assert.rejects(money(c),/day_finance_scope_unavailable/);
  }
  await assert.rejects(activity(clinic,day,1),/day_activity_scope_unavailable/);
  await assert.rejects(money(clinic,day,1),/day_finance_scope_unavailable/);
  for(const actor of [member,admin,revoked,missing]){
    await auth(actor);
    await assert.rejects(activity(clinic),/day_activity_scope_unavailable/);
    await assert.rejects(money(clinic),/day_finance_scope_unavailable|finance_forbidden/);
  }
  await auth(outsider);
  assert.deepEqual((await activity(clinic)).counts,counts(0,1,0));
  assert.deepEqual((await money(clinic)).amounts,{record_cash:1000000,record_transfer:0,expense_cash:0,expense_transfer:0});
  await auth('');
  await assert.rejects(activity(clinic),/authentication_required/);
  await assert.rejects(money(clinic),/authentication_required/);
  await db.exec('reset role;set role anon');
  await assert.rejects(activity(clinic),/permission denied/);
  await assert.rejects(money(clinic),/permission denied/);
  pass('all/blank/foreign clinics, members, delegated admins, revoked and anonymous denied; v1 unchanged');
  await db.exec('reset role');
  assert.equal(await fingerprint(),before);
  const acl=(await db.query(`select
    has_function_privilege('authenticated','public.scoped_owner_day_activity_v2(text,date)','execute') a,
    has_function_privilege('authenticated','public.scoped_owner_day_finance_subset_v2(text,date)','execute') f,
    has_function_privilege('anon','public.scoped_owner_day_activity_v2(text,date)','execute') anon_a,
    has_function_privilege('anon','public.scoped_owner_day_finance_subset_v2(text,date)','execute') anon_f`)).rows[0];
  assert.deepEqual(acl,{a:true,f:true,anon_a:false,anon_f:false});
  await db.exec(await readFile(new URL('../rollback/'+v2,import.meta.url),'utf8'));
  const gone=(await db.query(`select
    to_regprocedure('public.scoped_owner_day_activity_v2(text,date)') is null a,
    to_regprocedure('public.scoped_owner_day_finance_subset_v2(text,date)') is null f,
    to_regprocedure('public.scoped_owner_day_activity_v1(text,date)') is not null av1,
    to_regprocedure('public.scoped_owner_day_finance_subset_v1(text,date)') is not null fv1,
    to_regprocedure('app_private.owner_selected_clinic_v2(text)') is not null guard`)).rows[0];
  assert.deepEqual(gone,{a:true,f:true,av1:true,fv1:true,guard:true});
  await db.exec(await migration(v2));await auth(multi);
  assert.deepEqual((await money(other)).amounts,mb.amounts);
  await db.exec('reset role');assert.equal(await fingerprint(),before);
  assert.equal((await db.query('select count(*)::int n from sync_rows')).rows[0].n,rowCount);
  console.log('PASS '+groups+' groups + rollback/reapply; no source content changes in '+rowCount+' synthetic rows');
}finally{await db.close();}
