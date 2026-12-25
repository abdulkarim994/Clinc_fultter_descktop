// Synthetic representative QA; never connects to Supabase or a URL.
// Usage: node supabase/tests/run_scoped_search_rank_benchmark.mjs --fixture-only <PGlite npm prefix>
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
  await db.exec(`create index fixture_phone_trgm on public.sync_rows using gin
    (public.norm_phone(payload->>'phone') extensions.gin_trgm_ops)
    where entity='patients' and not _deleted;
    create index fixture_file_prefix on public.sync_rows
    (user_id,(upper(btrim(coalesce(payload->>'file_code',''))) collate "C"))
    where entity='patients' and not _deleted;`);
  await db.exec(await migration('20261225080000_patient_search_scoped_v3.sql'));
  const baseline = await migration('20261225080000_patient_search_scoped_v3.sql');
  const begin = baseline.indexOf('CREATE OR REPLACE FUNCTION public.search_patients_scoped_v3');
  const end = baseline.indexOf('notify pgrst',begin);
  await db.exec(baseline.slice(begin,end).replaceAll('search_patients_scoped_v3','search_patients_scoped_v3_before'));
  await db.exec(await migration('20261225122500_patient_scoped_search_single_rank.sql'));
  // One additional exact cross-clinic link to existing registry ID, not same-name inference.
  await db.exec(`insert into public.sync_rows(user_id,entity,id,payload,clinic_id,txid)
    values('${owner}','records','syn-shared-proof',
      '{"patient_id":"syn-p-00002","patient_name":"different old name"}','qa-A',9999);
    analyze public.sync_rows;`);



  const query = async (fn,q,clinic,allowed,after=null,limit=21) => {
    const start=performance.now();
    const rows=(await db.query('select * from public.'+fn+'($1,$2,$3,$4,$5,$6,$7)',
      [q,after?.bucket??null,after?.sort_key??null,after?.id??null,limit,clinic,allowed])).rows;
    return {rows,ms:performance.now()-start};
  };
  const old='search_patients_scoped_v3_before', next='search_patients_scoped_v3';
  const median=a=>[...a].sort((x,y)=>x-y)[Math.floor(a.length/2)];
  const cases=[
    [owner,'owner_compound','اختبار محمد علي',null,null],
    [owner,'owner_reversed','علي محمد اختبار',null,null],
    [owner,'owner_typo','اختبار محمذ علي',null,null],
    [owner,'owner_partial','إحمد',null,null],
    [owner,'owner_file','SYN-00002',null,null],
    [clinical,'clinical_compound','اختبار محمد علي','qa-A',['qa-A']],
    [clinical,'clinical_linked','SYN-00002','qa-A',['qa-A']],
    [clinical,'clinical_forbidden','اختبار محمد علي','qa-B',['qa-B']],
    [both,'combined_partial','إحمد','qa-A',['qa-A']],
    [revoked,'revoked','إحمد',null,null],
    [outsider,'other_tenant','SYN-00002',null,null],
    [owner,'literal_wildcard','%%',null,null],
  ];
  // Optional local-only selection for independently resuming a slow run.
  const requested = process.env.SCOPED_SEARCH_BENCH_CASES?.split(',');
  for(const [uid,label,q,clinic,allowed] of cases){
    if(requested && !requested.includes(label)) continue;
    await auth(uid);
    const timings={before:[],after:[]};let a,b;
    for(let i=0;i<3;i++){
      if(i%2===0){a=await query(old,q,clinic,allowed);b=await query(next,q,clinic,allowed);}
      else{b=await query(next,q,clinic,allowed);a=await query(old,q,clinic,allowed);}
      assert.deepEqual(b.rows,a.rows,label+' exact wire order');
      timings.before.push(a.ms);timings.after.push(b.ms);
    }
    if(label==='clinical_linked') assert.equal(a.rows[0].id,'syn-p-00002');
    if(label==='clinical_linked') assert.equal(a.rows[0].clinic_id,'qa-A');
    if(label==='clinical_forbidden'||label==='revoked')assert.equal(a.rows.length,0);
    const seen=new Set();
    let cursor=null;
    for(let i=0;i<3;i++){
      a=await query(old,q,clinic,allowed,cursor);
      b=await query(next,q,clinic,allowed,cursor);
      assert.deepEqual(b.rows,a.rows,label+' page '+i);
      const visible=b.rows.slice(0,20);
      for(const r of visible){assert.ok(!seen.has(r.id));seen.add(r.id);}
      if(b.rows.length<=20)break;
      cursor=visible.at(-1);
    }
    metric(label,{beforeMs:+median(timings.before).toFixed(3),afterMs:+median(timings.after).toFixed(3),
      beforeSamples:timings.before.map(x=>+x.toFixed(3)),afterSamples:timings.after.map(x=>+x.toFixed(3)),
      comparedVisible:seen.size,wireEqual:true});
  }
  if(process.env.SCOPED_SEARCH_BENCH_EXHAUSTIVE!=='0') {
    await auth(clinical);
    const seen=new Set();let cursor=null;let pages=0;
    for(;;){
      const a=await query(old,'علي محمد اختبار','qa-A',['qa-A'],cursor,50);
      const b=await query(next,'علي محمد اختبار','qa-A',['qa-A'],cursor,50);
      assert.deepEqual(b.rows,a.rows,'exhaustive page '+pages);
      for(const r of b.rows){assert.ok(!seen.has(r.id));seen.add(r.id);}
      pages++;
      if(b.rows.length<50)break;
      cursor=b.rows.at(-1);
      assert.ok(pages<=101,'nonadvancing cursor');
    }
    pass('exhaustive scoped compound keyset '+seen.size+' unique results, '+pages+' pages');
  }
  await db.exec('reset role');
  await db.exec(await readFile(new URL('../rollback/20261225122500_patient_scoped_search_single_rank.sql',import.meta.url),'utf8'));
  await auth(owner);
  assert.deepEqual((await query(next,'اختبار محمد علي',null,null)).rows,
      (await query(old,'اختبار محمد علي',null,null)).rows,'rollback original');
  pass('rollback restores v3');
} finally { await db.close(); }
