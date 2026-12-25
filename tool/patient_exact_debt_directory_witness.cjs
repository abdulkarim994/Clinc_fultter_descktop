// Disposable synthetic fixture. No external database or patient data.
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const {PGlite}=require('@electric-sql/pglite');
const read=f=>fs.readFileSync(path.join(__dirname,'..',f),'utf8');
const tenant='00000000-0000-0000-0000-000000000001';
const member='00000000-0000-0000-0000-000000000002';
const other='00000000-0000-0000-0000-000000000003';
const migration='supabase/migrations/20261225120500_patient_exact_debt_directory.sql';
(async()=>{
 const db=new PGlite();
 try{
  await db.exec(`create role anon; create role authenticated; create schema auth; create schema app_private;
    create function auth.uid() returns uuid language sql stable as $$
      select case when current_setting('test.role',true)='anon' then null::uuid
       when current_setting('test.role',true) in ('clinic','admin','booking') then '${member}'::uuid
       else '${tenant}'::uuid end$$;
    create function app_private.my_tenant() returns uuid language sql stable as $$
      select case when auth.uid() is null then null::uuid else '${tenant}'::uuid end$$;
    create function app_private.my_clinics() returns text[] language sql stable as $$
      select case when current_setting('test.role',true) in ('clinic','booking') then array['A']::text[] else null::text[] end$$;
    create function app_private.member_has_permission(text) returns boolean language sql stable as $$
      select current_setting('test.role',true) is distinct from 'booking' $$;
    create table public.sync_rows(user_id uuid,entity text,id text,clinic_id text,payload jsonb,_deleted boolean,
      primary key(user_id,entity,id));`);
  const norm=read('supabase/migrations/0133_speed_scale_audit_fixes.sql');
  await db.exec(norm.slice(norm.indexOf('create or replace function public.norm_name('),
    norm.indexOf('revoke all on function public.norm_name(text)')));
  const helpers=read('supabase/migrations/0132_money_month_compute.sql');
  await db.exec(helpers.slice(helpers.indexOf('create or replace function app_private.m_truthy('),
    helpers.indexOf('-- jsNumber')));
  const cents=read('supabase/migrations/20261225051433_patient_exact_view_summary.sql');
  await db.exec(cents.slice(cents.indexOf('create or replace function app_private.patient_exact_cents('),
    cents.indexOf('revoke all on function app_private.patient_exact_cents')));
  const rls=read('supabase/migrations/0143_enforce_clinic_member_permissions.sql');
  await db.exec(rls.slice(rls.indexOf('create or replace function app_private.can_see_row('),
    rls.indexOf('create or replace function app_private.can_write_row(')));
  await db.exec(`create index idx_registry on sync_rows(user_id,(public.norm_name(payload->>'name') collate "C"),(id collate "C"))
    where entity='patients' and not _deleted;
    create index idx_key on sync_rows(user_id,entity,(nullif(btrim(payload->>'patient_id'),'')),id)
    where not _deleted;`);
  await db.exec(read(migration));
  const put=(entity,id,clinic,payload,{deleted=false,user=tenant}={})=>db.query(
    'insert into sync_rows values($1,$2,$3,$4,$5,$6)',[user,entity,id,clinic,JSON.stringify(payload),deleted]);
  const patient=(id,name='أَحمد علي',clinic='A',opts)=>put('patients',id,clinic,{name,file_code:'X',secret:'PRIVATE'},opts);
  const debt=(id,pid,clinic='A',extra={},opts)=>put('debts',id,clinic,{
    patient_id:pid,patient_name:'أحمد علي',total:'100.00',paidAmount:'20.00',remaining:'80.00',
    installments:[{amount:'20.00'},{amount:'50.00',_deleted:true}],status:'partial',secret:'PRIVATE',...extra
  },opts);
  for(let i=0;i<45;i++){
    const id='p'+String(i).padStart(3,'0');
    await patient(id);
    await debt('d'+id,id);
  }
  await debt('d-duplicate','p000'); // exact identity still appears once
  await patient('object-name',{nested:'PRIVATE'});await debt('d-object-name','object-name');
  await db.exec("update sync_rows set payload=jsonb_set(payload,'{file_code}','{\"nested\":\"PRIVATE\"}'::jsonb) where entity='patients' and id='p000'");
  await patient('shared','مريم حسن','B');
  await debt('d-shared','shared','A');
  await debt('d-shared-B','shared','B');
  for(const [id,extra] of [
    ['bad-arithmetic',{remaining:'79.00'}],
    ['bad-installments',{installments:[{amount:'10.00'}]}],
    ['bad-status',{status:'paid'}],
    ['paid',{paidAmount:'100.00',remaining:'0.00',installments:[{amount:'100.00'}],status:'paid'}],
    ['one-cent',{paidAmount:'99.99',remaining:'0.01',installments:[{amount:'99.99'}]}],
    ['malformed',{remaining:'x'}],
    ['missing-paid-history',{installments:null}],
  ]){
    await patient(id);await debt('d-'+id,id,'A',extra);
  }
  await patient('no-id');await debt('d-no-id',null);
  await patient('other-clinic');await debt('d-other-clinic','other-clinic','B');
  await patient('deleted-debt');await debt('d-deleted','deleted-debt','A',{}, {deleted:true});
  await patient('foreign');await debt('d-foreign','foreign','A',{}, {user:other});
  await patient('foreign-registry','أحمد علي','A',{user:other});await debt('d-foreign-registry','foreign-registry');
  const page=async(clinic=null,allowed=null,after=null,limit=20)=>(await db.query(
    'select * from public.list_patients_exact_debt_v1($1,$2,$3,$4,$5)',
    [clinic,allowed,after?.sort_key??null,after?.id??null,limit])).rows;
  const collect=async(clinic,allowed)=>{
    const rows=[];let cursor=null;const pages=[];
    for(let i=0;i<10;i++){
      const p=await page(clinic,allowed,cursor,99);
      assert.ok(p.length<=20);pages.push(p.length);rows.push(...p);
      if(p.length<20)break;cursor=p.at(-1);
    }
    assert.equal(new Set(rows.map(r=>r.id)).size,rows.length);
    assert.ok(rows.every(r=>Object.keys(r).sort().join(',')==='clinic_id,file_code,id,name,sort_key'));
    return {rows,pages};
  };
  const owner=await collect('A',null);
  assert.deepEqual(owner.pages,[20,20,6]);
  assert.equal(owner.rows.length,46);
  assert.equal(owner.rows.find(r=>r.id==='p000').file_code,'');
  assert.ok(!JSON.stringify(owner.rows).includes('PRIVATE'));
  assert.equal(owner.rows.at(-1).id,'shared');
  assert.ok(owner.rows.every(r=>r.clinic_id==='A'));
  assert.ok(owner.rows.every(r=>/^p\d+$/.test(r.id)||r.id==='shared'));
  await db.exec("select set_config('test.role','clinic',false)");
  assert.deepEqual(await collect(null,null),owner);
  assert.deepEqual(await page('B',['B']),[]);
  assert.deepEqual(await page(null,[]),[]);
  await db.exec("select set_config('test.role','admin',false)");
  assert.deepEqual(await collect('A',['A']),owner);
  assert.ok((await collect(null,null)).rows.some(r=>r.id==='other-clinic'));
  await db.exec("select set_config('test.role','booking',false)");
  await assert.rejects(page(),/patient_debt_filter_forbidden/);
  await db.exec("select set_config('test.role','anon',false)");
  await assert.rejects(page(),/authentication_required/);
  const acl=(await db.query(`select
    has_function_privilege('anon','public.list_patients_exact_debt_v1(text,text[],text,text,integer)','execute') as anon,
    has_function_privilege('authenticated','public.list_patients_exact_debt_v1(text,text[],text,text,integer)','execute') as authenticated`)).rows;
  assert.deepEqual(acl,[{anon:false,authenticated:true}]);
  await db.exec(read('supabase/rollback/20261225120500_patient_exact_debt_directory.sql'));
  assert.equal((await db.query("select to_regprocedure('public.list_patients_exact_debt_v1(text,text[],text,text,integer)') is null as gone")).rows[0].gone,true);
  await db.exec(read(migration));
  console.log(JSON.stringify({passed:true,pages:owner.pages,unique:46,roles:4,acl:true,rollback:true,strictCents:true}));
 }finally{await db.close();}
})().catch(e=>{console.error(e);process.exitCode=1;});
