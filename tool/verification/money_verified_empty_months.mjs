const { PGlite } = await import(process.env.PGLITE_MODULE || '@electric-sql/pglite');
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
const db = new PGlite();
const root = new URL('../..', import.meta.url).pathname;
try {
  await db.exec(`create role anon;create role authenticated;create schema app_private; create schema auth; create table auth.users(id uuid); create table app_private.tenant_members(user_id uuid);
    create table public.sync_rows(user_id uuid,entity text,payload jsonb,_deleted boolean default false, id text default 'test', _origin text);
    create table app_private.money_month_close(tenant_id uuid,month text,clinic_key text,fields jsonb,doctor_pct numeric,closed_at timestamptz,revision int);
    create table app_private.money_close_queue(tenant_id uuid,month text,reason text,primary key(tenant_id,month));
    create table app_private.money_month_reopen(tenant_id uuid,month text,status text);
    create function app_private.require_finance() returns void language plpgsql as $$begin return;end$$;
    create function app_private.my_tenant() returns uuid language sql as $$select '11111111-1111-1111-1111-111111111111'::uuid$$;
    create function app_private.my_clinics() returns text[] language sql as $$select null::text[]$$;
    create function app_private.money_doctor_pct(uuid) returns numeric language sql as $$select 50::numeric$$;
    create function app_private.m_next_month(m text) returns text language sql immutable as $$select to_char((m||'-01')::date + interval '1 month','YYYY-MM')$$;
    create function app_private.money_month_core_v2(uuid,text,double precision) returns table(clinic_key text,fields jsonb) language sql as $$select '*'::text,'{}'::jsonb$$;
    insert into public.sync_rows(user_id,entity,payload,_deleted) values
      ('11111111-1111-1111-1111-111111111111','records','{"date":"2020-12-20","incomeDate":"2021-01-04","isAnalysis":1}',false),
      ('22222222-2222-2222-2222-222222222222','records','{"date":"2021-02-11"}',false),
      ('11111111-1111-1111-1111-111111111111','records','{"date":"2021-03-11"}',true);
  `);
  const migration=readFileSync(root+'/supabase/migrations/20261225044613_money_verified_empty_months.sql','utf8');
  await db.exec('begin;'+migration+'commit;');
  const rows=async(sql)=>(await db.query(sql)).rows;
  let r=await rows("select month,source,fields from public.get_money_months(array['2020-12','2021-01','2021-02','2021-03']) order by month");
  assert.deepEqual(r.map(x=>x.source),['unclosed','unclosed','empty','empty']);
  assert.equal(r[2].fields.empty_verified,true);
  assert.equal((await rows("select public.request_money_close(array['2020-12','2021-01','2021-02','2021-03']) as n"))[0].n,2);
  assert.equal((await rows("select public.request_money_close(array['2020-12','2021-01']) as n"))[0].n,0);
  assert.equal((await rows("select count(*)::int as n from public.get_money_year('2021')"))[0].n,12);
  assert.deepEqual((await rows("select app_private.money_close_cutoff_month('2027-01-05 02:59:59'::timestamp) as a,app_private.money_close_cutoff_month('2027-01-05 03:00'::timestamp) as b"))[0],{a:'2026-12',b:'2027-01'});
  assert.equal((await rows("select has_function_privilege('anon','public.get_money_months(text[])','execute') as allowed"))[0].allowed,false);
  assert.equal((await rows("select has_function_privilege('authenticated','app_private.money_verified_month_activity(uuid,text)','execute') as allowed"))[0].allowed,false);
  // A synthetic payload witness for the selected-month contract, NOT a
  // device/network benchmark: one tenant, 12 closed months, 3 clinic rows.
  await db.exec(`insert into app_private.money_month_close(tenant_id,month,clinic_key,fields,doctor_pct,revision)
    select '11111111-1111-1111-1111-111111111111', '2019-'||lpad(m::text,2,'0'), c,
      jsonb_build_object('report/grandTotal',1000,'report/doctorTotal',500,'report/clinicTotal',500),50,1
    from generate_series(1,12) m cross join unnest(array['*','c:A','c:B','c:C']) c;`);
  const yearRows=await rows("select * from public.get_money_year('2019')");
  const monthRows=await rows("select * from public.get_money_months(array['2019-06'])");
  assert.equal(yearRows.length,48); assert.equal(monthRows.length,4);
  console.log(JSON.stringify({syntheticPayload:{yearRows:yearRows.length,monthRows:monthRows.length,yearBytes:Buffer.byteLength(JSON.stringify(yearRows)),monthBytes:Buffer.byteLength(JSON.stringify(monthRows))}}));
  // Run the scheduled function twice and once more after a completed close.
  await db.exec(`insert into auth.users values ('11111111-1111-1111-1111-111111111111');
    insert into public.sync_rows(user_id,entity,payload,_deleted) values
    ('11111111-1111-1111-1111-111111111111','records',jsonb_build_object('date',to_char(now()-interval '1 month','YYYY-MM')||'-01'),false);`);
  assert.equal((await rows("select app_private.money_enqueue_previous_month() as n"))[0].n,1);
  assert.equal((await rows("select app_private.money_enqueue_previous_month() as n"))[0].n,0);
  await db.exec(`insert into app_private.money_month_close(tenant_id,month,clinic_key) select tenant_id,month,'*' from app_private.money_close_queue where reason='scheduled'; delete from app_private.money_close_queue where reason='scheduled';`);
  assert.equal((await rows("select app_private.money_enqueue_previous_month() as n"))[0].n,0);
  await db.exec("create or replace function app_private.my_clinics() returns text[] language sql as $$select array['clinic-A']::text[]$$;");
  assert.equal((await rows("select count(*)::int as n from public.get_money_months(array['2020-12','2021-02'])"))[0].n,0);
  await assert.rejects(db.query("select public.request_money_close(array['2020-12'])"), /finance_close_requires_account_scope/);
  await db.exec('begin;'+readFileSync(root+'/supabase/rollback/20261225044613_money_verified_empty_months.sql','utf8')+'commit;');
  assert.equal((await rows("select to_regprocedure('app_private.money_verified_month_activity(uuid,text)') IS NULL as removed"))[0].removed,true);
  console.log('PASS: exact migration compiled in disposable PGlite; cross-month income, tenant/deleted filtering, verified empties, idempotent close queue, 12-month coverage, January grace cutoff, EXECUTE ACL and rollback. Dependencies are stubbed, not full Supabase integration.');
} finally { await db.close(); }
