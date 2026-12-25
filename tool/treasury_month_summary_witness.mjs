// Synthetic local PostgreSQL-compatible witness, no production data.
import fs from 'node:fs/promises';
import assert from 'node:assert/strict';
const {PGlite}=await import(process.env.PGLITE_MODULE);
const db=new PGlite();
const a='00000000-0000-0000-0000-000000000001', b='00000000-0000-0000-0000-000000000002';
try {
  await db.exec(`
    create role authenticated; create role anon;
    create schema auth;create schema app_private;
    create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb,clinic_id text,_deleted boolean default false,primary key(user_id,entity,id));
    create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('test.uid',true),'')::uuid$$;
    create function app_private.my_tenant() returns uuid language sql stable as $$select nullif(current_setting('test.tenant',true),'')::uuid$$;
    create function app_private.my_clinics() returns text[] language sql stable as $$select case when current_setting('test.clinic',true)='*' then null else array[current_setting('test.clinic',true)] end$$;
    create function app_private.can_see_row(e text,i text,c text,p jsonb) returns boolean language sql stable as $$select c=current_setting('test.clinic',true)$$;
    create function app_private.require_finance() returns void language plpgsql stable as $$begin if current_setting('test.finance',true) is distinct from 'true' then raise exception 'finance_forbidden';end if;end$$;
    set test.uid='${a}';set test.tenant='${a}';set test.finance='true';set test.clinic='A';
    create index dated on sync_rows (user_id,entity,((payload->>'date') collate "C"),id) where not _deleted;
    create index income on sync_rows (user_id,((payload->>'incomeDate') collate "C"),id) where entity='records' and not _deleted;
  `);
  const helpers=await fs.readFile(new URL('../supabase/migrations/0132_money_month_compute.sql',import.meta.url),'utf8');
  await db.exec(helpers.slice(helpers.indexOf('create or replace function app_private.m_ws'),helpers.indexOf('create or replace function app_private.money_month_core')));
  const jan='2027-01-01', dec='2026-12-30';
  const rows=[
    ['records','visit',{date:jan,clinic:'A',payment:' نقد ',amount:100.25}],
    ['records','visit-xfer',{date:jan,clinic:'A',payment:'تحويل',amount:20.50}],
    ['records','review',{date:jan,clinic:'A',service:' مراجعة ',payment:'كاش',amount:999}],
    ['records','new-debt',{date:jan,clinic:'A',isDebt:true,payment:'دين',amount:1000}],
    ['records','old-pd',{date:jan,clinic:'A',isDebtPayment:true,debtId:'old-pros',payment:'كاش',amount:25,_docAmount:25,_fullAmount:100.15}],
    ['records','old-reg',{date:jan,clinic:'A',isDebtPayment:true,debtId:'old-normal',payment:'تحويل',amount:15}],
    ['records','anal-old',{date:dec,incomeDate:jan,clinic:'A',isAnalysis:true,payment:'كاش',amount:17.29}],
    ['records','anal-same',{date:jan,incomeDate:jan,clinic:'A',isAnalysis:'true',payment:'تحويل',amount:12.71}],
    ['records','anal-no-income',{date:jan,clinic:'A',isAnalysis:1,payment:'نقدي',amount:10}],
    ['records','anal-later',{date:jan,incomeDate:'2027-02-01',clinic:'A',isAnalysis:true,payment:'كاش',amount:500}],
    ['records','other-clinic',{date:jan,clinic:'B',payment:'كاش',amount:10},'B'],
    ['records','other-tenant',{date:jan,clinic:'A',payment:'كاش',amount:9000},'A',b],
    ['records','deleted',{date:jan,clinic:'A',payment:'كاش',amount:5000},'A',a,true],
    ['debts','old-pros',{date:dec,clinic:'A',type:'prosthetic'}],
    ['debts','old-normal',{date:dec,clinic:'A',type:'normal'}],
    ['prosthetics','new-paid',{date:jan,clinic:'A',payment:'تحويل',total:200.25,doctorShare:40}],
    ['prosthetics','new-unpaid',{date:jan,clinic:'A',payment:'دين',total:500,isDebt:true}],
    ['expenses','cash-default',{date:jan,amount:3.12}],
    ['expenses','cash-blank',{date:jan,payment:' ',amount:4.13}],
    ['expenses','xfer',{date:jan,payment:'تحويل',amount:5.14}],
  ];
  for(const [entity,id,p,clinic='A',tenant=a,del=false] of rows) await db.query('insert into sync_rows values($1,$2,$3,$4,$5,$6)',[tenant,entity,id,JSON.stringify(p),clinic,del]);
  await db.exec(`insert into sync_rows(user_id,entity,id,payload,clinic_id)
   select '${a}','records','noise-'||g,'{"date":"2020-01-01","clinic":"A","amount":100000}', 'A' from generate_series(1,12000) g`);
  const migration='20261225045545_treasury_month_summary.sql';
  await db.exec(await fs.readFile(new URL('../supabase/migrations/'+migration,import.meta.url),'utf8'));
  const get=async(m)=>(await db.query('select treasury_month_summary($1) as s',[m])).rows[0].s;
  const expected={month:'2027-01',version:1,actor:a,tenant:a,allScope:false,clinicCash:10025,clinicXfer:3550,prosCash:10015,prosXfer:20025,analCash:2729,analXfer:1271,expCash:725,expXfer:514,clinics:{A:43615}};
  // Even an authenticated finance-enabled clinic member or delegated admin
  // cannot invoke the owner endpoint directly (the client parser is irrelevant).
  await assert.rejects(get('2027-01'),/treasury_owner_scope_required/);
  await db.exec(`set test.uid='${b}'`);
  await assert.rejects(get('2027-01'),/treasury_owner_scope_required/);
  await db.exec("set test.clinic='*'");
  await assert.rejects(get('2027-01'),/treasury_owner_scope_required/);
  await db.exec(`set test.uid='${a}'`);
  assert.deepEqual(await get('2027-01'),{...expected,allScope:true,clinicCash:11025,clinics:{A:43615,B:1000}});
  // SQLite's legacy numeric-prefix coercion is not identical to PostgreSQL.
  // A malformed historical expense must fail closed rather than show zero.
  await db.query('insert into sync_rows values($1,$2,$3,$4,$5,false)',[a,'expenses','legacy-malformed',JSON.stringify({date:jan,amount:'12abc'}),'A']);
  assert.equal(await get('2027-01'),null);
  await db.query('delete from sync_rows where id=$1',['legacy-malformed']);
  await db.exec("set test.finance='false'");
  await assert.rejects(get('2027-01'),/finance_forbidden/);
  await db.exec("set test.finance='true'");
  await assert.rejects(get('2027-13'),/invalid_month/);
  await db.exec("set test.tenant=''");
  await assert.rejects(get('2027-01'),/membership_revoked/);
  await db.exec(`set test.tenant='${a}';set test.uid=''`);
  await assert.rejects(get('2027-01'),/not_authenticated/);
  const grants=(await db.query(`select has_function_privilege('anon','public.treasury_month_summary(text)','execute') as anon_can,has_function_privilege('authenticated','public.treasury_month_summary(text)','execute') as auth_can`)).rows[0];
  assert.deepEqual(grants,{anon_can:false,auth_can:true});
  await db.exec(await fs.readFile(new URL('../supabase/rollback/'+migration,import.meta.url),'utf8'));
  assert.equal((await db.query("select to_regprocedure('treasury_month_summary(text)') is null as removed")).rows[0].removed,true);
  console.log('PASS: month-only treasury gross receipt (not doctor share), cash/transfer, effective dates, old debt payment, exclusion predicates, exact cents, owner-only authorization (restricted member and delegated admin denied), 12,020 synthetic rows and rollback.');
}finally {await db.close();}
