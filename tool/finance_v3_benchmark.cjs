// Synthetic local benchmark only. The existing bridge owns and drops one
// disposable PostgreSQL database and enforces the explicit loopback opt-in.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { spawn } = require('node:child_process');
const { createInterface } = require('node:readline');
const { once } = require('node:events');

async function main() {
  if (process.env.PHASE1_MONEY_PG !== '1') {
    throw new Error('Required PHASE1_MONEY_PG=1 and the local PostgreSQL bridge configuration');
  }
  const root = path.resolve(__dirname, '..');
  const child = spawn('node', ['tool/phase1_money_pg.cjs'], {
    cwd: root,
    env: { ...process.env, PHASE1_MONEY_SQL: '0138' },
    stdio: ['pipe', 'pipe', 'inherit'],
  });
  const exited = once(child, 'exit');
  const lines = createInterface({ input: child.stdout })[Symbol.asyncIterator]();
  const receive = async () => {
    const next = await lines.next();
    if (next.done) throw new Error('PostgreSQL benchmark bridge stopped');
    return JSON.parse(next.value);
  };
  const query = async (sql, params = []) => {
    child.stdin.write(`${JSON.stringify({ action: 'query', sql, params })}\n`);
    const result = await receive();
    if (result.error) throw new Error(`${result.code}: ${result.error}`);
    return result.rows;
  };
  const owner = 'aaaaaaaa-0000-4000-8000-000000000001';
  const measured = [];
  try {
    const ready = await receive();
    if (!ready.ready) throw new Error('PostgreSQL bridge not ready');
    await query('insert into auth.users values($1)', [owner]);
    await query("select set_config('request.jwt.claim.sub',$1,false)", [owner]);
    for (const count of [3000, 30000]) {
      await query('truncate sync_rows');
      await query(
        "insert into sync_rows(user_id,entity,id,payload,clinic_id) " +
        "select $1,'records','bench:'||i,jsonb_build_object('date','2024-01-10'," +
        "'clinic','C'||(i%20),'amount',100,'payment','كاش','service','حشو'," +
        "'_rateSnapshot',jsonb_build_object('doctorPct',50)),'C'||(i%20) " +
        'from generate_series(1,$2::int) i', [owner, count],
      );
      await query('analyze sync_rows');
      for (const stage of ['live_v2', 'compat_0138']) {
        await query(fs.readFileSync(path.join(root, stage === 'live_v2'
          ? 'supabase/baselines/2026-12-06/money_v2.sql'
          : 'supabase/migrations/0138_money_v3_compat.sql'), 'utf8'));
        for (let round = 0; round < 2; round++) {
          const start = performance.now();
          const result = await query("select count(*) from compute_money_month('2024-01',50)");
          if (Number(result[0].count) !== 21) throw new Error('Unexpected clinic result count');
          const row = { stage, round, source_rows: count, clinics: 20,
            result_rows: 21, elapsed_ms: Number((performance.now() - start).toFixed(1)) };
          measured.push(row);
          process.stdout.write(`${JSON.stringify(row)}\n`);
        }
      }
    }
    if (process.argv[2]) {
      fs.writeFileSync(process.argv[2], `${JSON.stringify({
        runtime: 'Disposable local PostgreSQL; synthetic data; not production latency',
        measured,
      }, null, 2)}\n`);
    }
  } finally {
    if (!child.stdin.destroyed) child.stdin.end(`${JSON.stringify({ action: 'close' })}\n`);
    const [code] = await exited;
    if (code !== 0) throw new Error(`PostgreSQL benchmark bridge exited ${code}`);
  }
}
main().catch((error) => { console.error(error.message); process.exitCode = 1; });
