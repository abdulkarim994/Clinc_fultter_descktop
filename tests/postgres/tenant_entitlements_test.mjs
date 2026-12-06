// Disposable PostgreSQL fixtures only. PGLITE_MODULE may point at an installed
// @electric-sql/pglite module; no network or production connection is used.
import assert from 'node:assert/strict';
import fs from 'node:fs/promises';
import {pathToFileURL} from 'node:url';
const modulePath = process.env.PGLITE_MODULE;
const {PGlite} = await import(modulePath ? pathToFileURL(modulePath).href : '@electric-sql/pglite');
const fixture = JSON.parse(await fs.readFile(new URL('./fixtures/tenant_entitlements_baseline.json', import.meta.url), 'utf8'));
const db = new PGlite();
const owner = 'aaaaaaaa-0000-4000-8000-000000000001';
const member = 'aaaaaaaa-0000-4000-8000-000000000002';
const revoked = 'aaaaaaaa-0000-4000-8000-000000000003';
const other = 'aaaaaaaa-0000-4000-8000-000000000004';
const trialOwner = 'aaaaaaaa-0000-4000-8000-000000000005';
let checks = 0;
const eq = (actual, expected, label) => { assert.deepEqual(actual, expected, label); checks++; };
async function as(uid, query, params = []) {
  await db.exec('begin; set local role authenticated');
  try {
    await db.query("select set_config('request.jwt.claims',$1,true), set_config('request.jwt.claim.sub',$2,true)", [JSON.stringify({sub: uid, role:'authenticated'}), uid ?? '']);
    const rows = (await db.query(query, params)).rows;
    await db.exec('commit');
    return rows;
  } catch (e) { await db.exec('rollback'); throw e; }
}
async function result(uid, name, argument = '{}') {
  const rows = await as(uid, `select public.${name}($1::jsonb) as r`, [argument]);
  return rows[0].r;
}
try {
  await db.exec("create role authenticated nologin; create schema auth; create schema app_private; create table auth.users(id uuid primary key,email text); create function auth.uid() returns uuid language sql stable as $$select coalesce(nullif(current_setting('request.jwt.claim.sub',true),''),nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid$$; create function public.is_admin() returns boolean language sql stable as $$select false$$;");
  const tables = new Map();
  for (const c of fixture.columns) {
    const key = `${c.schema}.${c.table}`;
    if (!tables.has(key)) tables.set(key, []);
    tables.get(key).push(`"${c.name}" ${c.type === 'ARRAY' ? c.udt.slice(1)+'[]' : c.type === 'USER-DEFINED' ? c.udt : c.type}${c.default ? ' default '+c.default : ''}`);
  }
  for (const [name, columns] of tables) await db.exec(`create table ${name}(${columns.join(',')})`);
  await db.exec('alter table public.subscriptions add unique(user_id); alter table public.user_presence add unique(user_id); alter table public.devices add unique(user_id,device_id); alter table app_private.tenant_members add primary key(user_id); grant usage on schema public,auth,app_private to authenticated;');
  for (const f of fixture.functions) await db.exec(f.definition);
  await db.query("insert into auth.users values($1,'owner@example.invalid'),($2,'member@example.invalid'),($3,'revoked@example.invalid'),($4,'other@example.invalid')", [owner,member,revoked,other]);
  await db.exec("insert into app_private.config(key,value) values ('gate','{\"enforce\":true,\"enforce_devices\":true,\"enforce_storage\":true}'),('trial','{\"enabled\":true,\"days\":14}')");
  await db.query("insert into public.subscriptions(user_id,status,expires_at,features,limits_override,session_epoch) values($1,'active',now()+interval'30 days','{\"allow_xray\":true,\"max_devices\":2}','{}',10),($2,'active',now()+interval'30 days','{\"allow_xray\":true}','{}',0)", [owner,other]);
  await db.query("insert into app_private.tenant_members(user_id,tenant_id,role,active,revoked_at) values($1,$2,'clinic',true,null),($3,$2,'clinic',false,now())", [member,owner,revoked]);
  await db.query("insert into public.storage_usage(user_id,used_bytes,quota_bytes,file_count)values($1,900,1000,9),($2,0,10000,0)", [owner,member]);
  if (!process.argv.includes('--before')) await db.exec(await fs.readFile(new URL('../../supabase/migrations/0141_tenant_entitlements.sql', import.meta.url), 'utf8'));

  const own = await result(owner,'verify_license');
  eq(own.status, 'active', 'owner stays licensed');
  eq(own.session_epoch, 10, 'owner session epoch preserved');
  const m = await result(member,'verify_license', JSON.stringify({device_id:'member-device',hw_id:'member-hw'}));
  eq(m.status, 'active', 'member uses owner subscription');
  eq(m.features.allow_xray, true, 'member uses owner features');
  eq(m.storage.used_bytes, 900, 'member sees tenant usage');
  eq(m.storage.quota_bytes, 1000, 'member sees tenant quota override');
  eq(m.session_epoch, 0, 'owner session epoch does not replace actor epoch');
  eq((await db.query('select count(*)::int as n from public.subscriptions where user_id=$1',[member])).rows[0].n,0,'member verification creates no personal trial');
  eq((await db.query('select user_id from public.devices where device_id=$1',['member-device'])).rows[0].user_id,member,'device remains actor-owned');
  eq((await db.query('select count(*)::int as n from public.user_presence where user_id=$1',[member])).rows[0].n,1,'presence remains actor-owned');
  // A tenant member cannot create a personal trial, while an independent owner
  // still receives the ordinary configured trial on first verification.
  await db.query("insert into auth.users values($1,'trial-owner@example.invalid')",[trialOwner]);
  await db.exec("insert into public.plans(code,name)values('trial','Fixture trial')");
  const trial = await result(trialOwner,'verify_license');
  eq(trial.status,'trial','new independent owner still starts a trial');
  eq(trial.plan_code,'trial','owner trial uses configured trial plan');
  eq((await db.query('select user_id from public.subscriptions where user_id=$1',[trialOwner])).rows[0].user_id,trialOwner,'trial subscription belongs to its owner');

  // Limits come from the tenant, but seats and revocations remain actor-owned.
  const secondDevice = await result(member,'verify_license',JSON.stringify({device_id:'member-second',hw_id:'member-hw-second'}));
  eq(secondDevice.device_allowed,true,'second actor device reaches exact owner-plan limit');
  eq(secondDevice.device_count,2,'member has two actor-owned active seats');
  const thirdDevice = await result(member,'verify_license',JSON.stringify({device_id:'member-third',hw_id:'member-hw-third'}));
  eq(thirdDevice.device_allowed,false,'third member device exceeds inherited owner-plan limit');
  eq(thirdDevice.device_count,2,'blocked third seat does not increase active count');
  eq((await db.query('select revoked from public.devices where user_id=$1 and device_id=$2',[member,'member-third'])).rows[0].revoked,true,'excess seat is actor-owned and revoked');
  eq((await db.query('select count(*)::int as n from public.devices where user_id=$1',[owner])).rows[0].n,0,'member device verification does not allocate owner seats');

  await db.query("insert into public.activation_codes(code_hash,code_prefix,bound_user_id,used_at,status)values('fixture-owner-code','OWNER-ONLY',$1,now(),'used')",[owner]);
  eq((await as(owner,'select public.get_my_subscription() as r'))[0].r.code_prefix,'OWNER-ONLY','owner still sees own activation prefix');
  eq((await as(member,'select public.get_my_subscription() as r'))[0].r.code_prefix,null,'member does not receive owner activation prefix');

  // A pre-existing personal paid subscription must not override tenant policy.
  await db.query("insert into public.subscriptions(user_id,status,expires_at,features,session_epoch)values($1,'active',now()+interval'365 days','{\"allow_xray\":false,\"max_devices\":99}',7)",[member]);
  const conflicting = await result(member,'verify_license');
  eq(conflicting.status,'active','member with personal paid subscription uses active tenant status');
  eq(conflicting.features.allow_xray,true,'tenant features override conflicting personal features');
  eq(conflicting.max_devices,2,'tenant device limit overrides personal paid limit');
  eq(conflicting.expires_at,own.expires_at,'tenant expiry overrides later personal expiry');
  eq(conflicting.session_epoch,7,'personal session epoch remains actor-specific');
  const quota = (await as(member,'select public.storage_can_upload(101) as r'))[0].r;
  eq(quota.allowed, false, 'tenant quota blocks member upload');
  eq(quota.used, 900, 'quota uses tenant usage');
  eq((await as(member,'select public.storage_can_upload(100) as r'))[0].r.allowed,true,'exact quota boundary allowed');
  await db.query("update public.subscriptions set features=features||'{\"allow_xray\":false}'::jsonb where user_id=$1",[owner]);
  await db.exec("update app_private.config set value=value||'{\"enforce_storage\":false}'::jsonb where key='gate'");
  eq((await as(member,'select public.storage_can_upload(1) as r'))[0].r.reason,'xray_disabled','feature denial independent of measurement mode');
  eq((await result(member,'verify_license')).features.allow_xray,false,'changed tenant feature reaches member');
  await db.query("update public.subscriptions set features=features||'{\"allow_xray\":true}'::jsonb where user_id=$1",[owner]);
  eq((await as(member,'select public.storage_can_upload(101) as r'))[0].r.allowed,true,'quota measurement mode preserved');
  eq((await db.query("select actor,target_user from public.admin_audit where action='storage_block_probe'")).rows,[{actor:member,target_user:owner}],'audit retains actor and tenant target');
  await db.query("update public.subscriptions set status='expired',expires_at=now()-interval'1 day' where user_id=$1",[owner]);
  eq((await result(member,'verify_license')).status,'expired','owner expiration reaches member');
  eq((await as(member,'select public.get_my_subscription() as r'))[0].r.status,'expired','subscription details use same tenant');
  await db.query("update public.subscriptions set status='banned',session_epoch=17 where user_id=$1",[member]);
  const banned = await result(member,'verify_license');
  eq(banned.status,'banned','personal administrative ban preserved');
  eq(banned.session_epoch,17,'actor logout epoch preserved');
  eq((await result(other,'verify_license')).status,'active','unrelated owner unaffected');
  for (const rpc of ['select public.verify_license(\'{}\'::jsonb)','select public.get_my_subscription()','select public.storage_can_upload(1)']) {
    await assert.rejects(as(revoked,rpc),{code:'42501'}); checks++;
    await assert.rejects(as(null,rpc),{code:'28000'}); checks++;
  }
  console.log(`PASS: ${checks} tenant entitlement assertions, disposable PostgreSQL only.`);
} finally { await db.close(); }
