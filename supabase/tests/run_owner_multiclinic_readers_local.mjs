// Local synthetic PostgreSQL/WASM witness; never connects to a hosted DB.
// node supabase/tests/run_owner_multiclinic_readers_local.mjs --fixture-only <PGlite prefix>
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
  const norm=await migration('0133_speed_scale_audit_fixes.sql');
  await db.exec(norm.slice(norm.indexOf('create or replace function public.norm_name('),
    norm.indexOf('revoke all on function public.norm_name(text)')));
  await db.exec(await migration('20261225070120_thin_patient_directory.sql'));
  await db.exec(await migration('20261225134000_owner_multiclinic_readers.sql'));
  await db.query(`insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active)
    values ($1,$2,'clinic','{"patients_records":true,"finance":true}',true),
      ($3,$2,'admin','{}',true),($4,$2,'clinic','{"patients_records":true}',false)`,[member,owner,admin,revoked]);
  await db.query("insert into app_private.member_clinics values ($1,$2),($3,$2)",[member,clinic,revoked]);
  await db.query(`insert into public.sync_rows(user_id,entity,id,payload,clinic_id)
    values ($1,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}',null),
      ($2,'settings','app.config','{"value":{"clinics":["QA Clinic"]}}',null),
      ($3,'settings','app.config','{"value":{"clinics":["QA Clinic","Other Clinic"]}}',null)`,[owner,outsider,multi]);

  // Two configured clinics, explicit different pages; other tenant and
  // unassigned historical payloads must not enter either result.
  for(const [c,prefix] of [[clinic,'A'],['Other Clinic','B']]){
    await db.query(`insert into sync_rows(user_id,entity,id,clinic_id,payload)
      select $1,'appointments',$3::text||'-'||lpad(i::text,3,'0'),$2,
      jsonb_build_object('date','2026-12-28','patient_name','اختبار موعد '||i,
        'time','09:00','status','confirmed','notes','private-marker')
      from generate_series(1,25) i`,[multi,c,prefix]);
    await db.query(`insert into sync_rows(user_id,entity,id,clinic_id,payload)
      select $1,'patients',$3::text||'-p-'||lpad(i::text,3,'0'),$2,
      jsonb_build_object('name','اختبار مريض '||lpad(i::text,3,'0'),'file_code',$3::text||i,
        'phone','private-marker','notes','private-marker') from generate_series(1,45) i`,[multi,c,prefix]);
  }
  await db.query(`insert into sync_rows(user_id,entity,id,clinic_id,payload,_deleted) values
    ($1,'appointments','foreign-tenant',$3,'{"date":"2026-12-28"}',false),
    ($2,'appointments','unassigned',null,'{"clinic":"QA Clinic","date":"2026-12-28"}',false),
    ($2,'appointments','deleted',$3,'{"date":"2026-12-28"}',true),
    ($2,'appointments','invalid-date',$3,'{"date":"2026-12-32"}',false),
    ($2,'records','shared-id-link',$3,'{"patient_id":"B-p-001","name":"other old name"}',false),
    ($2,'records','stale-id-link',$3,'{"patient_id":"B-p-002"}',true),
    ($2,'records','name-only',$3,'{"patient_name":"اختبار مريض 003"}',false),
    ($2,'patients','deleted-p',$3,'{"name":"اختبار محذوف"}',true),
    ($1,'patients','foreign-p',$3,'{"name":"اختبار غيره"}',false)`,[outsider,multi,clinic]);
  const calendar=async(c,after=null,limit=20)=>(await db.query(
    'select public.scoped_calendar_week_page_v2($1,$2,$3,$4,$5,$6) as d',
    [c,from,to,after?.date??null,after?.id??null,limit])).rows[0].d;
  const dir=async(c,after=null,limit=20)=>(await db.query(
    'select * from public.list_thin_patients_owner_clinic_v2($1,$2,$3,$4)',
    [c,after?.sort_key??null,after?.id??null,limit])).rows;
  const collect=async(c)=>{
    const rows=[];const counts=[];let after=null;
    for(let i=0;i<5;i++){
      const p=await dir(c,after);
      counts.push(p.length);rows.push(...p);
      assert.ok(p.length<=20);
      if(p.length<20)break;after=p.at(-1);
    }
    assert.equal(new Set(rows.map(r=>r.id)).size,rows.length);
    assert.ok(rows.every(r=>r.clinic_id===c&&Object.keys(r).sort().join(',')==='clinic_id,file_code,id,name,sort_key'));
    assert.ok(!JSON.stringify(rows).includes('private-marker'));
    return {rows,counts};
  };
  await auth(multi);
  await assert.rejects(page(null),/calendar_scope_unavailable/); // v1 still refuses multi
  for(const [c,prefix] of [[clinic,'A'],['Other Clinic','B']]){
    const first=await calendar(c);
    assert.equal(first.actor,multi);assert.equal(first.clinic,c);assert.equal(first.rows.length,20);
    const next=await calendar(c,first.next);
    assert.equal(next.rows.length,5);assert.equal(next.next,null);
    const all=[...first.rows,...next.rows];
    assert.equal(new Set(all.map(r=>r.id)).size,25);
    assert.ok(all.every(r=>r.clinic_id===c&&r.id.startsWith(prefix+'-')));
    assert.ok(!JSON.stringify(all).includes('private-marker'));
    const directory=await collect(c);
    assert.deepEqual(directory.counts,c===clinic?[20,20,6]:[20,20,5]);
    if(c===clinic){
      assert.ok(directory.rows.some(r=>r.id==='B-p-001'));
      assert.ok(!directory.rows.some(r=>r.id==='B-p-002'||r.id==='B-p-003'));
    }else assert.ok(directory.rows.every(r=>r.id.startsWith('B-p-')));
  }
  pass('two explicit clinics: 20/5 calendar pages each; directory 20/20/6 and 20/20/5, exact shared link only');
  for(const c of [null,'',' ','Other','QA Clinic ','Unknown']){
    await assert.rejects(calendar(c),/calendar_scope_unavailable/);
    await assert.rejects(dir(c),/patient_directory_scope_unavailable/);
  }
  await assert.rejects(calendar(clinic,null,21),/invalid_calendar_cursor/);
  await assert.rejects(dir(clinic,null,21),/invalid_patient_directory_cursor/);
  pass('blank, unknown or ambiguous scope and oversized pages rejected');
  for(const actor of [member,admin,revoked,missing]){
    await auth(actor);
    await assert.rejects(calendar(clinic),/calendar_scope_unavailable/);
    await assert.rejects(dir(clinic),/patient_directory_scope_unavailable/);
  }
  await auth(outsider);
  assert.deepEqual((await calendar(clinic)).rows.map(r=>r.id),['foreign-tenant']);
  assert.deepEqual((await dir(clinic)).map(r=>r.id),['foreign-p']);
  await auth('');
  await assert.rejects(calendar(clinic),/authentication_required/);
  await assert.rejects(dir(clinic),/authentication_required/);
  await db.exec('reset role;set role anon');
  await assert.rejects(calendar(clinic),/permission denied/);
  await assert.rejects(dir(clinic),/permission denied/);
  await db.exec('reset role');
  const acl=(await db.query(`select
    has_function_privilege('authenticated','public.scoped_calendar_week_page_v2(text,date,date,date,text,integer)','execute') calendar,
    has_function_privilege('authenticated','public.list_thin_patients_owner_clinic_v2(text,text,text,integer)','execute') directory,
    has_function_privilege('authenticated','app_private.owner_selected_clinic_v2(text)','execute') helper`)).rows;
  assert.deepEqual(acl,[{calendar:true,directory:true,helper:false}]);
  await db.exec(await readFile(new URL('../rollback/20261225134000_owner_multiclinic_readers.sql',import.meta.url),'utf8'));
  assert.equal((await db.query("select to_regprocedure('public.scoped_calendar_week_page_v1(text,date,date,date,text,integer)') is not null as v1")).rows[0].v1,true);
  assert.equal((await db.query("select to_regprocedure('public.scoped_calendar_week_page_v2(text,date,date,date,text,integer)') is null as removed")).rows[0].removed,true);
  await db.exec(await migration('20261225134000_owner_multiclinic_readers.sql'));
  await auth(multi);
  assert.equal((await calendar(clinic)).rows.length,20);
  pass('owner/member/admin/revoked/anon isolation, ACL and rollback leave v1 untouched');
}finally{await db.close();}
