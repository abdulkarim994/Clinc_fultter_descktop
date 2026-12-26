// Local synthetic fixture. Run with Node 22+ and an external runtime:
// npm install --prefix /tmp/clinic-pg @electric-sql/pglite@0.6.4
// node supabase/tests/run_patient_exact_local.mjs /tmp/clinic-pg
// Tests both SQL bodies with a simulated membership projection and two tenants.
import assert from 'node:assert/strict'
import fs from 'node:fs'
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
const { PGlite } = await import(
  pathToFileURL(resolve(process.argv[2], 'node_modules/@electric-sql/pglite/dist/index.js'))
    .href
)
function migration(mode) {
  const dir = mode === 'before' ? 'rollback' : 'migrations'
  return fs.readFileSync(
    new URL(`../${dir}/20261226160411_patient_history_exact_page.sql`, import.meta.url),
    'utf8',
  )
}
const db = new PGlite()
const a = '10000000-0000-0000-0000-000000000001',
  b = '10000000-0000-0000-0000-000000000002'
await db.exec(`
create schema auth; create schema app_private;
create function auth.uid() returns uuid stable language sql as $$select nullif(current_setting('test.actor'),'')::uuid$$;
create function app_private.my_tenant() returns uuid stable language sql as $$select case when current_setting('test.kind')!='revoked' then '${a}'::uuid end$$;
create function app_private.my_clinics() returns text[] stable language sql as $$select case when current_setting('test.kind')='staff' then array['one'] end$$;
create function app_private.can_see_row(text,text,text,jsonb) returns boolean stable language sql as $$select $3='one'$$;
create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb not null,clinic_id text,_hlc text,_deleted boolean,_origin text,server_seq bigint,updated_at timestamptz,txid bigint, primary key(user_id,entity,id));
create index sync_delta on sync_rows(user_id,txid,server_seq);
create index sync_date on sync_rows(user_id,entity,((payload->>'date') collate "C"),id) where not _deleted and payload->>'date' is not null;
create view public.member_sync_rows with(security_barrier=true) as
select user_id,entity,id,case when (select app_private.my_clinics()) is null then coalesce(payload,'{}'::jsonb) else payload-'private' end payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid from public.sync_rows where user_id=(select app_private.my_tenant()) and ((select app_private.my_clinics()) is null or app_private.can_see_row(entity,id,clinic_id,payload));
insert into sync_rows select '${a}',e,i::text,jsonb_build_object('private',true,'name','سلمى','patient_id',i,'date',case when i%10=0 then null when i%3=0 then '2026-12-15' else '2025-05-12' end,'open','yes','debtId',i::text,'prostheticId',i::text,'file_code',i::text),case when i%2=0 then 'two' else 'one' end,'hlc',i=5,'test',row_number() over(),now(),i from unnest(array['settings','employees','patients','records','debts','expenses','appointments','queue_patients','prosthetics','xrays']) e cross join generate_series(1,20) i;
insert into sync_rows select '${b}',entity,id,payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid from sync_rows;
set test.actor='${a}'; set test.kind='owner';
`)
async function read(q) {
  return (await db.query('select ' + q + ' as r')).rows[0].r
}
await db.exec(`create index history on sync_rows (user_id,entity,nullif(trim(payload->>'patient_id'),''),txid,id)
  where nullif(trim(payload->>'patient_id'),'') is not null;
  update sync_rows set txid=1, payload=payload||jsonb_build_object('patient_id',' 5 ', 'patient_name','سلمى') where id in ('5','7','9');
`)
async function checks() {
  await db.exec("set test.actor=''")
  await assert.rejects(read("fetch_patient_history_v2('5','')"), { code: '28000' })
  const results = []
  for (const kind of ['owner', 'staff', 'delegated', 'revoked']) {
    await db.exec(`set test.kind='${kind}';set test.actor='${kind === 'owner' ? a : b}'`)
    for (const [key, name] of [
      ['5', ''],
      ['', 'سلمى'],
      ['5', 'سلمى'],
      ['missing', ''],
      ['', ''],
    ]) {
      const all = []
      let cursor = [null, null, null]
      for (let page = 0; page < 100; page++) {
        const q = 'select fetch_patient_history_v2($1,$2,$3,$4,$5,3) as r'
        const r = (await db.query(q, [key, name, ...cursor])).rows[0].r
        if (kind === 'revoked') assert.equal(r.error, 'membership_revoked')
        results.push(r)
        for (const row of r.rows) {
          assert.equal(row.user_id, a)
          if (kind === 'staff') {
            assert.equal(row.clinic_id, 'one')
            assert.equal(row.payload.private, undefined)
          }
          all.push(row)
        }
        if (!r.has_more) break
        assert.ok(r.next && page < 99)
        cursor = [r.next.txid, r.next.entity, r.next.id]
      }
      assert.equal(new Set(all.map((r) => r.entity + ':' + r.id)).size, all.length)
      if (kind === 'owner' && key === '5' && !name) {
        assert.equal(all.length, 19)
        assert(all.some((r) => r._deleted))
      }
    }
  }
  return results
}
try {
  await db.exec('begin;' + migration('before') + 'commit;')
  const baseline = await checks()
  await db.exec('begin;' + migration('after') + 'commit;')
  assert.deepEqual(await checks(), baseline)
  console.log('Identical pages', baseline.length)
  await db.exec(`set test.kind='owner';set test.actor='${a}';
   insert into sync_rows select '${a}','records','other'||i,jsonb_build_object('patient_id','other'||i),'one','hlc',false,'test',100+i,now(),100+i from generate_series(1,90000) i;
   analyze sync_rows;`)
  let expected
  for (const mode of ['before', 'after']) {
    await db.exec('begin;' + migration(mode) + 'commit;')
    const times = []
    for (let i = 0; i < 6; i++) {
      const start = performance.now()
      const r = await read("fetch_patient_history_v2('5','')")
      if (i) times.push(performance.now() - start)
      expected ??= r
      assert.deepEqual(r, expected)
    }
    console.log(
      mode,
      times.sort((a, b) => a - b)[2].toFixed(1),
      'ms',
      expected.rows.length,
      'rows',
    )
  }
  await db.exec('begin;' + migration('before') + 'commit;')
} finally {
  await db.close()
}
