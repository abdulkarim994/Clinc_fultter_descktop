// Exhaustive old/new scoped rank keyset comparison, synthetic only.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {PGlite} = require('@electric-sql/pglite');
const {pg_trgm} = require('@electric-sql/pglite/contrib/pg_trgm');
const read = f => fs.readFileSync(path.join(__dirname,'..',f),'utf8');
const tenant='00000000-0000-0000-0000-000000000001';
const member='00000000-0000-0000-0000-000000000002';
const other='00000000-0000-0000-0000-000000000003';
const migration='supabase/migrations/20261225080000_patient_search_scoped_v3.sql';
(async()=>{
 const db=new PGlite({extensions:{pg_trgm}});
 try{
  await db.exec(`create schema extensions; create extension pg_trgm with schema extensions;
   create role anon; create role authenticated; create schema auth; create schema app_private;
   create function auth.uid() returns uuid language sql stable as $$
     select case when current_setting('test.role',true)='anon' then null::uuid
       when current_setting('test.role',true) in ('clinic','admin') then '${member}'::uuid
       else '${tenant}'::uuid end$$;
   create function app_private.my_tenant() returns uuid language sql stable as $$
     select case when auth.uid() is null then null::uuid else '${tenant}'::uuid end$$;
   create function app_private.my_clinics() returns text[] language sql stable as $$
     select case when current_setting('test.role',true)='clinic' then array['A']::text[] else null::text[] end$$;
   create function app_private.member_has_permission(text) returns boolean language sql stable as $$select true$$;
   create table public.sync_rows(user_id uuid, entity text,id text,clinic_id text,payload jsonb,_deleted boolean,
     primary key(user_id,entity,id));
   create view public.member_sync_rows as select * from public.sync_rows;`);
  const norm=read('supabase/migrations/0133_speed_scale_audit_fixes.sql');
  await db.exec(norm.slice(norm.indexOf('create or replace function public.norm_name('),norm.indexOf('revoke all on function public.norm_name(text)')));
  const base=read('supabase/migrations/0110_search_patients_v2.sql');
  const start=base.indexOf('create function public.norm_phone(');
  await db.exec(base.slice(start,base.indexOf('$fn$;',start)));
  const rls=read('supabase/migrations/0143_enforce_clinic_member_permissions.sql');
  await db.exec(rls.slice(rls.indexOf('create or replace function app_private.can_see_row('),
    rls.indexOf('create or replace function app_private.can_write_row(')));
  await db.exec(read('supabase/migrations/20261225044824_patient_search_ranked_keyset.sql'));
  await db.exec(read(migration));
  const old=read(migration);
  const startOld=old.indexOf('CREATE OR REPLACE FUNCTION public.search_patients_scoped_v3');
  const endOld=old.indexOf('notify pgrst',startOld);
  await db.exec(old.slice(startOld,endOld).replaceAll('search_patients_scoped_v3','search_patients_scoped_v3_before'));
  await db.exec(read('supabase/migrations/20261225122500_patient_scoped_search_single_rank.sql'));
  const put=(id,name,clinic='A',{entity='patients',patient_id=null,deleted=false,user=tenant,phone='',file_code=''}={})=>
   db.query('insert into sync_rows values($1,$2,$3,$4,$5,$6)',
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
    const args=[q,after?.bucket??null,after?.sort_key??null,after?.id??null,limit,clinic,allowed];
    const before=(await db.query('select * from public.search_patients_scoped_v3_before($1,$2,$3,$4,$5,$6,$7)',args)).rows;
    const afterRows=(await db.query('select * from public.search_patients_scoped_v3($1,$2,$3,$4,$5,$6,$7)',args)).rows;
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
  assert.equal(owner.filter(r=>r.bucket===0).length,46);
  assert.ok(owner.every(r=>r.clinic_id==='A'));
  assert.ok(owner.some(r=>r.id==='b-linked'));
  assert.ok(!owner.some(r=>/hidden|stale|name-only|foreign|deleted/.test(r.id)));
  assert.ok(owner.findIndex(r=>r.id==='prefix')<owner.findIndex(r=>r.id==='reordered'));
  assert.ok(owner.findIndex(r=>r.id==='reordered')<owner.findIndex(r=>r.id==='contains'));
  assert.equal((await page('٠٩١١٢٣٤٥٦٧','A'))[0].id,'b-linked');
  assert.equal((await page('f221','A'))[0].id,'b-linked');
  assert.equal((await page('مريم حسن'))[0].clinic_id,'A');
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
  assert.deepEqual(await collect('محمد علي',null,null),owner);
  assert.deepEqual(await page('محمد علي','B',['B']),[]);
  assert.deepEqual(await page('محمد علي',null,['B']),[]);
  assert.deepEqual(await page('محمد علي',null,[]),[]);
  await db.exec("select set_config('test.role','admin',false)");
  const admin=await collect('محمد علي','A',['A']);
  assert.deepEqual(admin,owner);
  const adminGlobal=await collect('محمد علي',null,null);
  assert.ok(adminGlobal.some(r=>r.id.startsWith('a-hidden')));
  await db.exec("select set_config('test.role','anon',false)");
  assert.deepEqual(await page('محمد علي'),[]);
  const acl=(await db.query(`select
    has_function_privilege('anon','public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[])','execute') as anon,
    has_function_privilege('authenticated','public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[])','execute') as authenticated,
    has_function_privilege('authenticated','app_private.patient_search_live_clinic_v3(uuid,text,text,text[])','execute') as helper`)).rows;
  assert.deepEqual(acl,[{anon:false,authenticated:true,helper:false}]);
  await db.exec(read('supabase/rollback/20261225122500_patient_scoped_search_single_rank.sql'));
  assert.deepEqual(await page('محمد علي','A'),[]);
  await db.exec(read('supabase/migrations/20261225122500_patient_scoped_search_single_rank.sql'));
  await db.exec(read('supabase/rollback/20261225080000_patient_search_scoped_v3.sql'));
  assert.equal((await db.query("select to_regprocedure('public.search_patients_v2(text,integer,text,text,integer)') is not null as preserved")).rows[0].preserved,true);
  await db.exec(read(migration));
  console.log(JSON.stringify({passed:true,ownerClinicCount:owner.length,exactMatches:46,adminCount:adminGlobal.length,roles:3,acl:true,rollback:true,comparedPages,fuzzyUnique:245}));
 }finally{await db.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
