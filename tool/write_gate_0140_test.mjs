// Run with Node and @electric-sql/pglite 0.6.1 available, or set PGLITE_MODULE
// to its dist/index.js. Uses an in-memory PostgreSQL database and synthetic IDs.
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const runtime = process.env.PGLITE_MODULE
  ? pathToFileURL(path.resolve(process.env.PGLITE_MODULE)).href
  : '@electric-sql/pglite';
const {PGlite} = await import(runtime);
const db = new PGlite();
const owner = 'aaaaaaaa-0000-4000-8000-000000000001';
const member = 'aaaaaaaa-0000-4000-8000-000000000002';
const other = 'aaaaaaaa-0000-4000-8000-000000000003';
const revoked = 'aaaaaaaa-0000-4000-8000-000000000004';
const beforeExpiry = `${Date.now() - 5 * 86400000}:1:test`;
const recent = `${Date.now()}:1:test`;
const baseline = await fs.readFile(path.join(root,
  'tests/postgres/fixtures/write_gate_0140_baseline.sql'), 'utf8');
const migration = await fs.readFile(path.join(root,
  'supabase/migrations/0140_write_gate_compat.sql'), 'utf8');
let passed = 0;

async function asActor(uid, operation) {
  await db.exec('BEGIN; SET LOCAL ROLE authenticated');
  try {
    await db.query(`SELECT set_config('request.jwt.claims',$1,true),
                           set_config('request.jwt.claim.sub',$2,true),
                           set_config('request.jwt.claim.role','authenticated',true)`,
      [JSON.stringify({sub: uid, role: 'authenticated'}), uid ?? '']);
    return await operation();
  } finally {
    await db.exec('ROLLBACK');
  }
}

async function check(name, operation) {
  await operation();
  passed++;
  console.log(`PASS ${name}`);
}

async function expectCode(code, operation) {
  await assert.rejects(operation, e => e.code === code,
    `Expected PostgreSQL error ${code}`);
}

async function apply(ops) {
  return (await db.query('SELECT public.apply_changes($1::jsonb) AS result',
    [JSON.stringify(ops)])).rows[0].result;
}

function op(id, {action = 'upsert', clinic = 'A', hlc = recent} = {}) {
  return {op_id: `op-${id}-${action}`, entity: 'appointments', id, action, hlc,
    row: {id, clinic_id: clinic, status: 'arrived'}};
}

async function expiry(days, status = 'active') {
  await db.query(`UPDATE public.subscriptions
    SET expires_at=now()+($2::int * interval '1 day'),status=$3 WHERE user_id=$1`,
    [owner, days, status]);
}

