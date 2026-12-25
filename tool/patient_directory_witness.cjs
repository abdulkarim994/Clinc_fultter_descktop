// Optional disposable PGlite acceptance witness; no external database/data.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require('@electric-sql/pglite');
const read = p => fs.readFileSync(path.join(__dirname, '..', p), 'utf8');
const tenant = '00000000-0000-0000-0000-000000000001';
const other = '00000000-0000-0000-0000-000000000002';
const migration = 'supabase/migrations/20261225070120_thin_patient_directory.sql';
(async () => {
  const db = new PGlite();
  try {
    await db.exec(`create schema auth; create schema app_private;
      create role anon; create role authenticated;
      create function auth.uid() returns uuid language sql stable
        as $$select '${tenant}'::uuid$$;
      create function app_private.my_tenant() returns uuid language sql stable
        as $$select '${tenant}'::uuid$$;
      create function app_private.my_clinics() returns text[] language sql stable
        as $$select case when current_setting('test.clinics',true) = 'A'
          then array['A']::text[] else null::text[] end$$;
      create function app_private.member_has_permission(text) returns boolean
        language sql stable as $$select true$$;
      create table public.sync_rows(user_id uuid, id text, entity text,
        payload jsonb, clinic_id text, _deleted boolean);`);
    const old = read('supabase/migrations/0133_speed_scale_audit_fixes.sql');
    await db.exec(old.slice(old.indexOf('create or replace function public.norm_name('),
      old.indexOf('revoke all on function public.norm_name(text)')));
    // Load actual row visibility, not a weakened mock.
    const file = fs.readdirSync(path.join(__dirname, '..', 'supabase/migrations'))
      .find(f => f.startsWith('0143_'));
    const rls = read('supabase/migrations/' + file);
    await db.exec(rls.slice(rls.indexOf('create or replace function app_private.can_see_row('),
      rls.indexOf('create or replace function app_private.can_write_row(')));
    await db.exec(read(migration));
    const grantRows = (await db.query(`select
      has_function_privilege('anon','public.list_thin_patients_v1(text,text[],text,text,integer)','EXECUTE') as anon,
      has_function_privilege('authenticated','public.list_thin_patients_v1(text,text[],text,text,integer)','EXECUTE') as authenticated`)).rows;
    assert.deepEqual(grantRows,[{anon:false,authenticated:true}]);
    const put = (id, payload, clinic, { user = tenant, entity = 'patients', deleted = false } = {}) =>
      db.query('insert into public.sync_rows values ($1,$2,$3,$4,$5,$6)',
        [user,id,entity,JSON.stringify(payload),clinic,deleted]);
    for (let i = 0; i < 45; i++) {
      await put('p' + String(i).padStart(2,'0'), {name:'أحمد', medical:'not sent'}, 'A');
    }
    const initialPage = async (after = null) =>
      (await db.query('select * from public.list_thin_patients_v1($1,$2,$3,$4,$5)',
        ['A',null,after?.sort_key ?? null,after?.id ?? null,20])).rows;
    const first = await initialPage();
    const second = await initialPage(first.at(-1));
    const third = await initialPage(second.at(-1));
    assert.deepEqual([first.length,second.length,third.length],[20,20,5]);
    assert.equal(new Set([...first,...second,...third].map(r => r.id)).size,45);
    await put('hidden', {name:'سالم'}, 'B');
    await put('linked', {name:'سالم'}, 'B');
    await put('link', {patient_id:'linked'}, 'A', {entity:'records'});
    await put('stale-link', {patient_id:'hidden'}, 'A', {entity:'records',deleted:true});
    await put('deleted', {name:'أحمد'}, 'A', {deleted:true});
    await put('other', {name:'أحمد'}, 'A', {user:other});
    await put('unnamed', {name:''}, 'A');
    const page = async (clinic = null, allowed = null, after = null, limit = 20) =>
      (await db.query('select * from public.list_thin_patients_v1($1,$2,$3,$4,$5)',
        [clinic,allowed,after?.sort_key ?? null,after?.id ?? null,limit])).rows;
    const collect = async (clinic, allowed) => {
      const ids = [];
      let after = null;
      const counts = [];
      do {
        const rows = await page(clinic, allowed, after, 100); // hard cap 20
        counts.push(rows.length);
        assert.ok(rows.length <= 20);
        for (const row of rows) {
          assert.deepEqual(Object.keys(row).sort(),
            ['clinic_id','file_code','id','name','sort_key']);
          assert.ok(!ids.includes(row.id));
          ids.push(row.id);
        }
        if (rows.length < 20) break;
        after = rows.at(-1);
      } while (counts.length < 10);
      return {ids,counts};
    };
    const a = await collect('A',null);
    assert.deepEqual(a.counts,[20,20,6]);
    assert.ok(a.ids.includes('linked'));
    assert.ok(!a.ids.includes('hidden'));
    const owner = await collect(null,null);
    assert.equal(owner.ids.length,47);
    await db.exec("select set_config('test.clinics','A',false)");
    const member = await collect(null,null);
    assert.deepEqual(member.ids,a.ids);
    assert.equal((await page('B',['B'])).length,0);
    assert.equal((await page(null,[])).length,0);
    assert.ok((await page('A')).every(r => r.clinic_id === 'A'));
    assert.equal((await page('A')).some(r => r.id === 'other'),false);
    await db.exec(read('supabase/rollback/20261225070120_thin_patient_directory.sql'));
    await db.exec(read(migration));
    console.log(JSON.stringify({passed:true, ownerRows:47, memberRows:46, pages:member.counts, initialPages:[20,20,5], acl:true}));
  } finally { await db.close(); }
})().catch(error => {console.error(error);process.exitCode=1;});
