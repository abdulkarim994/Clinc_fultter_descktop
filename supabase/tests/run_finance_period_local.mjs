// Node 22+ with an external, in-memory PostgreSQL runtime.
// npm install --prefix /tmp/clinic-pg @electric-sql/pglite@0.6.4
// node supabase/tests/run_finance_period_local.mjs /tmp/clinic-pg
// No network, credentials, or patient data. Auth and member projection are simulated.
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import fs from 'node:fs'
import assert from 'node:assert/strict'
const { PGlite } = await import(
  pathToFileURL(resolve(process.argv[2], 'node_modules/@electric-sql/pglite/dist/index.js'))
    .href
)
const sql = (file) => fs.readFileSync(new URL('../' + file, import.meta.url), 'utf8')
const migration = '20261226113943_finance_rate_and_period_reads.sql'
// Extract only the required function definitions from the versioned SQL.
function definition(file, name) {
  const source = sql(file)
  const start = source
    .toLowerCase()
    .indexOf('create or replace function app_private.' + name + '(')
  assert.ok(start >= 0, name)
  const body = source.slice(start).match(/^[\s\S]*?\bas\s+(\$\w*\$)[\s\S]*?\1\s*;/i)
  assert.ok(body, name)
  return body[0]
}
const deps = [
  ...[
    'm_next_month',
    'm_ws',
    'm_js',
    'm_n0',
    'm_c',
    'm_exp_amt',
    'm_truthy',
    'm_cash',
    'm_full',
    'm_round',
    'money_month_core_v2',
  ].map((name) => definition('baselines/2026-12-06/money_v2.sql', name)),
  definition('migrations/0138_money_v3_compat.sql', 'm_rate_js'),
  definition('migrations/20261225160000_profit_period_reads.sql', 'money_live_from'),
  ...['require_finance', 'fetch_date_page_keys'].map((name) =>
    definition('migrations/0143_enforce_clinic_member_permissions.sql', name),
  ),
  // Deployed cutoff and year wrappers are prerequisites on both sides.
  `CREATE OR REPLACE FUNCTION app_private.money_close_cutoff_month(p_now timestamp without time zone)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select to_char(date_trunc('month', p_now) -
    case when p_now < date_trunc('month', p_now) + interval '4 days 3 hours'
      then interval '1 month' else interval '0 months' end, 'YYYY-MM');
$function$
;`,
  `CREATE OR REPLACE FUNCTION public.get_money_year(p_year text)
 RETURNS TABLE(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text, closed_at timestamp with time zone, revision integer, pending_reclose boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select * from public.get_money_months(
    array(select p_year||'-'||lpad(i::text,2,'0') from generate_series(1,12) i));
$function$
;`,
]
  .join('\n')
  .replace(
    // Deployed money_v2 rounds each individual expense to cents.
    "app_private.m_c(coalesce(sum(app_private.m_exp_amt(s.payload->'amount')),0))",
    "coalesce(sum(app_private.m_c(app_private.m_exp_amt(s.payload->'amount'))),0)",
  )
const sources = {
  deps,
  before: sql('rollback/' + migration),
  after: sql('migrations/' + migration),
}
let db = new PGlite()
let a = '10000000-0000-0000-0000-000000000001',
  b = '10000000-0000-0000-0000-000000000002'
await db.exec(`
create schema auth; create schema app_private;
create function auth.uid() returns uuid stable language sql as $$select nullif(current_setting('test.actor'),'')::uuid$$;
create function app_private.my_tenant() returns uuid stable language sql as $$select case when current_setting('test.kind')!='revoked' then '${a}'::uuid end$$;
create function app_private.my_clinics() returns text[] stable language sql as $$select case when current_setting('test.kind')='staff' then array['one'] end$$;
create function app_private.can_see_row(text,text,text,jsonb) returns boolean stable language sql as $$select $3='one'$$;
create function public.debt_is_open(jsonb) returns boolean immutable language sql as $$select ($1->>'open')='yes'$$;
create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb not null,clinic_id text,_hlc text,_deleted boolean,_origin text,server_seq bigint,updated_at timestamptz,txid bigint, primary key(user_id,entity,id));
create index sync_delta on sync_rows(user_id,txid,server_seq);
create index sync_date on sync_rows(user_id,entity,((payload->>'date') collate "C"),id) where not _deleted and payload->>'date' is not null;
create table archive_horizon(user_id uuid,max_archived_txid bigint);
create table device_sync_state(user_id uuid,cursor_txid bigint,last_seen_at timestamptz);
insert into device_sync_state values ('${a}',8,now());
create view public.member_sync_rows with(security_barrier=true) as
select user_id,entity,id,case when (select app_private.my_clinics()) is null then coalesce(payload,'{}'::jsonb) else payload-'private' end payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid from public.sync_rows where user_id=(select app_private.my_tenant()) and ((select app_private.my_clinics()) is null or app_private.can_see_row(entity,id,clinic_id,payload));
insert into sync_rows select '${a}',e,i::text,jsonb_build_object('private',true,'name','سلمى','patient_id',i,'date',case when i%10=0 then null when i%3=0 then '2026-12-15' else '2025-05-12' end,'open','yes','debtId',i::text,'prostheticId',i::text,'file_code',i::text),case when i%2=0 then 'two' else 'one' end,'hlc',i=5,'test',row_number() over(),now(),i from unnest(array['settings','employees','patients','records','debts','expenses','appointments','queue_patients','prosthetics','xrays']) e cross join generate_series(1,20) i;
insert into sync_rows select '${b}',entity,id,payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid from sync_rows;
set test.actor='${a}'; set test.kind='owner';
`)
async function read(q) {
  return (await db.query('select ' + q + ' as r')).rows[0].r
}
const exec = async (name) =>
  db.exec(
    'begin; set local check_function_bodies = off;' +
      sources[name].replaceAll('now()', "timestamptz '2026-12-26 12:00:00+00'") +
      'commit;',
  )