try {
  await db.exec(baseline);
  await db.query(`INSERT INTO auth.users(id,email) VALUES
    ($1,'owner@example.invalid'),($2,'member@example.invalid'),
    ($3,'other@example.invalid'),($4,'revoked@example.invalid')`,
    [owner, member, other, revoked]);
  await db.query(`INSERT INTO public.subscriptions(user_id,status,expires_at,features)
    VALUES ($1,'active',now()-interval '2 days','{}'),
           ($2,'active',now()+interval '30 days','{}')`, [owner, other]);
  await db.exec(`INSERT INTO app_private.config(key,value) VALUES
    ('gate','{"enforce":true,"grace_write_days":7}'),
    ('trial','{"enabled":false}')`);
  await db.query(`INSERT INTO app_private.tenant_members(user_id,tenant_id,role,active)
    VALUES($1,$2,'clinic',true),($3,$2,'clinic',false)`, [member, owner, revoked]);
  await db.query(`INSERT INTO app_private.member_clinics(user_id,clinic_id)
    VALUES($1,'A')`, [member]);
  await db.query(`INSERT INTO public.sync_rows(user_id,entity,id,payload,_hlc,clinic_id)
    VALUES ($1,'appointments','existing','{}','1000:1:test','A'),
           ($1,'appointments','hidden','{}','1000:1:test','B'),
           ($2,'appointments','other-row','{}','1000:1:test','A')`, [owner, other]);
  await db.query(`INSERT INTO public.activation_codes
    (code_hash,code_prefix,bound_user_id,bound_email,note,status)
    VALUES('synthetic-hash','fixture',$1,'owner@example.invalid','used','used')`,
    [owner]);
  for (const table of ['client_errors','archive_log','audit_log']) {
    await db.query(`INSERT INTO public.${table}(user_id,detail) VALUES($1,'owner'),($2,'other')`,
      [owner, other]);
  }

  // Confirm the production baseline actually reproduces both original bugs.
  await check('baseline: grace RPC is wrongly rejected', () => asActor(owner,
    () => expectCode('P0001', () => apply([op('existing')]))));
  await check('baseline: expired self-delete is wrongly rejected', () => asActor(owner,
    () => expectCode('42501', () => db.query('SELECT public.delete_my_account()'))));
  await db.exec(migration);

  await check('grace: existing appointment completes through actual RPC', () => asActor(owner,
    async () => {
      const result = await apply([op('existing')]);
      assert.equal(result.results[0].applied, true);
      const row = (await db.query(`SELECT payload FROM public.sync_rows WHERE id='existing'`)).rows[0];
      assert.equal(row.payload.status, 'arrived');
      assert.equal((await db.query('SELECT count(*)::int AS n FROM public.applied_ops')).rows[0].n, 1);
    }));
  await check('grace: offline pre-expiry creation flushes', () => asActor(owner,
    async () => assert.equal((await apply([op('old-offline', {hlc: beforeExpiry})]))
      .results[0].applied, true)));
  await check('grace: genuinely new work is denied', () => asActor(owner,
    () => expectCode('42501', () => apply([op('new-work')]))));
  await check('grace: tombstone delete RPC is denied', () => asActor(owner,
    () => expectCode('42501', () => apply([op('existing', {action: 'delete'})]))));
  await check('grace: pre-expiry tombstone creation is denied', () => asActor(owner,
    () => expectCode('42501', () => apply([op('old-delete', {action: 'delete', hlc: beforeExpiry})]))));
  await check('grace: RLS prevents physical deletion', () => asActor(owner,
    async () => {
      assert.equal((await db.query(`DELETE FROM public.sync_rows WHERE id='existing'`)).affectedRows, 0);
      assert.equal((await db.query(`SELECT count(*)::int AS n FROM public.sync_rows WHERE id='existing'`)).rows[0].n, 1);
    }));
  await check('grace: failed batch rolls back earlier successful rows', async () => {
    await asActor(owner, () => expectCode('42501', () => apply([op('existing'), op('new-work')])));
    assert.deepEqual((await db.query(`SELECT payload FROM public.sync_rows WHERE id='existing'`)).rows[0].payload, {});
    assert.equal((await db.query('SELECT count(*)::int AS n FROM public.applied_ops')).rows[0].n, 0);
  });
  await check('grace: member uses owner license and permitted clinic', () => asActor(member,
    async () => assert.equal((await apply([op('existing')])).results[0].applied, true)));
  await check('grace: member cannot edit a different clinic', () => asActor(member,
    async () => assert.equal((await apply([op('hidden', {clinic: 'B'})]))
      .results[0].rejected, 'clinic_forbidden')));
  await check('revoked member stays blocked before license gate', () => asActor(revoked,
    async () => assert.equal((await apply([op('existing')])).error, 'membership_revoked')));
  await check('private purge helper is not directly executable by caller', () => asActor(member,
    () => expectCode('42501', () => db.query('SELECT app_private.purge_account_data($1)', [owner]))));
  await check('anonymous public delete is denied', () => asActor(null,
    () => expectCode('28000', () => db.query('SELECT public.delete_my_account()'))));

  for (const days of [-2, -30]) {
    await expiry(days);
    await check(`self-delete at expiry ${days}d cleans only caller and restores JWT`, () => asActor(owner,
      async () => {
        await db.query('SELECT public.delete_my_account()');
        assert.equal((await db.query('SELECT auth.uid() AS uid')).rows[0].uid, owner);
        assert.equal(JSON.parse((await db.query("SELECT current_setting('request.jwt.claims') AS claims")).rows[0].claims).sub, owner);
        assert.equal((await db.query("SELECT current_setting('request.jwt.claim.role') AS role")).rows[0].role, 'authenticated');
        assert.equal((await db.query('SELECT count(*)::int AS n FROM public.sync_rows')).rows[0].n, 0);
        // Inspection through the test harness, not an authenticated SQL grant.
        await db.exec('RESET ROLE');
        assert.equal((await db.query('SELECT count(*)::int AS n FROM auth.users WHERE id=$1', [owner])).rows[0].n, 0);
        assert.equal((await db.query('SELECT count(*)::int AS n FROM auth.users WHERE id=$1', [other])).rows[0].n, 1);
        assert.equal((await db.query('SELECT count(*)::int AS n FROM public.sync_rows WHERE user_id=$1', [other])).rows[0].n, 1);
        assert.equal((await db.query('SELECT count(*)::int AS n FROM public.client_errors WHERE user_id=$1', [owner])).rows[0].n, 0);
        assert.equal((await db.query('SELECT count(*)::int AS n FROM public.client_errors WHERE user_id=$1', [other])).rows[0].n, 1);
        const code = (await db.query("SELECT bound_user_id,bound_email,note FROM public.activation_codes WHERE code_hash='synthetic-hash'")).rows[0];
        assert.equal(code.bound_user_id, null);
        assert.equal(code.bound_email, null);
        assert.match(code.note, /حساب محذوف/);
      }));
  }
  await expiry(-30);
  await check('outside grace: even an empty RPC is blocked', () => asActor(owner,
    () => expectCode('42501', () => apply([]))));
  await check('outside grace: forged cached gate cannot bypass decision', () => asActor(owner,
    async () => {
      await db.query("SELECT set_config('app_private.write_gate','ok',true)");
      await expectCode('42501', () => apply([op('existing')]));
    }));
  await expiry(-2);
  await db.exec(`UPDATE app_private.config SET value='{"enforce":true,"grace_write_days":0}' WHERE key='gate'`);
  await check('emergency grace disable blocks RPC writes', () => asActor(owner,
    () => expectCode('42501', () => apply([op('existing')]))));
  await db.exec(`UPDATE app_private.config SET value='{"enforce":true,"grace_write_days":7}' WHERE key='gate'`);
  for (const status of ['banned', 'frozen']) {
    for (const days of [-2, 30]) {
      await expiry(days, status);
      await check(`${status} subscription at expiry ${days}d gets no grace RPC permission`, () => asActor(owner,
        () => expectCode('42501', () => apply([op('existing')]))));
      await check(`${status} subscription at expiry ${days}d gets no direct grace permission`, () => asActor(owner,
        () => expectCode('42501', () => db.query(`UPDATE public.sync_rows SET payload='{}' WHERE id='existing'`))));
    }
  }
  await expiry(-2, 'none');
  await check('unlicensed status is not expiry grace', () => asActor(owner,
    () => expectCode('42501', () => apply([op('existing')]))));
  await expiry(30, 'expired');
  await check('manual expired status with future expiry gets no grace', () => asActor(owner,
    () => expectCode('42501', () => apply([op('existing')]))));
  await expiry(30);
  await check('active subscription can create new work and tombstones', () => asActor(owner,
    async () => {
      assert.equal((await apply([op('active-new'),op('existing', {action: 'delete'})])).results.length, 2);
      assert.equal((await db.query("SELECT _deleted FROM public.sync_rows WHERE id='existing'")).rows[0]._deleted, true);
    }));
  await check('member self-delete keeps owner clinical data and license', () => asActor(member,
    async () => {
      await db.query('SELECT public.delete_my_account()');
      assert.equal((await db.query('SELECT auth.uid() AS uid')).rows[0].uid, member);
      assert.equal((await db.query("SELECT current_setting('request.jwt.claim.role') AS role")).rows[0].role, 'authenticated');
      await db.exec('RESET ROLE');
      assert.equal((await db.query('SELECT count(*)::int AS n FROM auth.users WHERE id=$1', [member])).rows[0].n, 0);
      assert.equal((await db.query('SELECT count(*)::int AS n FROM public.sync_rows WHERE user_id=$1', [owner])).rows[0].n, 2);
      assert.equal((await db.query('SELECT count(*)::int AS n FROM public.subscriptions WHERE user_id=$1', [owner])).rows[0].n, 1);
    }));
  await check('purge exceptions restore JWT settings', async () => {
    await db.exec(`CREATE FUNCTION public.fixture_deny_purge() RETURNS trigger LANGUAGE plpgsql
      AS $$BEGIN RAISE EXCEPTION 'fixture purge failure'; END;$$;
      CREATE TRIGGER fixture_deny_purge BEFORE DELETE ON auth.users
      FOR EACH ROW EXECUTE FUNCTION public.fixture_deny_purge()`);
    await asActor(owner, async () => {
      // PL/pgSQL's exception subtransaction lets us inspect the restored request
      // settings after a failed public function without aborting the outer tx.
      await db.exec(`DO $$BEGIN PERFORM public.delete_my_account();
        EXCEPTION WHEN raise_exception THEN NULL; END;$$`);
      assert.equal((await db.query('SELECT auth.uid() AS uid')).rows[0].uid, owner);
      assert.equal(JSON.parse((await db.query("SELECT current_setting('request.jwt.claims') AS claims")).rows[0].claims).sub, owner);
      assert.equal((await db.query("SELECT current_setting('request.jwt.claim.role') AS role")).rows[0].role, 'authenticated');
      assert.equal((await db.query('SELECT count(*)::int AS n FROM public.sync_rows')).rows[0].n, 2);
    });
    await db.exec('DROP TRIGGER fixture_deny_purge ON auth.users; DROP FUNCTION public.fixture_deny_purge()');
  });
  await check('rollback restores original definitions and removes new helper ACLs', async () => {
    await db.exec(await fs.readFile(path.join(root, 'supabase/rollback/0140_write_gate_compat.sql'), 'utf8'));
    await expiry(-2);
    await asActor(owner, () => expectCode('P0001', () => apply([])));
    assert.equal((await db.query("SELECT to_regprocedure('app_private.purge_account_data(uuid)') IS NULL AS gone")).rows[0].gone, true);
    assert.equal((await db.query("SELECT to_regprocedure('app_private.write_license_state()') IS NULL AS gone")).rows[0].gone, true);
  });
  console.log(`PASS ${passed} SQL regression scenarios; synthetic in-memory data only.`);
} catch (error) {
  console.error({message: error.message, code: error.code, where: error.where,
    query: error.query?.slice(0, 500), stack: error.code ? undefined : error.stack});
  process.exitCode = 1;
} finally {
  await db.close();
}
