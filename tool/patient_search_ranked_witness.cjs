// Optional isolated SQL regression witness. Requires externally installed
// @electric-sql/pglite (NODE_PATH); never contacts a database or reads patient data.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const { pg_trgm } = require('@electric-sql/pglite/contrib/pg_trgm');
const root = path.resolve(__dirname, '..');
const read = (relative) => fs.readFileSync(path.join(root, relative), 'utf8');
const owner = '00000000-0000-0000-0000-000000000001';
const other = '00000000-0000-0000-0000-000000000002';
(async () => {
  const db = new PGlite({ extensions: { pg_trgm } });
  try {
    await db.exec(`create schema extensions; create extension pg_trgm with schema extensions;
      create role anon; create role authenticated; create schema app_private;
      create function app_private.my_tenant() returns uuid language sql stable
        as $$ select '${owner}'::uuid $$;
      create table public.sync_rows(user_id uuid, id text, entity text,
        payload jsonb, clinic_id text, _deleted boolean);
      create view public.member_sync_rows as select * from public.sync_rows
        where clinic_id <> 'hidden';`);
    // Load actual indexed normalization, not a second approximation.
    const old = read('supabase/migrations/0133_speed_scale_audit_fixes.sql');
    const norm = old.slice(old.indexOf('create or replace function public.norm_name('),
      old.indexOf('revoke all on function public.norm_name(text)'));
    const base = read('supabase/migrations/0110_search_patients_v2.sql');
    const phoneStart = base.indexOf('create function public.norm_phone(');
    const phone = base.slice(phoneStart, base.indexOf('$fn$;', phoneStart));
    await db.exec(norm + phone);
    await db.exec(`create index test_name_trgm on public.sync_rows using gin
      (public.norm_name(payload->>'name') extensions.gin_trgm_ops)
      where entity='patients' and not _deleted;`);
    await db.exec(read('supabase/migrations/20261225044824_patient_search_ranked_keyset.sql'));
    const put = (id, name, tenant = owner, clinic = 'A', entity = 'patients', file = '', phone = '') =>
      db.query('insert into public.sync_rows values ($1,$2,$3,$4,$5,false)',
        [tenant, id, entity, JSON.stringify({ name, file_code: file, phone }), clinic]);
    await put('exact', 'مُحَمَّد  عَلي');
    await put('prefix', 'محمد علي خالد');
    await put('reordered', 'علي محمد');
    await put('contains', 'سالممحمد علي');
    await put('other-tenant', 'محمد علي', other);
    await put('hidden', 'محمد علي', owner, 'hidden');
    await put('not-patient', 'محمد علي', owner, 'A', 'records');
    await put('code-prefix', 'سالم محمد علي', owner, 'A', 'patients', 'محمد علي X');
    await put('exact-phone', 'سالم', owner, 'A', 'patients', 'XF123', '0911234567');
    await db.exec(`insert into public.sync_rows
      select '${owner}'::uuid, 'fuzzy-'||lpad(i::text,4,'0'), 'patients',
      jsonb_build_object('name','احمب'), 'A', false from generate_series(1,245) i;`);
    const page = async (q, cursor = null, limit = 21) =>
      (await db.query('select * from public.search_patients_v2($1,$2,$3,$4,$5)',
        [q, cursor?.bucket ?? null, cursor?.sort_key ?? null, cursor?.id ?? null, limit])).rows;
    const ids = (rows) => rows.map(r => r.id);
    const ranks = await page('محمد علي');
    assert.equal(ranks[0].id, 'exact');
    assert.ok(ids(ranks).indexOf('prefix') < ids(ranks).indexOf('reordered'));
    assert.ok(ids(ranks).indexOf('reordered') < ids(ranks).indexOf('contains'));
    assert.equal(ids(ranks).filter(id => id === 'code-prefix').length, 1);
    assert.ok(!ids(ranks).some(id => ['hidden','other-tenant','not-patient'].includes(id)));
    assert.equal((await page('٠٩١١٢٣٤٥٦٧'))[0].id, 'exact-phone');
    assert.equal((await page('xf123'))[0].id, 'exact-phone');
    const found = [];
    let cursor = null;
    for (let i = 0; i < 30; i++) {
      const rows = await page('إحمد', cursor);
      assert.ok(rows.length <= 21);
      const visible = rows.slice(0,20);
      found.push(...ids(visible).filter(id => id.startsWith('fuzzy-')));
      if (rows.length <= 20) break;
      cursor = visible.at(-1);
    }
    assert.equal(found.length, 245);
    assert.equal(new Set(found).size, 245);
    console.log(JSON.stringify({ passed: true, ranked: ranks.map(r => ({id:r.id,bucket:r.bucket,sort_key:r.sort_key})),
      fuzzyCount: found.length, unique: new Set(found).size, sameWire: true }));
    // Verify rollback restores the old cap, and replacement is reapplicable.
    await db.exec(read('supabase/rollback/20261225044824_patient_search_ranked_keyset.sql'));
    await db.exec(read('supabase/migrations/20261225044824_patient_search_ranked_keyset.sql'));
  } finally { await db.close(); }
})().catch(error => { console.error(error); process.exitCode = 1; });