try {
  await db.exec(`
 create function app_private.member_has_permission(text) returns boolean stable language sql as $$ select current_setting('test.kind') <> 'revoked' $$;
 create table app_private.money_month_close(tenant_id uuid,month text,clinic_key text,fields jsonb,doctor_pct numeric,closed_at timestamptz,revision int);
 create table app_private.money_close_queue(tenant_id uuid,month text);
 create table app_private.money_month_reopen(tenant_id uuid,month text,status text);
 insert into app_private.money_month_close values ('${a}','2026-01','*','{}',37,now(),4);
 insert into sync_rows(user_id,entity,id,payload,_deleted) values ('${a}','settings','app.config','{"value":{"ratesEnabled":false}}',false),
 ('${a}','records','analysis','{"date":"2025-04-24","incomeDate":"2026-02-05","isAnalysis":true}',false);
 create index dated on sync_rows(user_id,entity,(payload->>'date'),id) where payload->>'date' is not null;
 create index income on sync_rows(user_id,((payload->>'incomeDate') collate "C"),id) where not _deleted and entity='records' and payload->>'incomeDate' is not null;
 `)
  await exec('deps')
  await exec('before')
  const fn = async (q) => (await db.query('select * from ' + q)).rows
  const checks = async () => {
    let out = []
    for (const k of ['owner', 'staff', 'delegated']) {
      await db.exec(`set test.kind='${k}'; set test.actor='${k === 'owner' ? a : b}'`)
      for (const q of [
        "fetch_entity_month('records','2026-12',3)",
        "fetch_entity_range_v2('records','2025-01-01','2027-01-01',null,null,4)",
        "fetch_entity_range_v2('records','2025-01-01','2027-01-01','2025-05-12','11',8,false)",
        "get_money_year('2026')",
        "read_profit_month('2026-01')",
        "fetch_money_analysis_income_month('2026-02')",
        "fetch_money_debt_references(array['1','2'],'{}')",
      ]) {
        out.push(await fn(q))
      }
    }
    await db.exec(`set test.kind='owner'; set test.actor='${a}'`)
    return out
  }
  const old = await checks()
  await exec('after')
  const current = await checks()
  assert.deepEqual(old, current)
  console.log('before/after equal', old.length)
  await db.exec(
    `insert into sync_rows(user_id,entity,id,payload,_deleted) values ('${a}','settings','cfg:s:ratesEnabled','{"value":{"v":true}}',false)`,
  )
  assert.equal(+(await read(`app_private.money_doctor_pct('${a}')`)), 50)
  assert.equal(+(await fn("read_profit_month('2026-01')"))[0].doctor_pct, 37)
  assert.equal(
    (await fn("clinic_period_versions(array['2026-01','2026-02','2026-03'])"))
      .map((x) => x.version_no)
      .join(','),
    '4,-1,0',
  )
  await db.exec(
    `insert into sync_rows(user_id,entity,id,payload,_deleted) values ('${a}','settings','cfg:s:doctorPct','{"value":{"v":0}}',false)`,
  )
  assert.equal(+(await read(`app_private.money_doctor_pct('${a}')`)), 0)
  await db.exec(`update sync_rows set _deleted=true where id='cfg:s:doctorPct'`)
  assert.equal(+(await read(`app_private.money_doctor_pct('${a}')`)), 50)
  await db.exec("set test.kind='revoked'")
  await assert.rejects(fn("get_money_year('2026')"), { code: '42501' })
  assert.equal(
    (await read("fetch_entity_range_v2('records','2026-01-01','2027-01-01')")).error,
    'membership_revoked',
  )
  await db.exec("set test.kind='owner'")
  console.log('rates, frozen months, cross-month income and revoked membership passed')
  await db.exec(
    `insert into sync_rows select '${a}','records','r'||i,jsonb_build_object('date',case when i%100=0 then '2026-12-05' else '2026-01-02' end,'amount',150),'one','hlc',false,'test',200+i,now(),200+i from generate_series(1,90000) i;analyze sync_rows;`,
  )
  // Keep the accounting inputs identical when comparing speed.
  await db.exec(
    `update sync_rows set payload='{"value":{"v":false}}' where id='cfg:s:ratesEnabled'`,
  )
  const expected = new Map()
  for (const mode of ['before', 'after']) {
    await exec(mode)
    for (const q of [
      "get_money_year('2026')",
      "read_profit_month('2026-12')",
      "fetch_entity_range_v2('records','2026-12-01','2027-01-01',null,null,1000)",
      "fetch_entity_month('records','2026-12',1000)",
    ]) {
      const times = []
      let rows
      for (let i = 0; i < 6; i++) {
        const t = performance.now()
        rows = await fn(q)
        if (i > 0) times.push(performance.now() - t)
      }
      if (mode === 'before') expected.set(q, rows)
      else assert.deepEqual(rows, expected.get(q))
      const payload = q.startsWith('fetch_entity_range_v2')
        ? rows[0].fetch_entity_range_v2
        : rows
      console.log(
        mode,
        q,
        times.sort((a, b) => a - b)[2].toFixed(1),
        'ms',
        Buffer.byteLength(JSON.stringify(payload)),
        'JSON bytes',
      )
    }
  }
} catch (e) {
  console.error(e.message?.slice(0, 600), e.where?.slice(0, 500), e.stack?.slice(0, 420))
  process.exitCode = 1
}
await db.close()
