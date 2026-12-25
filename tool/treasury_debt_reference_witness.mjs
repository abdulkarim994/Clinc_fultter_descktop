// Run with PGLITE_MODULE=/absolute/path/to/@electric-sql/pglite/dist/index.js
// from the repo. Only a synthetic, disposable PGlite database is used.
import fs from 'node:fs/promises';
import assert from 'node:assert/strict';
if (!process.env.PGLITE_MODULE) throw new Error('Set PGLITE_MODULE to a local installed module');
const { PGlite } = await import(process.env.PGLITE_MODULE);
const db = new PGlite();
const migration = new URL('../supabase/migrations/20261225044930_money_scoped_debt_references.sql', import.meta.url);
try {
  // This mock verifies the new RPC's use of the existing membership projection.
  // It is not an end-to-end proof of the production view's internal policies.
  await db.exec(`
    create role anon; create role authenticated;
    create schema auth; create schema app_private;
    create table public.sync_rows(
      user_id uuid not null, entity text not null, id text not null,
      payload jsonb not null, clinic_id text, _hlc text, _deleted boolean default false,
      _origin text, server_seq bigint, updated_at timestamptz, txid bigint,
      primary key(user_id,entity,id)
    );
    create function auth.uid() returns uuid language sql stable as
      $$select nullif(current_setting('test.uid',true),'')::uuid$$;
    create function app_private.my_tenant() returns uuid language sql stable as
      $$select nullif(current_setting('test.tenant',true),'')::uuid$$;
    create function app_private.require_finance() returns void language plpgsql stable as
      $$begin if current_setting('test.finance',true) is distinct from 'true' then
        raise exception 'finance_forbidden'; end if; end$$;
    create view public.member_sync_rows with (security_barrier=true) as
      select user_id,entity,id,payload-'private',clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid
      from public.sync_rows where user_id=app_private.my_tenant() and
        clinic_id=current_setting('test.clinic',true);
    insert into public.sync_rows(user_id, entity,id,payload,clinic_id,_deleted)
      values
      ('00000000-0000-0000-0000-000000000001','debts','linked-1','{"prostheticId":"case-1","private":"redacted"}','A',false),
      ('00000000-0000-0000-0000-000000000001','debts','linked-2','{"prostheticId":"case-1"}','A',true),
      ('00000000-0000-0000-0000-000000000001','debts','not-visible','{"prostheticId":"case-1"}','B',false),
      ('00000000-0000-0000-0000-000000000002','debts','other-tenant','{"prostheticId":"case-1"}','A',false),
      ('00000000-0000-0000-0000-000000000001','records','not-debt','{"prostheticId":"case-1"}','A',false);
    insert into public.sync_rows(user_id, entity,id,payload,clinic_id)
      select '00000000-0000-0000-0000-000000000001','debts','noise-'||g,
        jsonb_build_object('prostheticId','irrelevant-'||g),'A' from generate_series(1,12000) g;
    set test.uid='00000000-0000-0000-0000-000000000001';
    set test.tenant='00000000-0000-0000-0000-000000000001';
    set test.finance='true'; set test.clinic='A';
  `);
  await db.exec(await fs.readFile(migration,'utf8'));
  await db.exec('analyze public.sync_rows');
  const fetch = async (debt, pros, after=null, limit=200) =>
    (await db.query('select * from public.fetch_money_debt_references($1::text[],$2::text[],$3,$4)',
      [debt,pros,after,limit])).rows;
  const first=await fetch(['linked-1','not-visible','other-tenant'],['case-1'],null,1);
  assert.deepEqual(first.map(r=>r.id),['linked-1']);
  assert.equal(first[0].payload.private,undefined);
  const second=await fetch(['linked-1','not-visible','other-tenant'],['case-1'],first[0].id,1);
  assert.deepEqual(second.map(r=>r.id),['linked-2']);
  assert.equal(second[0]._deleted,true);
  assert.equal((await fetch(['linked-1'],['case-1'],'linked-2')).length,0);
  assert.equal((await fetch([],[])).length,0);
  assert.equal((await fetch(['missing'],[])).length,0);
  await assert.rejects(fetch(Array.from({length:101},(_,i)=>String(i)),[]),/batch_exceeded/);
  const plan=(await db.query(`explain (analyze,buffers) select id from public.sync_rows
      where user_id='00000000-0000-0000-0000-000000000001' and entity='debts'
      and payload->>'prostheticId'='case-1'`)).rows.map(r=>r['QUERY PLAN']).join('\n');
  assert.match(plan,/idx_sync_rows_debts_prosthetic_ref/);
  await db.exec("set test.finance='false'");
  await assert.rejects(fetch(['linked-1'],[]),/finance_forbidden/);
  await db.exec("set test.finance='true';set test.uid=''");
  await assert.rejects(fetch(['linked-1'],[]),/not_authenticated/);
  await db.exec("set test.uid='00000000-0000-0000-0000-000000000001';set test.tenant=''");
  await assert.rejects(fetch(['linked-1'],[]),/membership_revoked/);
  const grants=(await db.query(`select has_function_privilege('anon',
    'public.fetch_money_debt_references(text[],text[],text,integer)','execute') as anon_can,
    has_function_privilege('authenticated',
      'public.fetch_money_debt_references(text[],text[],text,integer)','execute') as auth_can`)).rows[0];
  assert.equal(grants.anon_can,false);assert.equal(grants.auth_can,true);
  const rollback=new URL('../supabase/rollback/20261225044930_money_scoped_debt_references.sql', import.meta.url);
  await db.exec(await fs.readFile(rollback,'utf8'));
  assert.equal((await db.query("select to_regprocedure('public.fetch_money_debt_references(text[],text[],text,integer)') is null as removed")).rows[0].removed,true);
  console.log('PASS: exact scope, no unrelated rows, stable cursor, tombstones, projection, authorization, 100-key cap, rollback');
  console.log('Local synthetic 12,005-row lookup plan:\n'+plan);
} finally {await db.close();}
