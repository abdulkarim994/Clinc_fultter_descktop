// Local synthetic PostgreSQL/WASM witness; never connects to a hosted DB.
// node supabase/tests/run_scoped_calendar_week_local.mjs --fixture-only <PGlite prefix>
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
const multi='cccccccc-0000-4000-8000-000000000003';
const missing='dddddddd-0000-4000-8000-000000000004';
const clinic='QA Clinic';
const from='2026-12-26', to='2027-01-02';
const filename='20261225110000_scoped_calendar_week_page.sql';
let groups=0;
const pass=title=>{groups++;console.log('PASS '+title)};
const auth=async uid=>{
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)",[uid]);
  await db.exec('set role authenticated');
};
const page=async (label,{c=clinic,f=from,t=to,afterDate=null,afterId=null,limit=20}={})=>{
  const start=performance.now();
  const result=(await db.query('select public.scoped_calendar_week_page_v1($1,$2,$3,$4,$5,$6) as result',
    [c,f,t,afterDate,afterId,limit])).rows[0].result;
  if(label) console.log('SYNTHETIC_QA_METRIC '+JSON.stringify({operation:label,engine:'PGlite',synthetic:true,
    elapsedMs:+(performance.now()-start).toFixed(3),requests:1,rows:result.rows.length,
    serializedJsonBytes:Buffer.byteLength(JSON.stringify(result)),processRssBytes:process.memoryUsage().rss}));
  return result;
};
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
    -- simulate a global admin grant. Calendar itself checks exact owner.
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
  await db.query("insert into app_private.member_clinics values ($1,$2),($3,$2)",[member,clinic,revoked]);
  await db.query(`insert into public.sync_rows(user_id,entity,id,payload,clinic_id)
    values ($1,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}',null),
      ($2,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}',null),
      ($3,'settings','app.config','{"value":{"clinics":["QA Clinic","Other Clinic"]}}',null)`,[owner,outsider,multi]);
  await db.query(`insert into sync_rows(user_id,entity,id,clinic_id,payload)
    select $1,'appointments','qa-'||lpad(i::text,3,'0'),$2,
      jsonb_build_object('date',case when i=21 then '2027-01-01' else '2026-12-28' end,
      'patient_name',case when i=20 then jsonb_build_object('notes','nested-private-marker') else to_jsonb('اختبار موعد'::text) end,
      'time',case when i=20 then jsonb_build_array('unsafe-time-marker') else to_jsonb('09:00'::text) end,
      'service',case when i=20 then '9001'::jsonb else to_jsonb('اختبار خدمة'::text) end,
      'status',case when i=20 then 'true'::jsonb else to_jsonb('confirmed'::text) end,
      'clinic',$2::text,'notes','top-level-private-marker','phone','private-marker','payload','private-marker')
      from generate_series(1,21) i`,[owner,clinic]);
  await db.query(`insert into sync_rows(user_id,entity,id,clinic_id,payload,_deleted) values
    ($1,'appointments','foreign-tenant',$3,'{"date":"2026-12-28"}',false),
    ($2,'appointments','foreign-clinic','Other Clinic','{"date":"2026-12-28"}',false),
    ($2,'appointments','missing-clinic',null,'{"clinic":"QA Clinic","date":"2026-12-28"}',false),
    ($2,'appointments','deleted',$3,'{"date":"2026-12-28"}',true),
    ($2,'appointments','end-exclusive',$3,'{"date":"2027-01-02"}',false),
    ($2,'appointments','before-range',$3,'{"date":"2026-12-25"}',false),
    ($2,'appointments','invalid-day',$3,'{"date":"2026-12-32"}',false),
    ($2,'appointments','invalid-timestamp',$3,'{"date":"2026-12-28T09:00"}',false),
    ($2,'appointments','invalid-object-date',$3,'{"date":{"date":"2026-12-28"}}',false),
    ($2,'records','wrong-entity',$3,'{"date":"2026-12-28"}',false)`,[outsider,owner,clinic]);
  // Representative appointment volume with deterministic historical and
  // foreign-tenant rows; the exact owner week still has just 21 valid rows.
  await db.query(`insert into sync_rows(user_id,entity,id,clinic_id,payload)
    select case when i%2=0 then $1::uuid else $2::uuid end,'appointments','history-'||i,$3,
      jsonb_build_object('date',(date '2021-01-01'+(i*17)%2080)::text,'patient_name','اختبار أرشيف',
        'notes',repeat('synthetic-only ',8)) from generate_series(1,13000) i`,[owner,outsider,clinic]);
  await db.exec('analyze public.sync_rows');
  const count=(await db.query('select count(*)::int n from public.sync_rows')).rows[0].n;
  assert.equal(count,13034);
  await auth(owner);
  const first=await page('calendar_first_20');
  assert.equal(first.protocol,1);
  assert.equal(first.actor,owner);
  assert.equal(first.clinic,clinic);
  assert.equal(first.scope,'exact_assigned_server_rows');
  assert.equal(first.from,from);assert.equal(first.to,to);
  assert.deepEqual(first.rows.map(r=>r.id),Array.from({length:20},(_,i)=>'qa-'+String(i+1).padStart(3,'0')));
  assert.equal(first.has_more,true);
  assert.deepEqual(first.next,{date:'2026-12-28',id:'qa-020'});
  assert.ok(first.rows.every(r=>Object.keys(r).sort().join(',')==='clinic_id,date,id,patient_name,service,status,time'));
  assert.ok(!JSON.stringify(first).includes('private-marker'));
  const malformed=first.rows[19];
  assert.equal(malformed.patient_name,null);
  assert.equal(malformed.time,null);
  assert.equal(malformed.service,null);
  assert.equal(malformed.status,null);
  pass('exact owner first 20, bounded scalar projection and nested legacy objects not leaked');
  const next=await page('calendar_terminal_1',{afterDate:first.next.date,afterId:first.next.id});
  assert.deepEqual(next.rows.map(r=>r.id),['qa-021']);
  assert.equal(next.has_more,false);assert.equal(next.next,null);
  assert.equal(next.rows[0].date,'2027-01-01');
  pass('stable keyset 20/1 across year, excludes malformed day/foreign tenant/clinic/tombstone/outside range/other entity');
  const empty=await page('calendar_empty_week',{f:'2027-01-03',t:'2027-01-10'});
  assert.deepEqual(empty.rows,[]);assert.equal(empty.has_more,false);
  await assert.rejects(page(null,{c:'Other Clinic'}),/calendar_scope_unavailable/);
  for(const args of [{f:'2026-12-25',t:'2027-01-02'},{f:from,t:from},{limit:21},
    {limit:0},{afterDate:'2026-12-28'},{afterId:'qa-020'},{afterDate:'2027-01-02',afterId:'qa-020'}]){
    await assert.rejects(page(null,args),/invalid_calendar_cursor/);
  }
  pass('empty week, wrong clinic, oversized window/limit and invalid cursor fail closed');
  await auth(outsider);
  const external=await page('calendar_other_owner');
  assert.deepEqual(external.rows.map(r=>r.id),['foreign-tenant']);
  for(const actor of [member,admin,revoked,multi,missing]){
    await auth(actor);
    await assert.rejects(page(null),/calendar_scope_unavailable/);
  }
  await auth('');
  await assert.rejects(page(null),/authentication_required/);
  await db.exec('reset role; set role anon');
  await assert.rejects(page(null),/permission denied/);
  pass('other owner cannot infer rows; clinic member, tenant admin, revoked, multi/no-config owners and anon denied');
  await db.exec('reset role');
  const plan=(await db.query(`explain(analyze,buffers,format json)
    select id,payload->>'date' from public.sync_rows
      where user_id=$1 and entity='appointments' and not _deleted and clinic_id=$2
        and (payload->>'date') collate "C">=$3 collate "C"
        and (payload->>'date') collate "C"<$4 collate "C"
      order by (payload->>'date') collate "C",id collate "C" limit 21`,[owner,clinic,from,to])).rows[0]['QUERY PLAN'][0];
  assert.ok(JSON.stringify(plan).includes('idx_sync_rows_user_entity_date_c'));
  console.log('SYNTHETIC_QA_METRIC '+JSON.stringify({operation:'calendar_inner_range_plan',synthetic:true,
    rows:count,executionMs:plan['Execution Time'],index:'idx_sync_rows_user_entity_date_c'}));
  assert.equal((await db.query('select count(*)::int n from sync_rows')).rows[0].n,count);
  pass('indexed inner date-range plan and no changes to data');
  const rollback=await readFile(new URL('../rollback/'+filename,import.meta.url),'utf8');
  await db.exec(rollback);
  assert.equal((await db.query("select to_regprocedure('public.scoped_calendar_week_page_v1(text,date,date,date,text,integer)') is null as absent")).rows[0].absent,true);
  await db.exec(await migration(filename));await auth(owner);
  assert.equal((await page('calendar_reapply_first')).rows.length,20);
  pass('rollback removes endpoint only, reapply restores behavior');
  console.log('PASS total '+groups+' scoped calendar groups');
}finally {await db.close();}
