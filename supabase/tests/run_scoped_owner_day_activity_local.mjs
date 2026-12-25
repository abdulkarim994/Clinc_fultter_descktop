// Local synthetic PostgreSQL/WASM witness; never connects to a hosted DB.
// node supabase/tests/run_scoped_owner_day_activity_local.mjs --fixture-only <PGlite prefix>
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
const get=async (label,d=day,c=clinic)=>{
  const start=performance.now();
  const result=(await db.query('select public.scoped_owner_day_activity_v1($1,$2) result',[c,d])).rows[0].result;
  if(label) console.log('SYNTHETIC_QA_METRIC '+JSON.stringify({operation:label,engine:'PGlite',synthetic:true,
    elapsedMs:+(performance.now()-start).toFixed(3),requests:1,
    serializedJsonBytes:Buffer.byteLength(JSON.stringify(result)),processRssBytes:process.memoryUsage().rss}));
  return result;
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
  await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
    values ($1,$2,'clinic','{"patients_records":true,"finance":true}',true),
      ($3,$2,'admin','{}',true),($4,$2,'clinic','{"patients_records":true}',false)`,[member,owner,admin,revoked]);
  await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
    values ($1,$4,'clinic','{"finance":true}',true),
      ($2,$4,'clinic','{"patients_records":true}',true),($3,$4,'clinic','{}',true)`,[finance,clinical,booking,owner]);
  await db.query("insert into app_private.member_clinics values ($1,$4),($2,$4),($3,$4)",[finance,clinical,booking,clinic]);
  await db.query("insert into app_private.member_clinics values ($1,$2),($3,$2)",[member,clinic,revoked]);
  await db.query(`insert into public.sync_rows(user_id,entity,id,payload,clinic_id)
    values ($1,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}',null),
      ($2,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}',null),
      ($3,'settings','app.config','{"value":{"clinics":["QA Clinic","Other Clinic"]}}',null)`,[owner,outsider,multi]);
  await db.query(`insert into sync_rows(user_id,entity,id,clinic_id,payload,_deleted)
    values ($1,'appointments','valid-app',$3,'{"date":"2026-12-31","notes":"synthetic-only-marker","amount":123}',false),
      ($1,'appointments','break',$3,'{"date":"2026-12-31","isBreak":true}',false),
      ($1,'records','record',$3,'{"date":"2026-12-31","incomeDate":"2027-01-01","amount":123}',false),
      ($1,'prosthetics','pros',$3,'{"date":"2026-12-31","details":{"secret":"synthetic-only-marker"}}',false),
      ($1,'appointments','deleted',$3,'{"date":"2026-12-31"}',true),
      ($1,'records','wrong-clinic','Other Clinic','{"date":"2026-12-31","clinic":"QA Clinic"}',false),
      ($1,'records','missing-clinic',null,'{"date":"2026-12-31","clinic":"QA Clinic"}',false),
      ($1,'records','other-day',$3,'{"date":"2027-01-01","incomeDate":"2026-12-31"}',false),
      ($1,'records','time',$3,'{"date":"2026-12-31T00:00:00Z"}',false),
      ($1,'records','offset',$3,'{"date":"2026-12-30T23:59:59-03:00"}',false),
      ($1,'records','malformed',$3,'{"date":"2026-12-32"}',false),
      ($1,'records','malformed-object',$3,'{"date":{"date":"2026-12-31"}}',false),
      ($1,'records','malformed-array',$3,'{"date":["2026-12-31"]}',false),
      ($1,'records','null-date',$3,'{"date":null}',false),
      ($1,'expenses','expense',$3,'{"date":"2026-12-31","amount":999}',false),
      ($1,'debts','debt',$3,'{"date":"2026-12-31","amount":999}',false),
      ($2,'records','foreign-row',$3,'{"date":"2026-12-31"}',false)`,[owner,outsider,clinic]);
  // Representative archive volume: 13k appointments, 69.5k records, 1300
  // prosthetics, all deterministic across two owner scopes and past dates.
  await db.query(`insert into sync_rows(user_id,entity,id,clinic_id,payload)
    select case when i%2=0 then $1::uuid else $2::uuid end,entity,'history-'||i,$3,
      jsonb_build_object('date',(date '2020-01-01'+(i*17)%2200)::text,
        'notes',repeat('synthetic-only-marker ',8),'amount',i)
    from (values ('appointments',13000),('records',69500),('prosthetics',1300)) e(entity,n)
    cross join lateral generate_series(1,n) i`,[owner,outsider,clinic]);
  await db.exec('analyze public.sync_rows');
  const count=(await db.query('select count(*)::int n from sync_rows')).rows[0].n;
  assert.equal(count,83820);
  const fingerprint=async()=> (await db.query(`select md5(string_agg(md5(to_jsonb(s)::text),''
      order by user_id,entity,id)) as hash from sync_rows s`)).rows[0].hash;
  await db.exec("set timezone='UTC'");
  const before=await fingerprint();
  await auth(owner);
  const first=await get('owner_exact_day');
  assert.deepEqual(first,{protocol:1,actor:owner,clinic,day,scope:'exact_assigned_live_rows_only',counts:counts(2,1,1)});
  assert.ok(!JSON.stringify(first).includes('synthetic-only-marker'));
  pass('counts only, includes break row; excludes financial entities, foreign scope, tombstones and invalid dates');
  assert.deepEqual((await get('adjacent_day','2027-01-01')).counts,counts(0,1,0));
  assert.deepEqual((await get('empty_day','2027-01-02')).counts,counts(0,0,0));
  // Exact dates are clinic calendar keys, not UTC timestamps or incomeDate.
  await db.exec("set timezone='Pacific/Kiritimati'");
  assert.deepEqual((await get(null)).counts,counts(2,1,1));
  await db.exec("set timezone='America/Adak'");
  assert.deepEqual((await get(null)).counts,counts(2,1,1));
  for(const d of [null,'infinity','-infinity','10000-01-01','0001-01-01 BC'])
    await assert.rejects(get(null,d),/invalid_day_activity_date/);
  await assert.rejects(get(null,'2026-12-32'),/date\/time field value out of range/);
  pass('calendar boundary, timezone invariance, empty and invalid dates');
  for(const c of [null,'',' QA Clinic','QA Clinic ','Other Clinic','x'.repeat(513)])
    await assert.rejects(get(null,day,c),/day_activity_scope_unavailable/);
  await auth(outsider);
  assert.deepEqual((await get('other_owner')).counts,counts(0,1,0));
  for(const actor of [member,admin,revoked,finance,clinical,booking,multi,missing]){
    await auth(actor);
    await assert.rejects(get(null),/day_activity_scope_unavailable/);
  }
  await auth('');
  await assert.rejects(get(null),/authentication_required/);
  await db.exec('reset role; set role anon');
  await assert.rejects(get(null),/permission denied/);
  pass('wrong clinic, foreign scope, restricted member/admin/revoked, multi/no config and anon denied');
  await db.exec('reset role');
  await db.exec("set timezone='UTC'");
  const plan=(await db.query(`explain(analyze,buffers,format json)
    select count(*) filter(where s.entity='appointments'),count(*) filter(where s.entity='records'),
      count(*) filter(where s.entity='prosthetics') from public.sync_rows s
    where s.user_id=$1 and s.entity in ('appointments','records','prosthetics')
      and s.clinic_id=$2 and not s._deleted
      and (s.payload->>'date') collate "C"=$3 collate "C"`,[owner,clinic,day])).rows[0]['QUERY PLAN'][0];
  assert.ok(JSON.stringify(plan).includes('idx_sync_rows_user_entity_date_c'));
  console.log('SYNTHETIC_QA_METRIC '+JSON.stringify({operation:'day_activity_inner_plan',synthetic:true,rows:count,
    executionMs:plan['Execution Time'],index:'idx_sync_rows_user_entity_date_c',scope:'indexed source selection without RPC/visibility overhead'}));
  assert.equal((await db.query('select count(*)::int n from sync_rows')).rows[0].n,count);
  assert.equal(await fingerprint(),before);
  pass('indexed date selection and zero source row content change');
  await db.exec(await readFile(new URL('../rollback/'+filename,import.meta.url),'utf8'));
  assert.equal((await db.query("select to_regprocedure('public.scoped_owner_day_activity_v1(text,date)') is null absent")).rows[0].absent,true);
  assert.equal((await db.query('select count(*)::int n from sync_rows')).rows[0].n,count);
  assert.equal(await fingerprint(),before);
  await db.exec(await migration(filename));await auth(owner);
  assert.deepEqual((await get('reapply')).counts,counts(2,1,1));
  pass('rollback removes only endpoint; reapply restores exact behavior');
  console.log('PASS total '+groups+' scoped day activity groups');
}finally {await db.close();}
