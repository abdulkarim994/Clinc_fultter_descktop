// Disposable PostgreSQL verification. Install @electric-sql/pglite outside the
// application, then set PGLITE_MODULE to its absolute dist/index.js path.
// Does not connect to Supabase or read production patient data.
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';

const modulePath = process.env.PGLITE_MODULE;
const {PGlite} = await import(modulePath
  ? pathToFileURL(path.resolve(modulePath)).href
  : '@electric-sql/pglite');
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const migration = await fs.readFile(path.join(root,
  'supabase/migrations/0139_patient_history_tombstones.sql'), 'utf8');
const rollback = await fs.readFile(path.join(root,
  'supabase/rollback/0139_patient_history_tombstones.sql'), 'utf8');
const replacement = migration.slice(migration.indexOf('CREATE OR REPLACE FUNCTION'),
  migration.indexOf('comment on function'));
const owner = 'aaaaaaaa-0000-4000-8000-000000000001';
const stranger = 'bbbbbbbb-0000-4000-8000-000000000002';
const db = new PGlite();
const evidence = {checks: [], performance: {}};
let assertions = 0;
function check(condition, message) {
  assertions++;
  assert(condition, message);
}
async function identity(clinics = null, tenant = owner, uid = owner) {
  await db.query("select set_config('test.uid',$1,false), " +
    "set_config('test.tenant',$2,false), set_config('test.clinics',$3,false)",
  [uid ?? '', tenant ?? '', clinics == null ? '' : `{${clinics.join(',')}}`]);
}
async function page(key = 'p1', name = 'same name', after = null, limit = 2) {
  return (await db.query('select public.fetch_patient_history_v2($1,$2,$3,$4,$5,$6) as r',
    [key, name, after?.txid ?? null, after?.entity ?? null, after?.id ?? null, limit]))
    .rows[0].r;
}
async function allPages(key = 'p1', name = 'same name', limit = 2) {
  const rows = [];
  let cursor = null;
  for (let n = 0; n < 50; n++) {
    const p = await page(key, name, cursor, limit);
    rows.push(...p.rows);
    if (!p.has_more) return rows;
    check(p.next != null, 'has_more requires cursor');
    check(!cursor || JSON.stringify(cursor) !== JSON.stringify(p.next), 'cursor advances');
    cursor = p.next;
  }
  throw Error('unexpected loop');
}
async function timed(label) {
  await page('p1', 'same name', null, 1000); // Discard cold function planning.
  const durations = [];
  let result;
  for (let n = 0; n < 3; n++) {
    const start = performance.now();
    result = await page('p1', 'same name', null, 1000);
    durations.push(+(performance.now() - start).toFixed(2));
  }
  evidence.performance[label] = {milliseconds: durations,
    median_milliseconds: [...durations].sort((a,b)=>a-b)[1], rows: result.rows.length};
  return result;
}
async function plans() {
  const result = {};
  for (const [label, entity, expression, term] of [
    ['patient_key','records', "nullif(trim(payload->>'patient_id'),'')", 'p1'],
    ['patient_name','records', "nullif(trim(payload->>'patient_name'),'')", 'same name'],
    ['patients_name','patients', "nullif(trim(payload->>'name'),'')", 'same name'],
  ]) {
    result[label] = (await db.query(`explain (analyze,format json) select * from public.sync_rows
      where user_id=$1 and entity=$2 and ${expression}=$3 order by txid,id limit 1001`,
      [owner,entity,term])).rows[0]['QUERY PLAN'];
  }
  return result;
}
try {
  await db.exec(`
    create role authenticated; create role anon;
    create schema auth; create schema app_private;
    create function auth.uid() returns uuid language sql stable as $$
      select nullif(current_setting('test.uid',true),'')::uuid $$;
    create function app_private.my_tenant() returns uuid language sql stable as $$
      select nullif(current_setting('test.tenant',true),'')::uuid $$;
    create function app_private.my_clinics() returns text[] language sql stable as $$
      select nullif(current_setting('test.clinics',true),'')::text[] $$;
    -- Deterministic authorization primitives make hidden/visible ordering testable.
    -- The RPC remains INVOKER under the same tenant/clinic SELECT RLS expression
    -- used by the application. Membership licensing is tested separately.
    create function app_private.can_see_row(text,text,text,jsonb) returns boolean
      language sql stable as $$ select $3 = any(app_private.my_clinics())
        or ($1 = 'patients' and $4->>'shared' = 'true') $$;
    create table public.sync_rows (
      user_id uuid not null, entity text not null, id text not null,
      payload jsonb not null, clinic_id text, _hlc text, _deleted boolean not null,
      _origin text, server_seq bigint, updated_at timestamptz, txid bigint,
      primary key(user_id,entity,id)
    ) partition by hash(user_id);
    do $$ begin for i in 0..63 loop execute format(
      'create table public.sync_rows_p%s partition of public.sync_rows for values with (modulus 64,remainder %s)', i,i);
    end loop; end $$;
    alter table public.sync_rows enable row level security;
    create policy sync_rows_select on public.sync_rows for select to authenticated
      using (user_id = (select app_private.my_tenant()) and
        ((select app_private.my_clinics()) is null
          or app_private.can_see_row(entity,id,clinic_id,payload)));
    grant usage on schema auth,app_private to authenticated;
    grant select on public.sync_rows to authenticated;
    create index idx_sync_rows_patient_id on public.sync_rows
      (user_id,entity,((payload->>'patient_id')));
    create index idx_sync_rows_live_patient_key on public.sync_rows
      (user_id,entity,(nullif(trim(payload->>'patient_id'),'')),txid,id)
      where not _deleted and nullif(trim(payload->>'patient_id'),'') is not null;
    create index idx_sync_rows_live_patient_name on public.sync_rows
      (user_id,entity,(nullif(trim(payload->>'patient_name'),'')),txid,id)
      where not _deleted and nullif(trim(payload->>'patient_name'),'') is not null;
    create index idx_sync_rows_live_patients_name on public.sync_rows
      (user_id,(nullif(trim(payload->>'name'),''))) where entity='patients' and not _deleted;
    insert into public.sync_rows values
      ('${owner}','patients','p1','{"name":"same name"}','A','1:0:x',false,'x',1,now(),2),
      ('${owner}','patients','p-deleted','{"name":"same name"}','A','1:0:x',true,'x',1,now(),2),
      ('${owner}','records','a-live','{"patient_id":"p1","patient_name":"same name"}','A','1:0:x',false,'x',1,now(),2),
      ('${owner}','records','b-deleted','{"patient_id":"p1","patient_name":"same name"}','A','1:0:x',true,'x',1,now(),2),
      ('${owner}','debts','c-deleted','{"patient_name":"same name"}','A','1:0:x',true,'x',1,now(),2),
      ('${owner}','appointments','d-space-key','{"patient_id":" p1 ","patient_name":"other name"}','A','1:0:x',true,'x',1,now(),2),
      ('${owner}','xrays','e-space-name','{"patient_name":" same name "}','A','1:0:x',true,'x',1,now(),2),
      ('${owner}','prosthetics','hidden','{"patient_id":"p1","patient_name":"same name"}','B','1:0:x',true,'x',1,now(),1),
      ('${stranger}','records','foreign','{"patient_id":"p1","patient_name":"same name"}','A','1:0:x',true,'x',1,now(),1);
    insert into public.sync_rows
      select '${owner}', 'records', 'noise-'||g,
        jsonb_build_object('patient_id','unrelated-'||(g%5000),
          'patient_name','unrelated name '||(g%5000),'notes',repeat('x',100)),
        'B','1:0:x',g%5=0,'x',g,now(),g
      from generate_series(1,116000) g;
    analyze public.sync_rows;
  `);
  await identity();
  await db.exec(rollback);
  await db.exec('set role authenticated');
  const old = await timed('previous_live_only');
  check(!old.rows.some(r => r._deleted), 'baseline reproduces missing tombstones');
  await db.exec('reset role');
  await db.exec(replacement);
  await db.exec('set role authenticated');
  await timed('tombstones_without_new_indexes');
  await db.exec('reset role');
  evidence.performance.plans_before_full_indexes = await plans();
  const started = performance.now();
  await db.exec(migration);
  evidence.performance.index_ddl_milliseconds = +(performance.now() - started).toFixed(2);
  await db.exec('analyze public.sync_rows; set role authenticated');
  const candidate = await timed('tombstones_with_full_indexes');
  for (const limit of [1, 2, 3, 1000]) {
    const all = await allPages('p1', 'same name', limit);
    check(all.length === 8, `all eight owner matches, limit ${limit}`);
    check(new Set(all.map(r=>r.entity+':'+r.id)).size === 8, 'no duplicates');
    check(all.filter(r=>r._deleted).length === 6, 'all tombstones returned');
    check(!all.some(r=>r.id==='foreign'), 'foreign tenant excluded');
    check(JSON.stringify(all.map(r=>r.id)) === JSON.stringify(candidate.rows.map(r=>r.id)),
      'keyset pagination preserves deterministic ordering including tied txids');
  }
  evidence.checks.push('owner pagination 1/2/3/1000, tombstones, dedup, equal-txid ordering, trim compatibility');
  await identity(['A']);
  for (const limit of [1, 2, 1000]) {
    const all = await allPages('p1','same name',limit);
    check(all.length === 7, 'visible rows are not starved by first hidden match');
    check(!all.some(r=>['foreign','hidden'].includes(r.id)), 'RLS clinic/tenant boundaries');
    check(all.some(r=>r.id==='b-deleted'), 'member sees own clinic tombstone');
  }
  evidence.checks.push('member filter before LIMIT with hidden earlier txid; RLS tenant/clinic exclusion');
  const named = await allPages('', 'same name', 2);
  check(named.length === 6, 'name-only history includes deleted matches');
  const empty = await page('', '', null, 2);
  check(empty.rows.length === 0 && !empty.has_more && empty.next === null, 'valid empty response');
  await identity(['A'], null);
  check((await page()).error === 'membership_revoked', 'revoked membership explicit');
  await identity(null, owner, null);
  await assert.rejects(() => page(), /not authenticated/);
  assertions++;
  evidence.checks.push('name-only, empty input, revoked membership, unauthenticated rejection');
  await identity();
  await db.exec('reset role');
  const indexPlans = await plans();
  for (const label of Object.keys(indexPlans)) {
    check(JSON.stringify(indexPlans[label]).includes('Index'), `${label} uses an index`);
  }
  evidence.performance.plans = indexPlans;
  const partitionCounts = (await db.query(`select c.relname,
    (select count(*)::int from pg_inherits h where h.inhparent=c.oid) as children,
    i.indisvalid from pg_class c join pg_index i on i.indexrelid=c.oid
    where c.relname like 'idx_sync_rows_history_%' order by c.relname`)).rows;
  check(partitionCounts.length === 3 && partitionCounts.every(x=>x.children===64&&x.indisvalid),
    'all three parent indexes have 64 attached valid children');
  evidence.performance.index_partitions = partitionCounts;
  check((await db.query("select has_function_privilege('anon','public.fetch_patient_history_v2(text,text,bigint,text,text,integer)','EXECUTE') as allowed")).rows[0].allowed === false,
    'anon execute remains revoked');
  check((await db.query("select prosecdef from pg_proc where oid='public.fetch_patient_history_v2(text,text,bigint,text,text,integer)'::regprocedure")).rows[0].prosecdef === false,
    'function remains SECURITY INVOKER');
  await db.exec(rollback);
  await db.exec('set role authenticated');
  check(!(await page('p1','same name',null,1000)).rows.some(r=>r._deleted), 'rollback restores baseline');
  evidence.checks.push('index plans, 3 × 64 valid attached indexes, no anon EXECUTE, INVOKER, tested rollback');
  evidence.assertions = assertions;
  evidence.runtime = 'PGlite disposable PostgreSQL; synthetic 116009 rows / 64 hash partitions';
  console.log(JSON.stringify(evidence, null, 2));
} finally {
  await db.close();
}
