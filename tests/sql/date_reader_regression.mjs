// Offline PostgreSQL regression checks. Never connects to Supabase.
// Usage: node tests/sql/date_reader_regression.mjs <PGlite module path>
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { fileURLToPath, pathToFileURL } from 'node:url';
import path from 'node:path';

const runtime = process.argv[2];
assert(runtime, 'Pass the path to the installed @electric-sql/pglite module.');
const { PGlite } = await import(pathToFileURL(path.resolve(runtime)).href);
const db = new PGlite();
const root = fileURLToPath(new URL('../../', import.meta.url));
const source = async (file) => readFile(path.join(root, file), 'utf8');
const owner = 'aaaaaaaa-0000-4000-8000-000000000001';
const memberA = 'aaaaaaaa-0000-4000-8000-000000000002';
const memberB = 'aaaaaaaa-0000-4000-8000-000000000003';
const emptyMember = 'aaaaaaaa-0000-4000-8000-000000000004';
const revoked = 'aaaaaaaa-0000-4000-8000-000000000005';
const stranger = 'aaaaaaaa-0000-4000-8000-000000000009';
let assertions = 0;

function functionDefinition(sql, name) {
  const match = sql.match(new RegExp(
    `create or replace function app_private\\.${name}\\([\\s\\S]*?as \\$fn\\$[\\s\\S]*?\\$fn\\$;`, 'i'));
  assert(match, `Missing source function ${name}`);
  return match[0];
}

const contexts = [
  { name: 'owner', role: 'authenticated', uid: owner },
  { name: 'clinic A', role: 'authenticated', uid: memberA },
  { name: 'clinic B', role: 'authenticated', uid: memberB },
  { name: 'no clinics', role: 'authenticated', uid: emptyMember },
  { name: 'revoked', role: 'authenticated', uid: revoked },
  { name: 'foreign tenant', role: 'authenticated', uid: stranger },
  { name: 'no session', role: 'authenticated', uid: null },
  { name: 'service role member', role: 'service_role', uid: memberA },
];

