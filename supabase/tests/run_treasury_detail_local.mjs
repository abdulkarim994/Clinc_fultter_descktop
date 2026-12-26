// node supabase/tests/run_treasury_detail_local.mjs /tmp/clinic-pg
// Local PGlite only, simulated auth, no external requests.
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import fs from 'node:fs'
import assert from 'node:assert/strict'
const { PGlite } = await import(pathToFileURL(resolve(process.argv[2],
  'node_modules/@electric-sql/pglite/dist/index.js')).href)
const db = new PGlite()
const migration = '20261226214425_treasury_detail_page.sql'
const src = folder => fs.readFileSync(new URL('../'+folder+'/'+migration,import.meta.url),'utf8')
const owner='11111111-1111-1111-1111-111111111111'
await db.exec(`
create schema app_private;
create schema auth;
create role authenticated;
create role anon;
create function auth.uid() returns uuid language sql as $$select current_setting('app.uid',true)::uuid$$;
create function app_private.my_tenant() returns uuid language sql as $$select '${owner}'::uuid$$;
create function app_private.my_clinics() returns text[] language sql as $$select null::text[]$$;
create function app_private.require_finance() returns void language sql as $$select 1$$;
create table public.sync_rows(user_id uuid not null default '${owner}',entity text not null,id text not null,
  payload jsonb not null,_deleted boolean default false,primary key(user_id,entity,id));
create index on sync_rows(user_id,entity,substr(payload->>'date',1,7),id);
create index on sync_rows(user_id,substr(payload->>'incomeDate',1,7)) where entity='records';
create index on sync_rows(user_id,(payload->>'prostheticId'),id) where entity='debts';
insert into sync_rows(entity,id,payload)
select 'records','old'||i,'{"date":"2021-09-01","clinic":"A"}'
from generate_series(1,50000) i;
insert into sync_rows(entity,id,payload)
select 'records','r'||i,jsonb_build_object('date','2026-11-07','clinic','A','amount',i,'medical','private')
from generate_series(1,402) i;
insert into sync_rows(entity,id,payload) values
('records','foreignClinic','{"date":"2026-11-07","clinic":"B"}'),
('debts','d','{"date":"2025-06-01","type":"prosthetic","prostheticId":"p","installments":[{"amount":5,"notes":"private"}]}'),
('prosthetics','p','{"date":"2025-06-01","labName":"lab"}'),
('prosthetics','p2','{"date":"2026-11-01","clinic":"A"}'),
('debts','d2','{"date":"2026-11-01","type":"prosthetic","prostheticId":"p2"}'),
('records','pay','{"date":"2026-11-01","clinic":"A","debtId":"d","isDebtPayment":true,"amount":5}'),
('records','a1','{"date":"2026-10-01","incomeDate":"2026-11-02","isAnalysis":true}'),
('records','a2','{"date":"2026-11-01","isAnalysis":"1"}'),
('records','a3','{"date":"2026-11-01","incomeDate":"2026-12-01","isAnalysis":1}'),
('expenses','e','{"date":"2026-11-01","amount":10}');
insert into sync_rows(entity,id,payload,_deleted) values('records','deleted','{"date":"2026-11-01","clinic":"A"}',true);
insert into sync_rows(user_id,entity,id,payload) values('22222222-2222-2222-2222-222222222222','records','other','{"date":"2026-11-01","clinic":"A"}');
analyze sync_rows;
`)
await db.exec(src('migrations'))
await db.exec(src('migrations'))
const read=async(section,after)=> (await db.query(
  'select public.treasury_detail_page($1,$2,$3,$4,200) result',
  ['2026-11',section,after?.entity??null,after?.id??null])).rows[0].result
await db.exec('set role anon')
await assert.rejects(read('exp'),/permission denied/)
await db.exec("set role authenticated;set app.uid='22222222-2222-2222-2222-222222222222'")
await assert.rejects(read('exp'),/treasury_owner_scope_required/)
await db.exec("set app.uid='"+owner+"'")
await assert.rejects(read('c:'),/invalid_treasury_scope/)
const start=performance.now()
const first=await read('c:A')
const second=await read('c:A',first.rows.at(-1))
const last=await read('c:A',second.rows.at(-1))
assert.deepEqual([first,second,last].map(p=>p.rows.length),[200,200,4])
const all=[first,second,last].flatMap(p=>p.rows)
assert.equal(new Set(all.map(r=>r.id)).size,404)
assert.ok(!JSON.stringify(first).includes('private'))
assert.equal(first.origins.find(r=>r.id==='p').labName,'lab')
assert.deepEqual(first.debts.map(r=>r.id),['d','d2'])
assert.deepEqual((await read('anal')).rows.map(r=>r.id),['a1','a2'])
assert.deepEqual((await read('exp')).rows.map(r=>r.id),['e'])
console.log('5 local reads, ms',Math.round(performance.now()-start),'first page JSON bytes',Buffer.byteLength(JSON.stringify(first)))
const plan=await db.query(`explain (analyze,buffers,format json)
select public.treasury_detail_page('2026-11','c:A')`)
console.log('First page EXPLAIN ANALYZE, local PostgreSQL ms',
  plan.rows[0]['QUERY PLAN'][0]['Execution Time'])
await db.exec('reset role')
await db.exec(src('rollback'))
await db.close()
