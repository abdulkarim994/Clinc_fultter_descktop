// Exhaustive old/new v2 rank comparison through actual member security-barrier view.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {PGlite} = require('@electric-sql/pglite');
const {pg_trgm} = require('@electric-sql/pglite/contrib/pg_trgm');
const read = f => fs.readFileSync(path.join(__dirname,'..',f),'utf8');
const tenant='00000000-0000-0000-0000-000000000001';
const member='00000000-0000-0000-0000-000000000002';
const other='00000000-0000-0000-0000-000000000003';
const migration='supabase/migrations/20261225044824_patient_search_ranked_keyset.sql';
(async()=>{
 const db=new PGlite({extensions:{pg_trgm}});
 try{
  await db.exec(`create schema extensions; create extension pg_trgm with schema extensions;
   create role anon; create role authenticated; create schema auth; create schema app_private;
   create function auth.uid() returns uuid language sql stable as $$
     select case when current_setting('test.role',true)='anon' then null::uuid
       when current_setting('test.role',true) in ('clinic','admin','booking') then '${member}'::uuid
       else '${tenant}'::uuid end$$;
   create function app_private.my_tenant() returns uuid language sql stable as $$
     select case when auth.uid() is null then null::uuid else '${tenant}'::uuid end$$;
   create function app_private.my_clinics() returns text[] language sql stable as $$
     select case when current_setting('test.role',true) in ('clinic','booking') then array['A']::text[] else null::text[] end$$;
   create function app_private.member_has_permission(text) returns boolean language sql stable as $$select current_setting('test.role',true) is distinct from 'booking'$$;
   create table public.sync_rows(user_id uuid, entity text,id text,clinic_id text,payload jsonb,_deleted boolean,
     _hlc text,_origin text,server_seq bigint,updated_at timestamptz,txid bigint,
     primary key(user_id,entity,id));`);
  const norm=read('supabase/migrations/0133_speed_scale_audit_fixes.sql');
  await db.exec(norm.slice(norm.indexOf('create or replace function public.norm_name('),norm.indexOf('revoke all on function public.norm_name(text)')));
  const base=read('supabase/migrations/0110_search_patients_v2.sql');
  const start=base.indexOf('create function public.norm_phone(');
  await db.exec(base.slice(start,base.indexOf('$fn$;',start)));
  const rls=read('supabase/migrations/0143_enforce_clinic_member_permissions.sql');
  await db.exec(rls.slice(rls.indexOf('create or replace function app_private.can_see_row('),
    rls.indexOf('-- RLS filters rows')));
  const view=read('supabase/migrations/0146_rls_owner_fast_path.sql');
  await db.exec(view.slice(view.indexOf('create or replace view public.member_sync_rows')));
  await db.exec('grant select on public.member_sync_rows to authenticated');
  await db.exec(read(migration));
  const old=read(migration);
  const startOld=old.indexOf('CREATE OR REPLACE FUNCTION public.search_patients_v2');
  const endOld=old.length;
  await db.exec(old.slice(startOld,endOld).replaceAll('search_patients_v2','search_patients_v2_before'));
  await db.exec(read('supabase/migrations/20261225131000_patient_default_search_single_rank.sql'));
  const put=(id,name,clinic='A',{entity='patients',patient_id=null,deleted=false,user=tenant,phone='',file_code=''}={})=>
   db.query('insert into sync_rows(user_id,entity,id,clinic_id,payload,_deleted) values($1,$2,$3,$4,$5,$6)',
     [user,entity,id,clinic,JSON.stringify({name,patient_id,phone,file_code,secret:'PRIVATE'}),deleted]);
  for(let i=0;i<45;i++){
   await put('a-hidden-'+String(i).padStart(3,'0'),'محمّد علي','B');
   await put('z-visible-'+String(i).padStart(3,'0'),'محمد علي','A');
  }
  await put('b-linked','مُحَمَّد علي','B',{phone:'0911234567',file_code:'F221'});
  await put('record-link','old name','A',{entity:'records',patient_id:'b-linked'});
  await put('b-stale','محمد علي','B');
  await put('stale-link','old name','A',{entity:'records',patient_id:'b-stale',deleted:true});
  await put('b-name-only','محمد علي','B');
  await put('name-only','محمد علي','A',{entity:'records'});
  await put('foreign','محمد علي','A',{user:other});
  await put('deleted','محمد علي','A',{deleted:true});
  await put('prefix','محمد علي خالد','A');
  await put('reordered','علي محمد','A');
  await put('contains','سالممحمد علي','A');
  await put('no-home','مريم حسن',null);
  await put('no-home-link','old name','A',{entity:'records',patient_id:'no-home'});
  let comparedPages=0;
  const page=async(q,clinic=null,allowed=null,after=null,limit=20)=>{
    const args=[q,after?.bucket??null,after?.sort_key??null,after?.id??null,limit];
    const before=(await db.query('select * from public.search_patients_v2_before($1,$2,$3,$4,$5)',args)).rows;
    const afterRows=(await db.query('select * from public.search_patients_v2($1,$2,$3,$4,$5)',args)).rows;
    assert.deepEqual(afterRows,before,'exact old/new page '+q+' '+JSON.stringify(after));
    comparedPages++;
    return afterRows;
  };
  const collect=async(q,clinic,allowed,limit=20)=>{
    const rows=[];let after=null;
    for(let i=0;;i++){
      const p=await page(q,clinic,allowed,after,limit);
      assert.ok(p.length<=limit);
      rows.push(...p);
      if(p.length<limit) break;
      after=p.at(-1);
      assert.ok(i<500,'cursor did not exhaust');
    }
    assert.equal(new Set(rows.map(r=>r.id)).size,rows.length);
    assert.ok(rows.every(r=>Object.keys(r).sort().join(',')==='bucket,clinic_id,file_code,id,name,sort_key'));
    return rows;
  };
  const owner=await collect('محمد علي','A',null);
  assert.equal(owner.filter(r=>r.bucket===0).length,93);
  assert.equal(owner.find(r=>r.id==='b-linked').clinic_id,'B');
  assert.ok(owner.some(r=>r.id==='b-linked'));
  assert.ok(!owner.some(r=>/foreign|deleted/.test(r.id)));
  assert.ok(owner.findIndex(r=>r.id==='prefix')<owner.findIndex(r=>r.id==='reordered'));
  assert.ok(owner.findIndex(r=>r.id==='reordered')<owner.findIndex(r=>r.id==='contains'));
  assert.equal((await page('٠٩١١٢٣٤٥٦٧','A'))[0].id,'b-linked');
  assert.equal((await page('f221','A'))[0].id,'b-linked');
  assert.equal((await page('مريم حسن'))[0].clinic_id,''); // v2 never resolves a linked clinic
  // Exhaust the same rank sequence with multiple boundary sizes.
  for(const n of [7,21,50]) assert.deepEqual(await collect('محمد علي','A',null,n),owner);
  assert.ok((await collect('علي محمد','A',null,7)).some(r=>r.id==='reordered'));
  assert.ok((await collect('محمذ علي','A',null,7)).length>0);
  assert.equal((await collect('٠٩١١٢٣٤','A',null,1))[0].id,'b-linked');
  assert.equal((await collect('f22','A',null,1))[0].id,'b-linked');
  await put('literal-percent','اسم % خاص','A');
  await put('literal-underscore','اسم _ خاص','A');
  assert.ok((await collect('% خاص','A',null,1)).some(r=>r.id==='literal-percent'));
  assert.ok((await collect('_ خاص','A',null,1)).some(r=>r.id==='literal-underscore'));
  await db.exec(`insert into public.sync_rows(user_id,entity,id,clinic_id,payload,_deleted)
    select '${tenant}'::uuid,'patients','fuzzy-'||lpad(i::text,4,'0'),'A',
      jsonb_build_object('name','احمب'),false from generate_series(1,245) i;`);
  const fuzzy=await collect('إحمد','A',null,20);
  assert.equal(fuzzy.filter(r=>r.id.startsWith('fuzzy-')).length,245);
  assert.equal(new Set(fuzzy.map(r=>r.id)).size,fuzzy.length);
  await db.exec("select set_config('test.role','clinic',false)");
  const clinicRows=await collect('محمد علي',null,null);
  assert.equal(clinicRows.filter(r=>r.bucket===0).length,46);
  assert.equal(clinicRows.find(r=>r.id==='b-linked').clinic_id,'B');
  assert.ok(!clinicRows.some(r=>/hidden|stale|name-only|foreign|deleted/.test(r.id)));
  await db.exec("select set_config('test.role','booking',false)");
  const booking=await collect('محمد علي',null,null);
  assert.ok(!booking.some(r=>r.id==='b-linked'));
  await db.exec("select set_config('test.role','admin',false)");
  const adminGlobal=await collect('محمد علي',null,null);
  assert.deepEqual(adminGlobal,owner);
  assert.ok(adminGlobal.some(r=>r.id.startsWith('a-hidden')));
  await db.exec("select set_config('test.role','anon',false)");
  assert.deepEqual(await page('محمد علي'),[]);
  const acl=(await db.query(`select
    has_function_privilege('anon','public.search_patients_v2(text,integer,text,text,integer)','execute') as anon,
    has_function_privilege('authenticated','public.search_patients_v2(text,integer,text,text,integer)','execute') as authenticated`)).rows;
  assert.deepEqual(acl,[{anon:false,authenticated:true}]);
  await db.exec(read('supabase/rollback/20261225131000_patient_default_search_single_rank.sql'));
  assert.deepEqual(await page('محمد علي','A'),[]);
  await db.exec(read('supabase/migrations/20261225131000_patient_default_search_single_rank.sql'));

  assert.equal((await db.query("select to_regprocedure('public.search_patients_v2(text,integer,text,text,integer)') is not null as preserved")).rows[0].preserved,true);
  await db.exec(read(migration));
  console.log(JSON.stringify({passed:true,ownerCount:owner.length,exactMatches:93,adminCount:adminGlobal.length,roles:4,acl:true,rollback:true,comparedPages,fuzzyUnique:245}));
 }finally{await db.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