const cases = [];
function rpc(name, args) {
  const marks = args.map((_, i) => `$${i + 1}`).join(',');
  return { sql: name === 'fetch_entity_range_v2'
    ? `SELECT public.${name}(${marks}) AS result`
    : `SELECT to_jsonb(r) AS result FROM public.${name}(${marks}) r`, args };
}
function add(name, fn, args, check) { cases.push({ name, ...rpc(fn, args), check }); }
const ids = (rows) => rows.map((row) => row.result.id);
const recordRange = ['records', '2026-01-01', '2026-02-01'];
add('month live rows', 'fetch_entity_month', ['records', '2026-01', 5000], (rows, c) => {
  if (c.name === 'owner') {
    assert.deepEqual(ids(rows), ['r10', 'r01', 'r02', 'link-shared', 'r04', 'r05', 'r11']); assertions++;
  }
  if (c.name === 'clinic A') {
    assert.deepEqual(ids(rows), ['r10', 'r01', 'link-shared', 'r04', 'r11']); assertions++;
  }
});
for (const month of [null, '', '%', '2026_01', '0000-01', '9999-12', '2026-13']) {
  add(`month prefix ${JSON.stringify(month)}`, 'fetch_entity_month', ['records', month, null]);
}
for (const lim of [0, -1, 1, 3]) {
  add(`month limit ${lim}`, 'fetch_entity_month', ['records', '2026-01', lim]);
}
add('month patients shared access', 'fetch_entity_month', ['patients', '2026-01', 100], (rows, c) => {
  if (c.name === 'clinic A') { assert.deepEqual(ids(rows), ['pA', 'pShared']); assertions++; }
  if (c.name === 'no clinics') { assert.deepEqual(ids(rows), []); assertions++; }
});
add('month settings exceptions', 'fetch_entity_month', ['settings', '2026-01', 100], (rows, c) => {
  if (c.name === 'clinic A') {
    assert.deepEqual(ids(rows), ['app.config', 'cfg:x', 'other:A', 'staff:A', 'stafflock:B']); assertions++;
  }
  if (c.name === 'no clinics') { assert.deepEqual(ids(rows), ['app.config', 'cfg:x']); assertions++; }
});
add('month any entity', 'fetch_entity_month', ['xrays', '2026-01', 100]);
add('month NULL entity', 'fetch_entity_month', [null, '2026-01', 100]);
add('SQL-looking entity is a value', 'fetch_entity_month', ["records' OR true --", '%', 5]);
add('legacy inclusive range', 'fetch_entity_range', [...recordRange, null, null, 100], (rows, c) => {
  if (c.name === 'owner') { assert(ids(rows).includes('r03')); assert(ids(rows).includes('r06')); assertions += 2; }
});
add('legacy ignores after id without after date', 'fetch_entity_range', [...recordRange, null, 'zzzz', 100]);
add('legacy cursor date and id', 'fetch_entity_range', [...recordRange, '2026-01-01', 'r01', 100]);
add('legacy NULL bounds', 'fetch_entity_range', ['records', null, null, null, null, null]);
add('legacy invalid entity', 'fetch_entity_range', ['patients', null, null, null, null, 100]);
for (const lim of [0, -1, 1, 3]) add(`legacy limit ${lim}`, 'fetch_entity_range', [...recordRange, null, null, lim]);
for (const include of [true, false, null]) {
  add(`v2 tombstones ${include}`, 'fetch_entity_range_v2', [...recordRange, null, null, 100, include], (rows, c) => {
    if (c.name === 'owner') {
      const result = rows[0].result;
      assert.equal(result.rows.some((r) => r.id === 'r03'), include !== false);
      assert.equal(result.rows.some((r) => r.id === 'r06'), false);
      assert.equal(result.next, null); assert.equal(result.has_more, false); assertions += 4;
    }
  });
}
add('v2 first page', 'fetch_entity_range_v2', [...recordRange, null, null, 2, true], (rows, c) => {
  if (c.name === 'owner') {
    assert.deepEqual(rows[0].result.next, { date: '2026-01-01', id: 'r02' });
    assert.equal(rows[0].result.has_more, true); assertions += 2;
  }
});
add('v2 second page', 'fetch_entity_range_v2', [...recordRange, '2026-01-01', 'r02', 2, true]);
add('v2 NULL cursor id', 'fetch_entity_range_v2', [...recordRange, '2026-01-01', null, 3, true]);
add('v2 NULL bounds', 'fetch_entity_range_v2', ['records', null, null, null, null, null, true]);
add('v2 invalid entity', 'fetch_entity_range_v2', ['patients', null, null, null, null, 2, true]);
add('v2 NULL entity', 'fetch_entity_range_v2', [null, null, null, null, null, 2, true]);
for (const lim of [0, -1, 1, 3]) add(`v2 limit ${lim}`, 'fetch_entity_range_v2', [...recordRange, null, null, lim, true]);
for (const entity of ['prosthetics', 'expenses', 'debts', 'appointments']) {
  add(`v2 entity ${entity}`, 'fetch_entity_range_v2', [entity, ...recordRange.slice(1), null, null, 2, true]);
}
add('month omitted default limit', 'fetch_entity_month', ['records', '2026-01']);
add('legacy omitted cursor and limit', 'fetch_entity_range', recordRange);
add('v2 omitted cursor and limits', 'fetch_entity_range_v2', recordRange);
cases.push({
  name: 'legacy range hard cap', args: [],
  sql: "SELECT count(*)::integer AS result FROM public.fetch_entity_range('records','2027-01-01','2027-01-31',NULL,NULL,99999)",
  check(rows, c) { if (c.name === 'owner') { assert.equal(rows[0].result, 2000); assertions++; } },
});
cases.push({
  name: 'v2 hard cap and continuation', args: [],
  sql: "SELECT jsonb_array_length(r->'rows') AS count,(r->>'has_more')::boolean AS more FROM (SELECT public.fetch_entity_range_v2('records','2027-01-01','2027-02-01',NULL,NULL,99999) AS r) t",
  check(rows, c) { if (c.name === 'owner') { assert.deepEqual(rows, [{ count: 2000, more: true }]); assertions++; } },
});

async function asContext(context, callback) {
  await db.exec('BEGIN');
  try {
    await db.exec(`SET LOCAL ROLE ${context.role}`);
    await db.query("SELECT set_config('request.jwt.claim.sub',$1,true)", [context.uid ?? '']);
    return await callback();
  } finally { await db.exec('ROLLBACK'); }
}
async function evaluate(context, test) {
  return asContext(context, async () => {
    try { return { rows: (await db.query(test.sql, test.args)).rows }; }
    catch (error) { return { error: error.code, message: error.message }; }
  });
}
async function snapshot() {
  const result = new Map();
  for (const context of contexts) {
    for (const test of cases) {
      const value = await evaluate(context, test);
      const expectedError = test.name === 'month limit -1' ? '2201W'
        : context.name === 'no session' && test.sql.includes('fetch_entity_range_v2') ? '28000'
        : undefined;
      assert.equal(value.error, expectedError, `${context.name}: ${test.name}`); assertions++;
      if (value.rows) test.check?.(value.rows, context);
      if (test.name === 'month limit -1') { assert.equal(value.error, '2201W'); assertions++; }
      if (context.name === 'no session' && test.sql.includes('fetch_entity_range_v2')) {
        assert.equal(value.error, '28000'); assertions++;
      }
      if (context.name === 'revoked' && test.sql.startsWith('SELECT public.fetch_entity_range_v2')) {
        assert.deepEqual(value.rows[0].result, { error: 'membership_revoked', rows: [], has_more: false, next: null }); assertions++;
      }
      if (context.name === 'foreign tenant' && value.rows && test.sql.startsWith('SELECT to_jsonb')) {
        assert(value.rows.every((r) => r.result.user_id === stranger)); assertions++;
      }
      result.set(`${context.name}: ${test.name}`, value);
    }
  }
  return result;
}

