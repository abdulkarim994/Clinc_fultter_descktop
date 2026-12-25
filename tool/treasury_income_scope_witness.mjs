// Disposable local SQL fixture, not production. Set PGLITE_MODULE as in the
// debt-reference witness. Existing membership view represented by a mock.
import fs from 'node:fs/promises';
import assert from 'node:assert/strict';
if (!process.env.PGLITE_MODULE) throw Error('Set PGLITE_MODULE');
const {PGlite}=await import(process.env.PGLITE_MODULE);
const db=new PGlite();
try {
  await db.exec(`
    create role anon;create role authenticated;
    create schema auth;create schema app_private;
    create table public.sync_rows(
      user_id uuid,entity text,id text,payload jsonb,clinic_id text,_hlc text,
      _deleted boolean default false,_origin text,server_seq bigint,
      updated_at timestamptz,txid bigint,primary key(user_id,entity,id));
    create function auth.uid() returns uuid language sql stable as
      $$select nullif(current_setting('test.uid',true),'')::uuid$$;
    create function app_private.my_tenant() returns uuid language sql stable as
      $$select nullif(current_setting('test.tenant',true),'')::uuid$$;
    create function app_private.require_finance() returns void language plpgsql stable as
      $$begin if current_setting('test.finance',true) is distinct from 'true'
        then raise exception 'finance_forbidden'; end if; end$$;
    create function app_private.m_next_month(m text) returns text language sql immutable as
      $$select to_char((m||'-01')::date+interval '1 month','YYYY-MM')$$;
    create view public.member_sync_rows with(security_barrier=true) as
      select user_id,entity,id,payload-'private' as payload,clinic_id,_hlc,
        _deleted,_origin,server_seq,updated_at,txid from public.sync_rows
      where user_id=app_private.my_tenant() and clinic_id=current_setting('test.clinic',true);
    set test.uid='00000000-0000-0000-0000-000000000001';
    set test.tenant='00000000-0000-0000-0000-000000000001';
    set test.finance='true';set test.clinic='A';
    insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_deleted)
      values
      ('00000000-0000-0000-0000-000000000001','records','a1','{"isAnalysis":1,"date":"2026-12-31","incomeDate":"2027-01-01","amount":10.25,"private":"no"}','A',false),
      ('00000000-0000-0000-0000-000000000001','records','a2','{"isAnalysis":"true","date":"2026-12-31","incomeDate":"2027-01-02"}','A',true),
      ('00000000-0000-0000-0000-000000000001','records','same-month','{"isAnalysis":true,"date":"2027-01-01","incomeDate":"2027-01-02"}','A',false),
      ('00000000-0000-0000-0000-000000000001','records','normal-record','{"isAnalysis":false,"date":"2026-12-31","incomeDate":"2027-01-02"}','A',false),
      ('00000000-0000-0000-0000-000000000001','records','next-month','{"isAnalysis":true,"date":"2026-12-31","incomeDate":"2027-02-02"}','A',false),
      ('00000000-0000-0000-0000-000000000001','records','other-clinic','{"isAnalysis":true,"date":"2026-12-31","incomeDate":"2027-01-02"}','B',false),
      ('00000000-0000-0000-0000-000000000002','records','other-tenant','{"isAnalysis":true,"date":"2026-12-31","incomeDate":"2027-01-02"}','A',false);
    insert into public.sync_rows(user_id,entity,id,payload,clinic_id)
      select '00000000-0000-0000-0000-000000000001','records','noise-'||g,
      '{"isAnalysis":true,"date":"2026-11-05","incomeDate":"2026-12-04"}','A' from generate_series(1,12000)g;
  `);
  const migration=new URL('../supabase/migrations/20261225045258_money_cross_month_analysis_income.sql',import.meta.url);
  await db.exec(await fs.readFile(migration,'utf8'));
  await db.exec('analyze public.sync_rows');
  const fetch=async (month,after=null,limit=200)=>
    (await db.query('select * from public.fetch_money_analysis_income_month($1,$2,$3)',[month,after,limit])).rows;
  const a=await fetch('2027-01',null,1);
  assert.deepEqual(a.map(x=>x.id),['a1']);
  assert.equal(a[0].payload.private,undefined);
  const b=await fetch('2027-01',a[0].id,1);
  assert.deepEqual(b.map(x=>x.id),['a2']);
  assert.equal(b[0]._deleted,true);
  assert.deepEqual(await fetch('2027-01','a2'),[]);
  await assert.rejects(fetch('2027-13'),/invalid_month/);
  await db.exec("set test.finance='false'");
  await assert.rejects(fetch('2027-01'),/finance_forbidden/);
  await db.exec("set test.finance='true'");
  const grants=(await db.query(`select has_function_privilege('anon','public.fetch_money_analysis_income_month(text,text,integer)','execute') as anon_can,
    has_function_privilege('authenticated','public.fetch_money_analysis_income_month(text,text,integer)','execute') as auth_can`)).rows[0];
  assert.equal(grants.anon_can,false);assert.equal(grants.auth_can,true);
  const plan=(await db.query(`explain (analyze,buffers) select id from public.sync_rows
    where user_id='00000000-0000-0000-0000-000000000001'
    and entity='records' and payload->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb)
    and (payload->>'incomeDate') collate "C">='2027-01'
    and (payload->>'incomeDate') collate "C"<'2027-02'`)).rows.map(x=>x['QUERY PLAN']).join('\n');
  assert.match(plan,/idx_sync_rows_analysis_income_scope/);
  await db.exec(await fs.readFile(new URL('../supabase/rollback/20261225045258_money_cross_month_analysis_income.sql',import.meta.url),'utf8'));
  assert.equal((await db.query("select to_regprocedure('public.fetch_money_analysis_income_month(text,text,integer)') is null as removed")).rows[0].removed,true);
  console.log('PASS: cross-year effective date, exact scope, projection, permissions, bounded cursor, tombstones and rollback');
  console.log('Local synthetic 12,007-row analysis plan:\n'+plan);
}finally{await db.close();}
