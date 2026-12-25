// Optional disposable PGlite acceptance witness; no external database/data.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { PGlite } = require(process.env.PGLITE_MODULE || '@electric-sql/pglite');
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
    if (process.env.BENCHMARK_LARGE === '1') {
      await db.exec("select set_config('test.clinics','',false); truncate public.sync_rows");
      await db.query(`insert into public.sync_rows(user_id,id,entity,payload,clinic_id,_deleted)
        select $1,'id-'||i,'patients',jsonb_build_object('name','اسم اختبار '||lpad(i::text,5,'0'),
          'file_code','SYN-'||i,'notes',repeat('x',512)), 'A',false
        from generate_series(1,5000) i`,[tenant]);
      await db.query(`insert into public.sync_rows(user_id,id,entity,payload,clinic_id,_deleted)
        select $1,'r-'||i,'records',jsonb_build_object('patient_id','id-'||(1+(i%5000)),
          'date','2025-01-01','notes',repeat('x',128)), 'A',false
        from generate_series(1,50000) i`,[tenant]);
      await db.exec('analyze public.sync_rows');
      const beforeSql = "select id,payload,clinic_id from public.sync_rows where user_id=$1 and entity='patients' and not _deleted";
      const afterSql = 'select * from public.list_thin_patients_v1(null,null,null,null,20)';
      const measure = async (sql,args=[])=>{
        const start=performance.now();
        const rows=(await db.query(sql,args)).rows;
        return {rows:rows.length,bytes:Buffer.byteLength(JSON.stringify(rows)),ms:+(performance.now()-start).toFixed(2)};
      };
      // Warm both routes, then measure one single request for full-registry JSON
      // versus one thin page. The former is a synthetic comparator, not a
      // captured previous app trace; no device or real network is involved.
      await measure(beforeSql,[tenant]); await measure(afterSql);
      const full=await measure(beforeSql,[tenant]); const thin=await measure(afterSql);
      assert.equal(full.rows,5000); assert.equal(thin.rows,20);
      assert.ok(thin.bytes < full.bytes/100);
      console.log(JSON.stringify({benchmark:'synthetic full registry projection versus thin first page',patients:5000,clinicalRows:50000,
        full,thin,bytesReductionPct:+((1-thin.bytes/full.bytes)*100).toFixed(3)}));
      // Inspect the inner indexed registry keyset, since EXPLAIN on a PL/pgSQL
      // wrapper only reports a Function Scan, not its nested plan.
      const plan=(await db.query(`explain (analyze, buffers, format json)
        select s.id, s.payload->>'name' from public.sync_rows s
        where s.user_id=$1 and s.entity='patients' and not s._deleted
          and public.norm_name(s.payload->>'name')<>''
        order by public.norm_name(s.payload->>'name') collate "C", s.id collate "C" limit 20`,[tenant])).rows[0]['QUERY PLAN'][0];
      const indexName='idx_sync_rows_live_patient_directory_name';
      assert.ok(JSON.stringify(plan).includes(indexName));
      console.log(JSON.stringify({benchmark:'inner registry keyset plan',index:indexName,executionMs:plan['Execution Time'],actualRows:plan.Plan['Actual Rows']}));

    }

  } finally { await db.close(); }
})().catch(error => {console.error(error);process.exitCode=1;});