try {
  await db.exec(`
    CREATE ROLE authenticated NOLOGIN;
    CREATE ROLE anon NOLOGIN;
    CREATE ROLE service_role NOLOGIN BYPASSRLS;
    CREATE SCHEMA auth; CREATE SCHEMA app_private; CREATE SCHEMA extensions;
    CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
      SELECT nullif(current_setting('request.jwt.claim.sub', true),'')::uuid
    $$;
    CREATE TABLE app_private.tenant_members(user_id uuid PRIMARY KEY,tenant_id uuid,role text,active boolean,revoked_at timestamptz);
    CREATE TABLE app_private.member_clinics(user_id uuid,clinic_id text);
    CREATE TABLE app_private.isolation_config(tenant_id uuid PRIMARY KEY,enforce boolean);
    CREATE TABLE public.sync_rows(
      user_id uuid NOT NULL,entity text NOT NULL,id text NOT NULL,payload jsonb NOT NULL,
      clinic_id text,_hlc text NOT NULL DEFAULT '1:0:test',_deleted boolean NOT NULL DEFAULT false,
      _origin text,server_seq bigint NOT NULL DEFAULT 1,updated_at timestamptz NOT NULL DEFAULT '2026-01-01T00:00:00Z',
      txid bigint NOT NULL DEFAULT 1,PRIMARY KEY(user_id,entity,id));
    CREATE INDEX date_keys ON public.sync_rows(user_id,entity,(payload->>'date'),id) WHERE payload->>'date' IS NOT NULL;
    ALTER TABLE public.sync_rows ENABLE ROW LEVEL SECURITY;
    GRANT USAGE ON SCHEMA public,auth,app_private TO authenticated,service_role,anon;
    GRANT SELECT ON public.sync_rows TO authenticated,service_role;
  `);
  const helpers = await source('supabase/migrations/0120_isolation_membership.sql');
  for (const name of ['my_tenant', 'my_clinics', 'can_see_row']) await db.exec(functionDefinition(helpers, name));
  const policy = (await source('supabase/migrations/0122_isolation_rls.sql'))
    .match(/create policy sync_rows_select[\s\S]*?\n  \);/i);
  assert(policy, 'Missing actual SELECT policy');
  await db.exec(policy[0]);
  for (const [uid, role, active] of [[memberA,'clinic',true],[memberB,'clinic',true],[emptyMember,'clinic',true],[revoked,'clinic',false]]) {
    await db.query('INSERT INTO app_private.tenant_members VALUES($1,$2,$3,$4,NULL)', [uid,owner,role,active]);
  }
  await db.query('INSERT INTO app_private.member_clinics VALUES($1,$2),($3,$4)', [memberA,'A',memberB,'B']);
  const rows = [
    ['records','r00','A','2025-12-31'], ['records','r01','A','2026-01-01'],
    ['records','r02','B','2026-01-01'], ['records','r03','A','2026-01-02',true,{patient_id:'pDeletedLinked'}],
    ['records','r04','A','2026-01-03'], ['records','r05',null,'2026-01-04'],
    ['records','r06','A','2026-02-01'], ['records','r07','A',''], ['records','r08','A',null],
    ['records','r09','A','2026_01'], ['records','r10','A','2026-01'], ['records','r11','A','2026-01junk'],
    ['records','r12','A','0000-01-01'], ['records','r13','A','9999-12-31'],
    ['records','link-shared','A','2026-01-02',false,{patient_id:'pShared'}],
    ['patients','pA','A','2026-01-01'], ['patients','pB','B','2026-01-01'],
    ['patients','pShared','B','2026-01-01'], ['patients','pDeletedLinked','B','2026-01-01'],
    ['patients','pNull',null,'2026-01-01'], ['xrays','xA','A','2026-01-01'],
    ['settings','app.config',null,'2026-01-01'], ['settings','cfg:x',null,'2026-01-01'],
    ['settings','staff:A',null,'2026-01-01',false,{value:{clinics:['A']}}],
    ['settings','staff:B','A','2026-01-01',false,{value:{clinics:['B']}}],
    ['settings','stafflock:B','B','2026-01-01',false,{value:{clinics:['A']}}],
    ['settings','other:A','A','2026-01-01'], ['settings','other:B','B','2026-01-01'],
    ...['prosthetics','expenses','debts','appointments'].map((e) => [e,`${e}:A`,'A','2026-01-01']),
  ];
  for (const [entity,id,clinic,date,deleted=false,extra={}] of rows) {
    await db.query('INSERT INTO public.sync_rows(user_id,entity,id,clinic_id,payload,_deleted) VALUES($1,$2,$3,$4,$5,$6)',
      [owner,entity,id,clinic,JSON.stringify({...extra,date}),deleted]);
  }
  await db.query("INSERT INTO public.sync_rows(user_id,entity,id,clinic_id,payload) VALUES($1,'records','r01','A','{\"date\":\"2026-01-01\"}')",[stranger]);
  await db.query("INSERT INTO public.sync_rows(user_id,entity,id,clinic_id,payload) SELECT $1,'records','bulk:'||lpad(i::text,5,'0'),'A','{\"date\":\"2027-01-15\"}'::jsonb FROM generate_series(1,2005) i",[owner]);
  await db.exec(await source('supabase/rollback/0137_indexed_date_readers.sql'));
  for (const fn of ['fetch_entity_month(text,text,integer)','fetch_entity_range(text,text,text,text,text,integer)','fetch_entity_range_v2(text,text,text,text,text,integer,boolean)']) {
    await db.exec(`REVOKE ALL ON FUNCTION public.${fn} FROM PUBLIC,anon; GRANT EXECUTE ON FUNCTION public.${fn} TO authenticated,service_role;`);
  }
  const before = await snapshot();
  await db.exec(await source('supabase/migrations/0136_date_page_keys.sql'));
  await db.exec(await source('supabase/migrations/0137_indexed_date_readers.sql'));
  const after = await snapshot();
  for (const [name, value] of before) { assert.deepEqual(after.get(name),value,name); assertions++; }

  // Direct helper calls cannot use false to escape clinic restrictions.
  const helperSql = "SELECT row_id FROM app_private.fetch_date_page_keys('records','2026-01','2026-02',NULL,NULL,100,true,false,NULL,false,true,false)";
  const memberKeys = await asContext(contexts[1], () => db.query(helperSql));
  assert(memberKeys.rows.every((r) => !['r02','r05'].includes(r.row_id))); assertions++;
  assert(memberKeys.rows.some((r) => r.row_id === 'r03')); assertions++;
  const serviceKeys = await asContext(contexts[7], () => db.query(helperSql));
  assert(serviceKeys.rows.some((r) => r.row_id === 'r02')); assertions++;
  const anonResult = await evaluate({name:'anon',role:'anon',uid:null},rpc('fetch_entity_month',['records','2026-01',5]));
  assert.equal(anonResult.error,'42501'); assertions++;
  const attrs = (await db.query("SELECT p.proname,p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname IN ('fetch_entity_month','fetch_entity_range','fetch_entity_range_v2')")).rows;
  assert.equal(attrs.length,3); assert(attrs.every((r) => !r.prosecdef)); assertions += 2;

  // Prove that the final row read still honors a stricter RLS policy even when
  // the key helper's existing visibility rule permits a key.
  await db.exec('BEGIN');
  try {
    await db.exec('DROP POLICY sync_rows_select ON public.sync_rows');
    await db.exec(policy[0].replace('user_id = (select', "id <> 'r01' AND user_id = (select"));
    await db.exec('SET LOCAL ROLE authenticated');
    await db.query("SELECT set_config('request.jwt.claim.sub',$1,true)", [owner]);
    const keys = (await db.query(helperSql)).rows;
    assert(keys.some((r) => r.row_id === 'r01')); assertions++;
    const visible = (await db.query("SELECT id FROM public.fetch_entity_month('records','2026-01',100)")).rows;
    assert(!visible.some((r) => r.id === 'r01')); assertions++;
  } finally { await db.exec('ROLLBACK'); }

  // Check the direct-call security assertion is meaningful: a deliberately
  // weakened role check must be caught, entirely inside this disposable DB.
  const helper = await source('supabase/migrations/0136_date_page_keys.sql');
  const weak = helper.replace("OR current_setting('role', true) IS DISTINCT FROM 'service_role'", 'OR false');
  assert.notEqual(weak, helper);
  await db.exec(weak);
  const leaked = await asContext(contexts[1], () => db.query(helperSql));
  assert.throws(() => assert(leaked.rows.every((r) => !['r02','r05'].includes(r.row_id)))); assertions++;
  await db.exec(helper);
  console.log(`PASS: ${cases.length * contexts.length} before/after RPC cases; ${assertions} assertions; synthetic local PostgreSQL only.`);
} finally { await db.close(); }
