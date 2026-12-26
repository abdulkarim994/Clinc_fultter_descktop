// Local synthetic fixture. Run with Node 22+ and an external runtime:
// npm install --prefix /tmp/clinic-pg @electric-sql/pglite@0.6.4
// node supabase/tests/run_clinic_startup_local.mjs /tmp/clinic-pg
// Tests both SQL bodies with a simulated membership projection and two tenants.
import { resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
const { PGlite } = await import(pathToFileURL(resolve(process.argv[2],
  'node_modules/@electric-sql/pglite/dist/index.js')).href)
function migration(mode) {
  const dir = mode === 'before' ? 'rollback' : 'migrations'
  return fs.readFileSync(new URL(`../${dir}/20261226103540_clinic_owner_startup_queries.sql`, import.meta.url),'utf8')
}
import fs from 'node:fs'
import assert from 'node:assert/strict'
let db = new PGlite()
let a='10000000-0000-0000-0000-000000000001',b='10000000-0000-0000-0000-000000000002'
await db.exec(`
create schema auth; create schema app_private;
create function auth.uid() returns uuid stable language sql as $$select nullif(current_setting('test.actor'),'')::uuid$$;
create function app_private.my_tenant() returns uuid stable language sql as $$select case when current_setting('test.kind')!='revoked' then '${a}'::uuid end$$;
create function app_private.my_clinics() returns text[] stable language sql as $$select case when current_setting('test.kind')='staff' then array['one'] end$$;
create function app_private.can_see_row(text,text,text,jsonb) returns boolean stable language sql as $$select $3='one'$$;
create function public.debt_is_open(jsonb) returns boolean immutable language sql as $$select ($1->>'open')='yes'$$;
create table public.sync_rows(user_id uuid,entity text,id text,payload jsonb not null,clinic_id text,_hlc text,_deleted boolean,_origin text,server_seq bigint,updated_at timestamptz,txid bigint, primary key(user_id,entity,id));
create index sync_delta on sync_rows(user_id,txid,server_seq);
create index sync_date on sync_rows(user_id,entity,((payload->>'date') collate "C"),id) where not _deleted and payload->>'date' is not null;
create table archive_horizon(user_id uuid,max_archived_txid bigint);
create table device_sync_state(user_id uuid,cursor_txid bigint,last_seen_at timestamptz);
insert into device_sync_state values ('${a}',8,now());
create view public.member_sync_rows with(security_barrier=true) as
select user_id,entity,id,case when (select app_private.my_clinics()) is null then coalesce(payload,'{}'::jsonb) else payload-'private' end payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid from public.sync_rows where user_id=(select app_private.my_tenant()) and ((select app_private.my_clinics()) is null or app_private.can_see_row(entity,id,clinic_id,payload));
insert into sync_rows select '${a}',e,i::text,jsonb_build_object('private',true,'name','سلمى','patient_id',i,'date',case when i%10=0 then null when i%3=0 then '2026-12-15' else '2025-05-12' end,'open','yes','debtId',i::text,'prostheticId',i::text,'file_code',i::text),case when i%2=0 then 'two' else 'one' end,'hlc',i=5,'test',row_number() over(),now(),i from unnest(array['settings','employees','patients','records','debts','expenses','appointments','queue_patients','prosthetics','xrays']) e cross join generate_series(1,20) i;
insert into sync_rows select '${b}',entity,id,payload,clinic_id,_hlc,_deleted,_origin,server_seq,updated_at,txid from sync_rows;
set test.actor='${a}'; set test.kind='owner';
`)
async function read(q){return (await db.query('select '+q+' as r')).rows[0].r}
async function compare(){
 let out=[]
 for(let k of ['owner','staff','delegated','revoked']){
  await db.exec(`set test.kind='${k}'; set test.actor='${k==='owner'?a:b}'`)
  for(let i=0;i<14;i++){
   let x=await read(`bootstrap_window('2026-12-01',${i},null,null,null,4)`)
   delete x.high_water
   out.push(x)
   for(const row of x.rows) {
    assert.equal(row.user_id,a)
    if(k==='staff'){assert.equal(row.clinic_id,'one');assert(!row.payload.private)}
    assert.notEqual(k,'revoked')
   }
   if (x.next?.phase===i) out.push(await read(`bootstrap_window('2026-12-01',${i},'${x.next.a}','${x.next.b}',100,4)`))
  }
  for(let p of ['0,null,0,100,10','1,2,31,15,12','12,9,17,15,12'])out.push(await read('pull_changes_v2('+p+')'))
 }
 return out
}
try{
 await db.exec(migration('before'))
 let old=await compare()
 await db.exec(migration('after'))
 let next=await compare(); assert.deepEqual(next,old);console.log('Equivalent responses:',old.length)
 await db.exec(`set test.actor='${a}'; set test.kind='owner';
 insert into sync_rows select '${a}','records','rec-'||i,jsonb_build_object('patient_id',i,'date',case when i%90=0 then '2026-12-01' else '2024-03-01' end),'one','hlc',false,'test',200+i,now(),200+i from generate_series(1,90000) i; analyze sync_rows;`)
 const samples = new Map()
 for(let mode of ['before','after']){
  await db.exec(migration(mode))
  for(let q of ["bootstrap_window('2026-12-01',1)","bootstrap_window('2026-12-01',3)","pull_changes_v2(89900,null,0,100000,500)"]){
   const baseline = await read(q)
   if (mode === 'before') samples.set(q, baseline.rows)
   else assert.deepEqual(baseline.rows, samples.get(q))
   const times = []
   for(let i=0; i<5; i++) {
    const t=performance.now()
    await read(q)
    times.push(performance.now()-t)
   }
   console.log(mode,q,baseline.rows.length,'rows, median',times.sort((a,b)=>a-b)[2].toFixed(1)+'ms')
  }
 }
} catch(e){ console.error(e.message?.slice(0,500),e.where?.slice(0,600));process.exitCode=1 }
await db.close()
