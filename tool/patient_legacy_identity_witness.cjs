// Disposable synthetic PostgreSQL/PGlite witness. Never accesses a live database.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const {PGlite} = require('@electric-sql/pglite');
const root = path.resolve(__dirname,'..');
const read = p => fs.readFileSync(path.join(root,p),'utf8');
const migration = 'supabase/migrations/20261225074500_patient_legacy_identity_diagnostic.sql';
const rollback = 'supabase/rollback/20261225074500_patient_legacy_identity_diagnostic.sql';
const owner = '00000000-0000-0000-0000-000000000001';
const outsider = '00000000-0000-0000-0000-000000000002';
(async () => {
  const db = new PGlite();
  try {
    await db.exec(`create schema auth; create schema app_private;
      create role anon; create role authenticated;
      create function auth.uid() returns uuid language sql stable as $$
        select case current_setting('test.actor',true)
          when 'none' then null::uuid when 'member' then '${outsider}'::uuid
          else '${owner}'::uuid end$$;
      create function app_private.my_tenant() returns uuid language sql stable as $$
        select case when current_setting('test.actor',true)='none'
          then null::uuid else '${owner}'::uuid end$$;
      create function app_private.my_clinics() returns text[] language sql stable
        as $$ select null::text[] $$;
      create table public.sync_rows(user_id uuid,entity text,id text,clinic_id text,
        payload jsonb,_deleted boolean,primary key(user_id,entity,id));`);
    const norm = read('supabase/migrations/0133_speed_scale_audit_fixes.sql');
    await db.exec(norm.slice(norm.indexOf('create or replace function public.norm_name('),
      norm.indexOf('revoke all on function public.norm_name(text)')));
    const base = read('supabase/migrations/0110_search_patients_v2.sql');
    const start = base.indexOf('create function public.norm_phone(');
    await db.exec(base.slice(start,base.indexOf('$fn$;',start)));
    // Earlier directory-name index is already deployed by the app's migration set.
    await db.exec(`create index directory_name on sync_rows
      (user_id,(public.norm_name(payload->>'name') collate "C"),(id collate "C"))
      where entity='patients' and not _deleted;`);
    await db.exec(read(migration));
    const put = (entity,id,clinic,payload,{user=owner,deleted=false}={}) =>
      db.query('insert into sync_rows values($1,$2,$3,$4,$5,$6)',
        [user,entity,id,clinic,JSON.stringify(payload),deleted]);
    const name = 'أَحمَد علي';
    const phone = '0911234567';
    const registry = {name,phone,patient_id:'legacy-custom',secret:'DO NOT RETURN'};
    await put('patients','target','A',registry);
    await put('patients','other-registry','B',{name:'احمد علي',phone});
    await put('patients','deleted-registry','A',{name,phone},{deleted:true});
    await put('patients','foreign-registry','A',{name,phone},{user:outsider});
    const visit = (id,patient_id,more={}) =>
      put('records',id,'A',{patient_name:'أحمد علي',patient_id,phone,medical:'SECRET',amount:765,...more});
    await visit('exact','target');
    await visit('none',null);
    await visit('name-key','n:احمد علي');
    await visit('phone-key','p:911234567:احمد علي');
    await visit('phone-key-conflict','p:911234567:احمد علي',{phone:'0921234567'});
    await visit('orphan','deleted-registry');
    await visit('other','other-registry');
    // Known alias only, no useful current display name: still unresolved.
    await visit('renamed','n:احمد علي',{patient_name:'old name'});
    // Raw legacy id matches the exact stored registry name.
    await visit('raw',name);
    await visit('untrusted-registry-alias','legacy-custom',{patient_name:'unknown old name'});
    await put('records','false-clinic','B',{patient_name:name,patient_id:null});
    await put('records','deleted','A',{patient_name:name,patient_id:null},{deleted:true});
    await put('records','foreign','A',{patient_name:name,patient_id:null},{user:outsider});
    await put('debts','debt','A',{name,patient_id:null,amount:200});
    await put('records','unrelated','A',{patient_name:'Unrelated',patient_id:null});
    const diagnose = async (entity='records',limit=100,clinic='A',patient='target') =>
      (await db.query('select public.diagnose_patient_legacy_identity_v1($1,$2,$3,$4) as d',
        [patient,clinic,entity,limit])).rows[0].d;
    const result = await diagnose();
    assert.equal(result.contract,'legacy_identity_diagnostic_v1');
    assert.equal(result.legacy_resolution,'unresolved_only');
    assert.equal(result.may_attach,false);
    assert.equal(result.historical_complete,false);
    assert.equal(result.competing_registry_name_count_lower_bound,1);
    assert.equal(result.candidate_scan_truncated,false);
    assert.equal(result.sampled_hint_count,9);
    assert.equal(result.linked_elsewhere_excluded_count,1);
    assert.equal(result.unresolved_count_lower_bound,8);
    assert.deepEqual(result.unresolved_counts,{
      missing_patient_id:1,name_derived_id:3,
      phone_derived_id_matching_phone_hint:1,
      phone_derived_id_unconfirmed_phone:1,other_orphan_id:2,
    });
    assert.equal(result.unresolved_phone_conflict_count,1);
    assert.equal(result.unresolved_registry_patient_id_hint_count,1);
    assert.ok(!JSON.stringify(result).includes('legacy-custom'));
    assert.ok(!JSON.stringify(result).includes('SECRET'));
    assert.ok(!JSON.stringify(result).includes('other-registry'));
    assert.ok(!JSON.stringify(result).includes(phone));
    assert.equal((await diagnose('debts')).unresolved_count_lower_bound,1);
    const bounded = await diagnose('records',3);
    assert.equal(bounded.sampled_hint_count,3);
    assert.equal(bounded.candidate_scan_truncated,true);
    assert.ok(bounded.unresolved_count_lower_bound <= 3);
    await assert.rejects(diagnose('records',100,'B'),/patient_clinic_unavailable/);
    await assert.rejects(diagnose('records',100,'A','foreign-registry'),/patient_registry_unavailable/);
    await assert.rejects(diagnose('records',100,'A','deleted-registry'),/patient_registry_unavailable/);
    // Cross-clinic exact link permits the selected clinic, never a name-only link.
    await put('debts','exact-B','B',{name,patient_id:'target'});
    assert.equal((await diagnose('records',100,'B')).unresolved_count_lower_bound,1);
    assert.equal((await diagnose('prosthetics')).historical_complete,false);
    await db.exec("select set_config('test.actor','member',false)");
    await assert.rejects(diagnose(),/owner_only/);
    await db.exec("select set_config('test.actor','none',false)");
    await assert.rejects(diagnose(),/authentication_required/);
    await db.exec("select set_config('test.actor','owner',false)");
    const acl = (await db.query(`select
      has_function_privilege('anon','public.diagnose_patient_legacy_identity_v1(text,text,text,integer)','execute') as anon,
      has_function_privilege('authenticated','public.diagnose_patient_legacy_identity_v1(text,text,text,integer)','execute') as authenticated`)).rows;
    assert.deepEqual(acl,[{anon:false,authenticated:true}]);
    // Exercise large noise data without reading any real patients. Disable
    // sequential scan only for index eligibility evidence, not timing claims.
    await db.exec(`insert into sync_rows
      select '${owner}'::uuid,'records','noise-'||i,'A',
        jsonb_build_object('patient_name','Other '||i,'patient_id','unrelated-'||i),false
      from generate_series(1,10000) i; analyze sync_rows; set enable_seqscan=off;`);
    const explain = async query => (await db.query(query)).rows.map(r=>r['QUERY PLAN']).join('\n');
    const namePlan = await explain(`explain (costs off) select id from sync_rows
      where user_id='${owner}'::uuid and entity='records' and not _deleted and clinic_id='A'
      and public.norm_name(coalesce(nullif(btrim(payload->>'patient_name'),''),payload->>'name')) collate "C"='احمد علي' collate "C"
      order by id collate "C" limit 101`);
    const keyPlan = await explain(`explain (costs off) select id from sync_rows
      where user_id='${owner}'::uuid and entity='records' and not _deleted and clinic_id='A'
      and nullif(btrim(payload->>'patient_id'),'')='n:احمد علي' order by id collate "C" limit 101`);
    assert.ok(namePlan.includes('idx_sync_rows_legacy_diag_name'),namePlan);
    assert.ok(keyPlan.includes('idx_sync_rows_legacy_diag_key'),keyPlan);
    assert.deepEqual(await diagnose(),result);
    // Even a patient with many exact children and no sampled legacy hints
    // cannot be reported complete: the raw name seek stops at its cap.
    await put('patients','solo','A',{name:'Solo'});
    await db.exec(`insert into sync_rows
      select '${owner}'::uuid,'records','solo-'||lpad(i::text,4,'0'),'A',
        jsonb_build_object('patient_name','Solo','patient_id','solo'),false
      from generate_series(1,250) i;`);
    await put('records','solo-z-legacy','A',{patient_name:'Solo',patient_id:null});
    const cappedExact = await diagnose('records',999,'A','solo');
    assert.equal(cappedExact.candidate_scan_limit,200);
    assert.equal(cappedExact.unresolved_count_lower_bound,0);
    assert.equal(cappedExact.candidate_scan_truncated,true);
    assert.equal(cappedExact.historical_complete,false);
    assert.equal((await db.query("select count(*)::int n from sync_rows where entity='records' and id='none' and payload->>'patient_id' is null")).rows[0].n,1);
    await db.exec(read(rollback));
    assert.equal((await db.query("select to_regprocedure('public.diagnose_patient_legacy_identity_v1(text,text,text,integer)') is null as gone")).rows[0].gone,true);
    await db.exec(read(migration));
    assert.deepEqual(await diagnose(),result);
    console.log(JSON.stringify({passed:true,unresolved:result.unresolved_counts,
      linkedElsewhere:result.linked_elsewhere_excluded_count,competingNames:result.competing_registry_name_count_lower_bound,
      cap:bounded.sampled_hint_count,truncated:bounded.candidate_scan_truncated,
      syntheticNoise:10000,eligibleIndexes:['idx_sync_rows_legacy_diag_name','idx_sync_rows_legacy_diag_key'],acl:true,rollback:true}));
  } finally { await db.close(); }
})().catch(error=>{console.error(error);process.exitCode=1;});
