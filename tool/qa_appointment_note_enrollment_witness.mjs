// Disposable synthetic PostgreSQL-compatible witness. No production calls.
// The row-revision trigger is modeled; live booking delivery is not exercised.
import fs from 'node:fs/promises';
import assert from 'node:assert/strict';
const {PGlite}=await import(process.env.PGLITE_MODULE);
const db=new PGlite();
const a='00000000-0000-0000-0000-000000000001',b='00000000-0000-0000-0000-000000000002';
try {
  await db.exec(`
    create role anon;create role authenticated;
    create schema auth;create schema app_private;
    create function auth.uid() returns uuid language sql stable as
      $$select nullif(current_setting('test.uid',true),'')::uuid$$;
    create function app_private.my_tenant() returns uuid language sql stable as
      $$select nullif(current_setting('test.tenant',true),'')::uuid$$;
    create function app_private.my_clinics() returns text[] language sql stable as
      $$select case when current_setting('test.scope',true)='*' then null else array['A'] end$$;
    create function app_private.member_has_permission(p text) returns boolean language sql stable as
      $$select current_setting('test.permission',true)='true'$$;
    create function app_private.write_license_state() returns text language plpgsql as
      $$begin if current_setting('test.license',true)='false' then raise exception 'license_forbidden';end if;return 'ok';end$$;
    create function public.clinic_readonly_set(p uuid) returns jsonb language sql stable as
      $$select case when current_setting('test.readonly',true)='true' then '["A"]'::jsonb else '[]'::jsonb end$$;
    create function public.hlc_clamp_future(h text) returns text language sql immutable as $$select h$$;
    create function public.hlc_is_newer(a text,b text) returns boolean language sql immutable as
      $$select split_part(a,':',1)::bigint>split_part(b,':',1)::bigint$$;
    create table public.sync_rows(user_id uuid,entity text,id text,clinic_id text,payload jsonb,
      _deleted boolean default false,server_seq bigint,_hlc text,_origin text,primary key(user_id,entity,id));
    create function public.bump_revision() returns trigger language plpgsql as
      $$begin new.server_seq=old.server_seq+1;return new;end$$;
    create trigger bump_revision before update on public.sync_rows for each row execute function public.bump_revision();
    set test.uid='${a}';set test.tenant='${a}';set test.scope='*';set test.permission='true';
    set test.license='true';set test.readonly='false';
  `);
  const initial={id:'app-1',patient_id:'patient-1',uid:a,owner_uid:a,clinic:'A',clinic_id:'A',
    status:'pending',booking_kind:'new',time:'',date:'2027-01-02',notes:'before',unrelated:'preserve',
    _fmeta:{date:'100:0:d'}};
  await db.query('insert into sync_rows values($1,$2,$3,$4,$5,false,$6,$7,$8)',
    [a,'patients','patient-1','A',JSON.stringify({id:'patient-1',name:'synthetic'}),1,'100:0:d','d']);
  await db.query('insert into sync_rows values($1,$2,$3,$4,$5,false,$6,$7,$8)',
    [a,'appointments','app-1','A',JSON.stringify(initial),2,'100:0:d','d']);
  const migration='20261225063230_qa_appointment_note_cas.sql';
  await db.exec(await fs.readFile(new URL('../supabase/migrations/'+migration,import.meta.url),'utf8'));
  const capability=async()=>(await db.query('select qa_appointment_note_cas_capability_v1() as x')).rows[0].x;
  const mutation=async({mid='m1',seq=2,expected='100:0:d',hlc='200:0:d',notes='after'}={})=>
    (await db.query('select qa_patch_appointment_note_v1(1,$1,\'patient-1\',\'A\',\'app-1\',$2,$3,$4,\'d\',$5) as x',[mid,seq,expected,hlc,notes])).rows[0].x;
  const row=async()=>(await db.query("select payload,server_seq,_hlc from sync_rows where id='app-1'")).rows[0];
  const receipts=async()=>(await db.query('select count(*)::int n from app_private.qa_appointment_note_cas_receipts')).rows[0].n;
  await assert.rejects(capability(),/appointment_note_qa_not_enrolled/);
  await assert.rejects(mutation(),/appointment_note_qa_not_enrolled/);
  assert.deepEqual((await row()).payload,initial);
  assert.equal(await receipts(),0);
  const enroll=async(who)=>db.query("insert into app_private.qa_appointment_note_cas_enrollment(tenant_id,enabled,expires_at,reason) values($1,true,now()+interval '1 day','synthetic QA')",[who]);
  await db.exec('set role authenticated');
  await assert.rejects(db.exec("select * from app_private.qa_appointment_note_cas_enrollment"),/permission denied/);
  await assert.rejects(capability(),/appointment_note_qa_not_enrolled/);
  await db.exec('reset role');
  await enroll(a);
  // Even explicit enrollment cannot make a scoped member or delegate the owner.
  await db.exec("set test.scope='A'");
  await assert.rejects(capability(),/appointment_note_forbidden/);
  await assert.rejects(mutation(),/appointment_note_forbidden/);
  await db.exec(`set test.scope='*';set test.uid='${b}'`);
  await assert.rejects(capability(),/appointment_note_forbidden/);
  await assert.rejects(mutation(),/appointment_note_forbidden/);
  await db.exec(`set test.tenant='${b}'`);
  await assert.rejects(capability(),/appointment_note_qa_not_enrolled/);
  await db.exec(`set test.uid='${a}';set test.tenant='${a}'`);
  assert.deepEqual(await capability(),{protocol:1,actor:a,mutation:'exact_appointment_note_cas'});
  await db.exec("set test.license='false'");
  await assert.rejects(mutation(),/license_forbidden/);
  await db.exec("set test.license='true';set test.readonly='true'");
  await assert.rejects(mutation(),/appointment_note_clinic_readonly/);
  await db.exec("set test.readonly='false'");
  assert.equal((await mutation({mid:'conflict',seq:1})).state,'conflict');
  assert.equal(await receipts(),0);
  assert.equal((await mutation()).state,'applied');
  const after=await row();
  assert.equal(after.server_seq,3);
  assert.equal(after._hlc,'200:0:d');
  assert.deepEqual(after.payload,{...initial,notes:'after',_hlc:'200:0:d',_origin:'d',_fmeta:{date:'100:0:d',notes:'200:0:d'}});
  assert.equal((await mutation()).state,'already_applied');
  assert.equal(await receipts(),1);
  await assert.rejects(mutation({notes:'different'}),/appointment_note_mutation_id_reused/);
  // Revocation blocks even a retry; no stale capability or client QA flag grants access.
  await db.exec("update app_private.qa_appointment_note_cas_enrollment set enabled=false");
  await assert.rejects(capability(),/appointment_note_qa_not_enrolled/);
  await assert.rejects(mutation(),/appointment_note_qa_not_enrolled/);
  await db.exec("update app_private.qa_appointment_note_cas_enrollment set enabled=true,enrolled_at=now()-interval '2 days',expires_at=now()-interval '1 day'");
  await assert.rejects(capability(),/appointment_note_qa_not_enrolled/);
  await assert.rejects(mutation({mid:'expired',seq:3,expected:'200:0:d',hlc:'300:0:d'}),/appointment_note_qa_not_enrolled/);
  assert.deepEqual(await row(),after);
  const acl=(await db.query(`select has_table_privilege('authenticated','app_private.qa_appointment_note_cas_enrollment','select,insert,update,delete') auth_table,
    has_function_privilege('anon','public.qa_appointment_note_cas_capability_v1()','execute') anon_cap,
    has_function_privilege('authenticated','public.qa_appointment_note_cas_capability_v1()','execute') auth_cap,
    (select relrowsecurity from pg_class where oid='app_private.qa_appointment_note_cas_enrollment'::regclass) rls`)).rows[0];
  assert.deepEqual(acl,{auth_table:false,anon_cap:false,auth_cap:true,rls:true});
  await db.exec(await fs.readFile(new URL('../supabase/rollback/'+migration,import.meta.url),'utf8'));
  assert.equal((await db.query("select to_regprocedure('public.qa_appointment_note_cas_capability_v1()') is null removed")).rows[0].removed,true);
  assert.equal((await db.query("select count(*)::int n from app_private.qa_appointment_note_cas_enrollment where enabled")).rows[0].n,0);
  assert.equal(await receipts(),1);
  console.log('PASS: default-off per-owner QA enrollment, member/delegate/other owner denial, expiry/revocation, write gate, CAS conflict/exact notes/idempotence, private RLS ACL and rollback; synthetic revision trigger only.');
}finally{await db.close();}
