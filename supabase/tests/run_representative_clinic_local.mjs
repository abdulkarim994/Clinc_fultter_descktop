// Synthetic representative QA; never connects to Supabase or a URL.
// Usage: node supabase/tests/run_representative_clinic_local.mjs --fixture-only <PGlite npm prefix>
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {resolve} from 'node:path';
import {pathToFileURL} from 'node:url';

if (process.argv.length !== 4 || process.argv[2] !== '--fixture-only' ||
    /:\/\//.test(process.argv[3])) {
  throw new Error('Explicit --fixture-only and a local PGlite installation prefix required; database URLs are forbidden');
}
const moduleRoot = resolve(process.argv[3], 'node_modules/@electric-sql/pglite/dist');
const {PGlite} = await import(pathToFileURL(resolve(moduleRoot, 'index.js')).href);
const {pg_trgm} = await import(pathToFileURL(resolve(moduleRoot, 'contrib/pg_trgm.js')).href);
// No path, connection string, external network, credential or persistent DB.
const db = new PGlite({extensions: {pg_trgm}});
const migration = name => readFile(new URL('../migrations/' + name, import.meta.url), 'utf8');
const owner = '11111111-0000-4000-8000-000000000001';
const outsider = '22222222-0000-4000-8000-000000000002';
const clinical = '11111111-0000-4000-8000-000000000011';
const finance = '11111111-0000-4000-8000-000000000012';
const both = '11111111-0000-4000-8000-000000000013';
const revoked = '11111111-0000-4000-8000-000000000014';
const pid = 'syn-p-00001';
let groups = 0;
const pass = title => { groups++; console.log('PASS ' + title); };
function metric(operation, extra) {
  console.log('SYNTHETIC_QA_METRIC ' + JSON.stringify({operation, synthetic: true, engine: 'PGlite', ...extra}));
}
const auth = async uid => {
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub',$1,false)", [uid]);
  await db.exec('set role authenticated');
};
const timed = async (operation, sql, args, unwrap = rows => rows) => {
  const start = performance.now();
  const value = unwrap((await db.query(sql, args)).rows);
  metric(operation, {elapsedMs: +(performance.now() - start).toFixed(3),
    requests: 1, serializedJsonBytes: Buffer.byteLength(JSON.stringify(value)),
    rows: Array.isArray(value) ? value.length : value?.rows?.length ?? 1,
    processRssBytes: process.memoryUsage().rss});
  return value;
};
const directory = (label, after = null, clinic = null, cap = 20) =>
  timed(label, 'select * from public.list_thin_patients_v1($1,null,$2,$3,$4)',
    [clinic,after?.sort_key ?? null,after?.id ?? null,cap]);
const search = (label, query, after = null) =>
  timed(label, 'select * from public.search_patients_v2($1,$2,$3,$4,21)',
    [query,after?.bucket ?? null,after?.sort_key ?? null,after?.id ?? null]);
const summary = (label, clinic = 'qa-A') =>
  timed(label, 'select public.fetch_patient_exact_view_summary($1,$2) as d',[pid,clinic], rows=>rows[0].d);
const section = (label, type, after = null) =>
  timed(label, 'select public.fetch_patient_section_page($1,$2,$3,$4,$5,20) as d',
    [pid,type,'qa-A',after?.txid ?? null,after?.id ?? null],rows=>rows[0].d);
