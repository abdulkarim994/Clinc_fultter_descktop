// Local PostgreSQL/WASM check; never connects to Supabase or sends a push.
// Install the pinned test dependency outside the checkout, then run:
//   npm install --prefix <temporary-directory> @electric-sql/pglite@0.3.14
//   node supabase/tests/run_booking_delivery_local.mjs <temporary-directory>
// This checks migrations 0144/0145 and their real SQL functions. The fixture
// replaces only pre-existing auth/sync dependencies and realtime.send; it does
// not verify the production Realtime service, PostgREST, or concurrent leases.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

const runtimeDirectory = process.argv[2];
if (!runtimeDirectory) {
  throw new Error('Pass the temporary directory containing @electric-sql/pglite.');
}
const { PGlite } = await import(pathToFileURL(resolve(
  runtimeDirectory, 'node_modules/@electric-sql/pglite/dist/index.js',
)).href);
const db = new PGlite();
try {
  await db.exec(await readFile(new URL('./fixtures/booking_delivery_local.sql.inc', import.meta.url), 'utf8'));
  for (const migration of ['0144_booking_alert_outbox.sql', '0145_booking_alert_delivery_preferences.sql']) {
    await db.exec(await readFile(new URL(`../migrations/${migration}`, import.meta.url), 'utf8'));
  }
  const results = await db.exec(await readFile(new URL('./booking_alert_delivery.behavior.sql.inc', import.meta.url), 'utf8'));
  const checks = results.flatMap((result) => result.rows).filter((row) => row.check_name);
  assert.ok(checks.length >= 9, 'Expected the complete booking delivery behavior suite.');
  for (const row of checks) console.log(`PASS ${row.check_name}`);
  await db.exec(`
    begin;
    insert into realtime.messages(extension,topic) values
      ('broadcast','owner-booking-alerts:da140000-0000-4000-8000-000000000001'),
      ('broadcast','owner-booking-alerts:da140000-0000-4000-8000-000000000002'),
      ('presence','owner-booking-alerts:da140000-0000-4000-8000-000000000001');
    set local request.jwt.claim.sub='da140000-0000-4000-8000-000000000001';
    set local role authenticated;
  `);
  const ownTopics = await db.query('select extension,topic from realtime.messages');
  assert.deepEqual(ownTopics.rows, [{
    extension: 'broadcast', topic: 'owner-booking-alerts:da140000-0000-4000-8000-000000000001',
  }], 'A subscriber may only read its own broadcast topic.');
  await db.exec('reset role; rollback;');
  console.log('PASS Realtime policy enforces owner identity and broadcast extension.');
  console.log(`PASS ${checks.length + 1} behavior groups; migrations 0144 and 0145 applied locally.`);
} catch (error) {
  console.error(`FAIL ${error.message}`);
  if (error.where) console.error(error.where);
  process.exitCode = 1;
} finally {
  await db.close();
}
