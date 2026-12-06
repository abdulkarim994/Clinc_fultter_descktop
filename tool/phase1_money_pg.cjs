// Test-only JSON-lines bridge. Uses external pg, never an application dependency.
// It owns exactly one uniquely named disposable database; EOF drops only that DB.
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const readline = require('node:readline');
const { randomUUID } = require('node:crypto');

function config() {
  if (process.env.PHASE1_MONEY_PG !== '1') {
    throw new Error('Required explicit opt-in: PHASE1_MONEY_PG=1 (disposable localhost PostgreSQL only)');
  }
  const host = process.env.PHASE1_PGHOST;
  const port = Number(process.env.PHASE1_PGPORT);
  if (!['127.0.0.1', '::1'].includes(host) || !Number.isInteger(port) || port < 1 || port > 65535) {
    throw new Error('PHASE1_PGHOST must be literal loopback and PHASE1_PGPORT must be explicit');
  }
  if (process.env.PHASE1_PGUSER !== 'postgres') throw new Error('PHASE1_PGUSER=postgres required for disposable DB creation');
  if (!process.env.NODE_PATH || !path.isAbsolute(process.env.NODE_PATH)) {
    throw new Error('NODE_PATH must be the absolute external pg@8.16.3 node_modules directory');
  }
  return { host, port, user: 'postgres', password: '', ssl: false, connectionTimeoutMillis: 5000 };
}

async function main() {
  const connection = config(); // Validate before even loading a client/connecting.
  const pgPath = path.join(process.env.NODE_PATH, 'pg');
  if (require(path.join(pgPath, 'package.json')).version !== '8.16.3') {
    throw new Error('External test client must be pg@8.16.3');
  }
  const { Client } = require(pgPath); // Never resolve an accidental app dependency.
  const admin = new Client({ ...connection, database: 'postgres' });
  const name = `phase1_money_${process.pid}_${randomUUID().replaceAll('-', '')}`;
  if (!/^phase1_money_\d+_[a-f0-9]{32}$/.test(name)) throw new Error('Unsafe disposable DB name');
  let db;
  let created = false;
  try {
    await admin.connect();
    await admin.query(`create database "${name}" template template0 encoding 'UTF8'`);
    created = true;
    db = new Client({ ...connection, database: name });
    await db.connect();
    const notices = [];
    db.on('notice', (n) => {
      if (n.severity === 'WARNING') notices.push(n.message);
    });
    const root = path.resolve(__dirname, '..');
    const load = async (relative) => {
      await db.query(fs.readFileSync(path.join(root, relative), 'utf8'));
    };
    await load('tests/sql/phase1_bootstrap.sql');
    const loaded = ['tests/sql/phase1_bootstrap.sql'];
    for (const file of [
      '0120_isolation_membership.sql',
      '0128_money_month_snapshots.sql',
      '0129_money_month_fp_hash.sql',
      '0130_bootstrap_registry_scoped.sql',
      '0131_money_fp_speed.sql',
      '0132_money_month_compute.sql',
    ]) {
      await load(`supabase/migrations/${file}`);
      loaded.push(file);
    }
    // 0133 also changes unrelated search/license/sync RPCs. Execute its exact
    // sections 1-3 only (indexes, m_* hardening, both money functions), unedited.
    const audit = fs.readFileSync(path.join(root, 'supabase/migrations/0133_speed_scale_audit_fixes.sql'), 'utf8');
    const start = audit.indexOf('set lock_timeout');
    const end = audit.indexOf('-- ── 4) norm_name');
    if (start < 0 || end < start) throw new Error('0133 section boundaries not found');
    await db.query(audit.slice(start, end));
    loaded.push('0133_speed_scale_audit_fixes.sql sections 1-3 (exact)');
    await load('supabase/migrations/0134_money_snapshots_cron.sql');
    loaded.push('0134_money_snapshots_cron.sql');
    const version = process.env.PHASE1_MONEY_SQL || '0135';
    if (!['0134', '0135', '0138'].includes(version)) throw new Error('PHASE1_MONEY_SQL must be 0134, 0135 or 0138');
    if (version === '0135') {
      await load('supabase/migrations/0135_money_integrity.sql');
      loaded.push('0135_money_integrity.sql');
    }
    if (version === '0138') {
      await load('supabase/baselines/2026-12-06/money_v2.sql');
      loaded.push('2026-12-06 exact deployed money v2 baseline');
      await load('supabase/migrations/0138_money_v3_compat.sql');
      loaded.push('0138_money_v3_compat.sql');
    }
    process.stdout.write(`${JSON.stringify({ ready: true, database: name, loaded })}\n`);
    const input = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
    for await (const line of input) {
      let request;
      try {
        request = JSON.parse(line);
        notices.length = 0;
        if (request.action === 'close') break;
        if (request.action === 'rollback') {
          await load(version === '0138' ? 'supabase/rollback/0138_money_v3_compat.sql' : 'supabase/rollback/0135_money_integrity.sql');
          process.stdout.write(`${JSON.stringify({ rows: [], notices })}\n`);
          continue;
        }
        if (request.action === 'upgrade') {
          await load(version === '0138' ? 'supabase/migrations/0138_money_v3_compat.sql' : 'supabase/migrations/0135_money_integrity.sql');
          process.stdout.write(`${JSON.stringify({ rows: [], notices })}\n`);
          continue;
        }
        if (request.action !== 'query') throw new Error('Unknown bridge action');
        const result = await db.query(request.sql, request.params || []);
        const last = Array.isArray(result) ? result.at(-1) : result;
        process.stdout.write(`${JSON.stringify({ rows: last.rows, notices })}\n`);
      } catch (e) {
        process.stdout.write(`${JSON.stringify({ error: e.message, code: e.code, notices })}\n`);
      }
    }
  } finally {
    if (db) await db.end();
    if (created) await admin.query(`drop database "${name}"`);
    await admin.end();
  }
}

main().catch((e) => { console.error(e.message); process.exitCode = 1; });