try {
  await db.exec(`
    create role authenticated; create role anon;
    create schema auth; create schema app_private; create schema extensions;
    create extension pg_trgm with schema extensions;
    create function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
    $$;
    grant usage on schema auth,app_private to authenticated;
    create table app_private.tenant_members(user_id uuid primary key,tenant_id uuid,role text,
      permissions jsonb,active boolean default true,revoked_at timestamptz);
    create table app_private.member_clinics(user_id uuid,clinic_id text);
    create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,
      _hlc text,_deleted boolean not null default false,_origin text,server_seq bigint default 1,
      updated_at timestamptz default now(),txid bigint not null,
      primary key(user_id,entity,id));
    revoke all on public.sync_rows from public,anon,authenticated;
  `);
  // Actual repository migration definitions, not independent algorithm mocks.
  const tenantSql = await migration('0120_isolation_membership.sql');
  await db.exec(tenantSql.slice(tenantSql.indexOf('create or replace function app_private.my_tenant()'),
    tenantSql.indexOf('-- ───────────────────────── my_clinics()')));
  const grantsSql = await migration('0143_enforce_clinic_member_permissions.sql');
  await db.exec(grantsSql.slice(grantsSql.indexOf('create or replace function app_private.member_has_permission('),
    grantsSql.indexOf('-- RLS filters rows')));
  const viewSql = await migration('0146_rls_owner_fast_path.sql');
  await db.exec(viewSql.slice(viewSql.indexOf('create or replace view public.member_sync_rows')));
  await db.exec('grant select on public.member_sync_rows to authenticated');
  const normSql = await migration('0133_speed_scale_audit_fixes.sql');
  await db.exec(normSql.slice(normSql.indexOf('create or replace function public.norm_name('),
    normSql.indexOf('revoke all on function public.norm_name(text)')));
  const phoneSql = await migration('0110_search_patients_v2.sql');
  const phoneStart = phoneSql.indexOf('create function public.norm_phone(');
  await db.exec(phoneSql.slice(phoneStart, phoneSql.indexOf('$fn$;', phoneStart)));
  await db.exec(`create index fixture_name_trgm on public.sync_rows using gin
    (public.norm_name(payload->>'name') extensions.gin_trgm_ops)
    where entity='patients' and not _deleted;`);
  // Baseline index documented in 0120/0121 as already present in deployed
  // schema, covers the raw exact patient linkage in current permission helper.
  await db.exec("create index idx_sync_rows_patient_id on public.sync_rows (user_id,entity,((payload->>'patient_id')))");
  const ix = await migration('0139_patient_history_tombstones.sql');
  await db.exec(ix.slice(ix.indexOf('create index'), ix.indexOf('CREATE OR REPLACE FUNCTION')));
  const moneySql = await migration('0132_money_month_compute.sql');
  await db.exec(moneySql.slice(moneySql.indexOf('create or replace function app_private.m_ws'),
    moneySql.indexOf('create or replace function app_private.money_month_core')));
  await db.exec(grantsSql.slice(grantsSql.indexOf('create or replace function app_private.require_finance()'),
    grantsSql.indexOf('-- Fingerprints are a finance read path too.')));
  await db.exec(`create index fixture_dated on public.sync_rows
    (user_id,entity,((payload->>'date') collate "C"),id) where not _deleted;
    create index fixture_income_date on public.sync_rows
    (user_id,((payload->>'incomeDate') collate "C"),id) where entity='records' and not _deleted;`);
  for (const name of ['20261225044824_patient_search_ranked_keyset.sql','20261225070120_thin_patient_directory.sql',
      '20261225051433_patient_exact_view_summary.sql','20261225051515_patient_exact_sections.sql',
      '20261225051500_selective_cache_revision_proof.sql','20261225052850_treasury_single_clinic_summary.sql']) {
    await db.exec(await migration(name));
  }

  const seed = await readFile(new URL('./fixtures/representative_clinic_fixture.sql', import.meta.url), 'utf8');
  await assert.rejects(db.exec(seed), /fixture_refuses_nonempty_or_non_fixture_database/);
  await db.exec("select set_config('clinic.fixture_mode','disposable-pglite',false)");
  const start = performance.now();
  await db.exec(seed);
  const seedMs = +(performance.now() - start).toFixed(3);
  await assert.rejects(db.exec(seed), /fixture_refuses_nonempty_or_non_fixture_database/);
  pass('fixture mode required; refuses repeated seed/nonempty database');
  const counts = (await db.query(`select entity,count(*)::int total,
    count(*) filter(where _deleted)::int deleted from public.sync_rows group by entity order by entity`)).rows;
  assert.equal(counts.find(r=>r.entity==='patients').total,6500);
  assert.ok(counts.find(r=>r.entity==='records').total>65000);
  assert.ok(counts.find(r=>r.entity==='debts').total>2000);
  assert.equal(counts.find(r=>r.entity==='appointments').total,13000);
  assert.equal((await db.query('select count(distinct user_id)::int n from public.sync_rows')).rows[0].n,3);
  metric('seed', {elapsedMs:seedMs, entities:counts, tenants:3, processRssBytes:process.memoryUsage().rss});
  pass('representative 3-tenant counts and historical data');
  await db.exec("set statement_timeout='30s'");

  await auth(owner);
  const d1 = await directory('directory_first_20',null,null,100);
  const d2 = await directory('directory_next_20',d1.at(-1));
  const d3 = await directory('directory_next_20_second',d2.at(-1));
  assert.deepEqual([d1.length,d2.length,d3.length],[20,20,20]);
  assert.equal(new Set([...d1,...d2,...d3].map(r=>r.id)).size,60);
  assert.ok([...d1,...d2,...d3].every(r=>Object.keys(r).length===5 && r.name.startsWith('اختبار')));
  pass('directory hard cap 20 and unique keyset continuation');

  const ranked = await search('arabic_normalized_compound_first','اختبار محمد علي');
  assert.ok(ranked.some(r=>r.id==='syn-p-00001'&&r.bucket===0));
  assert.ok(ranked.every(r=>Object.keys(r).length===6));
  const code = await search('exact_synthetic_file_code','SYN-00001');
  assert.equal(code[0].id,pid);
  let after=null, hits=[];
  for(let i=0;i<3;i++){
    const page=await search('arabic_partial_page_'+(i+1),'إحمد',after);
    const shown=page.slice(0,20);
    hits.push(...shown.map(r=>r.id));
    if(page.length<=20) break;
    after=shown.at(-1);
  }
  assert.equal(hits.length,60);
  assert.equal(new Set(hits).size,60);
  pass('Arabic normalized compound, file code and 60 unique partial results');

  const known=await summary('heavy_patient_exact_summary');
  assert.equal(known.exact_visible_record_count,54);
  assert.equal(known.exact_visible_visit_count,52); // one analysis + payment excluded
  assert.equal(known.financial_is_final,false);
  assert.equal(known.has_unlinked_name_matches,true);
  const gross=10*10025+42*5050+10025;
  const paid=10*10025+42*5050+2725;
  assert.deepEqual(known.known_financial_cents,{gross,paid,remaining:7300});
  assert.deepEqual(Object.keys(known.basic).sort(),['file_code','id','name','phone']);
  pass('known financial cents avoid double-counted installment and exclude ambiguous legacy rows');

  const pages=[]; after=null;
  do {
    const s=await section('heavy_records_page_'+(pages.length+1),'records',after);
    assert.ok(s.rows.length<=20);
    pages.push(s.rows);
    after=s.next;
    if(!s.has_more)break;
    assert.ok(after);
  }while(pages.length<8);
  const rows=pages.flat();
  assert.deepEqual(pages.map(x=>x.length),[20,20,15]);
  assert.equal(new Set(rows.map(x=>x.id)).size,55);
  assert.ok(rows.some(x=>x.deleted===true || x._deleted===true));
  assert.ok(rows.every(x=>x.payload.patient_id===pid));
  const debts=await section('heavy_debts_section','debts');
  assert.equal(debts.rows.length,1);
  const appointments=await section('heavy_appointments_section','appointments');
  assert.equal(appointments.rows.length,2);
  const xrays=await section('heavy_xray_metadata_section','xrays');
  assert.equal(xrays.rows.length,1);
  assert.equal(xrays.rows[0].payload.thumbnail_data,undefined);
  assert.equal(xrays.rows[0].payload.data,undefined);
  pass('heavy profile pages/tombstone, separate debt and appointment and metadata-only X-ray sections');

  const proof=await timed('cache_exact_revision_proof',
    'select * from public.selective_cache_revision_proof($1,$2,$3::jsonb)',
    [owner,'qa-A',JSON.stringify([{entity:'patients',id:pid},{entity:'records',id:'syn-heavy-01'}])]);
  assert.equal(proof.length,2);
  assert.ok(proof.every(r=>r.owner_uid===owner&&r.server_seq>0&&r.payload===undefined));
  pass('exact revision proof contains only owner-scoped metadata');

  await auth(clinical);
  const md=await directory('restricted_clinic_directory_first',null);
  assert.ok(md.every(r=>r.clinic_id==='qa-A'));
  assert.equal((await directory('restricted_other_clinic',null,'qa-B')).length,0);
  assert.equal((await summary('clinical_without_finance')).known_financial_cents,null);
  await assert.rejects(section('denied_debt','debts'),/patient_section_forbidden/);
  await assert.rejects(section('denied_xray','xrays'),/patient_section_forbidden/);
  await assert.rejects(db.query('select * from public.sync_rows'),/permission denied/);
  await auth(finance);
  await assert.rejects(summary('denied_finance_only_summary'),/patient_summary_forbidden/);
  await auth(both);
  assert.deepEqual((await summary('combined_member_summary')).known_financial_cents,{gross,paid,remaining:7300});
  await auth(revoked);
  await assert.rejects(summary('denied_revoked_summary'),/patient_summary_forbidden/);
  // Independent expectation from the generator, not a second financial RPC:
  // 833 odd multiples of 3 in 1..5000 pay 25.25 in December; the heavy patient
  // contributes 42 cash visits at 50.50 and an explicitly linked 27.25 payment.
  const treasury=async (label,month,clinic='qa-A')=>timed(label,
    'select public.treasury_single_clinic_summary($1,$2) as d',[month,clinic],rows=>rows[0].d);
  await auth(finance);
  const december=await treasury('scoped_treasury_december','2026-12');
  const expectedCash=833*2525+42*5050+2725;
  assert.equal(december.clinicCash,expectedCash);
  assert.equal(december.clinicXfer,0);
  assert.equal(december.expCash,0);
  assert.equal(december.expenseScope,'assigned_only');
  assert.deepEqual(december.clinics,{'qa-A':expectedCash});
  const january=await treasury('scoped_treasury_old_month','2024-01');
  const expenses=Array.from({length:240},(_,i)=>i+1).filter(i=>i%2===1 && (i*7)%1000<31).length;
  assert.equal(january.expCash,expenses*1025);
  await assert.rejects(treasury('denied_treasury_other_clinic','2026-12','qa-B'),/clinic_scope_required/);
  await auth(clinical);
  await assert.rejects(treasury('denied_treasury_no_finance','2026-12'),/finance_forbidden/);
  await auth(owner);
  await assert.rejects(treasury('denied_owner_scoped_treasury','2026-12'),/clinic_scope_required/);
  pass('scoped treasury uses exact historical and current-month cents, denies wrong role/clinic');

  await auth(outsider);
  const outside=await summary('identical_registry_id_other_tenant');
  assert.equal(outside.exact_visible_record_count,10);
  assert.equal(outside.known_financial_cents.gross,100250);
  await db.exec('reset role; set role anon');
  await assert.rejects(summary('denied_anon_summary'),/permission denied/);
  pass('live role isolation, raw table denied and duplicate registry IDs across tenants fenced');

  await db.exec('reset role');
  const plan=(await db.query(`explain (analyze,buffers,format json)
    select s.id,s.payload->>'name' from public.sync_rows s
    where s.user_id=$1 and s.entity='patients' and not s._deleted
      and public.norm_name(s.payload->>'name')<>''
    order by public.norm_name(s.payload->>'name') collate "C",s.id collate "C" limit 20`,[owner])).rows[0]['QUERY PLAN'][0];
  assert.ok(JSON.stringify(plan).includes('idx_sync_rows_live_patient_directory_name'));
  metric('directory_inner_index_plan',{executionMs:plan['Execution Time'],actualRows:plan.Plan['Actual Rows'],
    index:'idx_sync_rows_live_patient_directory_name'});
  assert.deepEqual((await db.query(`select entity,count(*)::int total,
    count(*) filter(where _deleted)::int deleted from public.sync_rows group by entity order by entity`)).rows,counts);
  pass('indexed inner directory keyset and read-only acceptance leaves fixture rows unchanged');
  console.log('PASS total '+groups+' representative acceptance groups');
} finally {
  await db.close();
}
