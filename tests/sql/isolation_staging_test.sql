-- ============================================================================
--  tests/sql/isolation_staging_test.sql — اختبار عزل العيادات (STAGING فقط)
-- ============================================================================
--  ⚠ لا يُشغَّل أبداً على الإنتاج. يرفض العمل ما لم:
--     (1) GUC dentshine.isolation_staging = 'STAGING-I-UNDERSTAND'
--         مثال:  PGOPTIONS="-c dentshine.isolation_staging=STAGING-I-UNDERSTAND" psql "$STAGING_URL" -f isolation_staging_test.sql
--     (2) الجدول public._isolation_staging_sentinel موجود (أنشئه يدويّاً على staging فقط:
--         create table public._isolation_staging_sentinel(i int);)
--     (3) لا مطالبات JWT في الجلسة (اتصال مباشر بدور postgres).
--  يتطلّب أن 0120/0121/0122 مطبَّقة على staging.
--
--  كلّ شيء داخل معاملة واحدة تنتهي بـ ROLLBACK ⇒ لا أثر باقٍ (المستخدمون الوهميون
--  والصفوف). المستخدمون الوهميون (UUID بادئته aaaaaaaa-0000-4000-8000-…) يُنشَؤون
--  في كتلة «STAGING PROCEDURE» أدناه مباشرةً في auth.users (يتطلّب دور postgres).
--  ثلاثة مستخدمين + «غريب» لمستأجر آخر:
--     OWNER  aaaaaaaa-0000-4000-8000-000000000001   (مالك — بلا صفّ عضوية)
--     MEM_A  aaaaaaaa-0000-4000-8000-000000000002   (عضو clinic: T_clinicA)
--     MEM_B  aaaaaaaa-0000-4000-8000-000000000003   (عضو clinic: T_clinicB؛ يُسحب في آخر الاختبار)
--     STRANGER aaaaaaaa-0000-4000-8000-000000000009 (مالك آخر — لإثبات عدم التسرّب بين المستأجرين)
--
--  تعطيل مُشغِّلات الترخيص داخل المعاملة: trg_sync_rows_license_gate و
--  trg_sync_rows_grace_row يستعملان auth.uid() (عضو بلا اشتراك ⇒ 'subscription
--  inactive') وهو خارج نطاق هذا الاختبار (يُعالَج في 0124). التعطيل يُتراجَع بالـROLLBACK
--  ويأخذ قفلاً على sync_rows — staging فقط. (غير مُتحقَّق: ALTER … DISABLE TRIGGER على
--  جدول مقسَّم يتسلسل إلى الشرائح — يُتأكَّد عند أول تشغيل.)
--  bump_server_seq يبقى فعّالاً (يملأ server_seq/txid/updated_at).
--
--  إخراج النجاح: السطر الأخير 'ISOLATION TESTS PASSED'. أيّ فشل = استثناء + توقّف.
-- ============================================================================
\set ON_ERROR_STOP on
begin;

do $guard$
begin
  if coalesce(current_setting('dentshine.isolation_staging', true), '') <> 'STAGING-I-UNDERSTAND' then
    raise exception 'REFUSING: dentshine.isolation_staging GUC not set (staging only)';
  end if;
  if to_regclass('public._isolation_staging_sentinel') is null then
    raise exception 'REFUSING: public._isolation_staging_sentinel missing (staging only)';
  end if;
  if coalesce(current_setting('request.jwt.claims', true), '') <> '' then
    raise exception 'REFUSING: JWT claims present; run over a direct postgres connection';
  end if;
  if to_regprocedure('app_private.can_see_row(text,text,text,jsonb)') is null
     or to_regprocedure('app_private.can_write_row(text,text,text,text)') is null then
    raise exception 'REFUSING: apply 0120 first';
  end if;
  if not exists (select 1 from pg_policies where tablename='sync_rows'
                  and policyname='sync_rows_select' and qual like '%my_tenant%') then
    raise exception 'REFUSING: apply 0122 first';
  end if;
end
$guard$;

-- ───────────── جرد الصفوف بلا عيادة (إحصاء فقط، بلا محتوى) ─────────────
-- (يعمل قبل البذر فلا يتلوّث بالصفوف الوهمية؛ يصلح أيضاً قراءةً فقط على الإنتاج.)
select entity, count(*) as null_clinic_rows
  from public.sync_rows
 where clinic_id is null
 group by entity
 order by entity;
select count(*) as null_clinic_rows_total from public.sync_rows where clinic_id is null;

-- ═══════════ STAGING PROCEDURE — إنشاء مستخدمين وهميين (يُتراجَع بالـROLLBACK) ═══════════
insert into auth.users (id, instance_id, aud, role, email, created_at, updated_at)
select u, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated',
       'isolation-test-' || right(u::text, 2) || '@staging.invalid', now(), now()
  from (values ('aaaaaaaa-0000-4000-8000-000000000001'::uuid), ('aaaaaaaa-0000-4000-8000-000000000002'::uuid), ('aaaaaaaa-0000-4000-8000-000000000003'::uuid), ('aaaaaaaa-0000-4000-8000-000000000009'::uuid)) v(u);
-- ═══════════ نهاية الإجراء الوهمي ═══════════

-- عضويات
insert into app_private.tenant_members (user_id, tenant_id, role, label, lease_days, last_renewed_at)
values ('aaaaaaaa-0000-4000-8000-000000000002', 'aaaaaaaa-0000-4000-8000-000000000001', 'clinic', 'T member A', 7, now()),
       ('aaaaaaaa-0000-4000-8000-000000000003', 'aaaaaaaa-0000-4000-8000-000000000001', 'clinic', 'T member B', 7, now());
insert into app_private.member_clinics (user_id, clinic_id)
values ('aaaaaaaa-0000-4000-8000-000000000002', 'T_clinicA'), ('aaaaaaaa-0000-4000-8000-000000000003', 'T_clinicB');

-- تعطيل حارسَي الترخيص داخل المعاملة (انظر الرأس)
alter table public.sync_rows disable trigger trg_sync_rows_license_gate;
alter table public.sync_rows disable trigger trg_sync_rows_grace_row;

-- ───────────── البذر (كمالك/postgres) ─────────────
-- (entity, id, clinic, payload)
insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted)
select 'aaaaaaaa-0000-4000-8000-000000000001', e, i, c, p::jsonb, '1:0:test', d
from (values
  ('patients',   'T_P_A',       'T_clinicA', '{"name":"T pa"}', false),
  ('patients',   'T_P_SHARED',  'T_clinicB', '{"name":"T shared"}', false),
  ('patients',   'T_P_B',       'T_clinicB', '{"name":"T pb"}', false),
  ('patients',   'T_P_NULL',    null,   '{"name":"T pn"}', false),
  ('patients',   'T_P_DELLINK', 'T_clinicB', '{"name":"T dl"}', false),
  ('records',    'T_R_A',       'T_clinicA', '{"patient_id":"T_P_SHARED"}', false),
  ('records',    'T_R_A2',      'T_clinicA', '{"patient_id":"T_P_A"}', false),
  ('records',    'T_R_B',       'T_clinicB', '{"patient_id":"T_P_SHARED"}', false),
  ('records',    'T_R_B2',      'T_clinicB', '{"patient_id":"T_P_B"}', false),
  ('records',    'T_R_NULL',    null,   '{"patient_id":"T_P_NULL"}', false),
  ('records',    'T_R_DEL',     'T_clinicA', '{"patient_id":"T_P_DELLINK"}', true),
  ('debts',      'T_D_A',       'T_clinicA', '{"patient_id":"T_P_A"}', false),
  ('debts',      'T_D_B',       'T_clinicB', '{"patient_id":"T_P_B"}', false),
  ('settings',   'app.config',  null,   '{"clinics":["T_clinicA","T_clinicB"]}', false),
  ('settings',   'cfg:l:clinics:x', null, '{}', false),
  ('settings',   'cfg:misc',    null,   '{}', false),
  ('settings',   'staff:A',     null,   '{"clinics":["T_clinicA"],"hash":"x"}', false),
  ('settings',   'staff:B',     null,   '{"clinics":["T_clinicB"],"hash":"x"}', false),
  ('settings',   'staff:AB',    null,   '{"clinics":["T_clinicA","T_clinicB"],"hash":"x"}', false),
  ('settings',   'staff:none',  null,   '{"hash":"x"}', false),
  -- الشكل الحقيقي المخزَّن (صفوف الإعدادات {id, value:{…}}): العيادات في value.clinics
  ('settings',   'staff:valA',  null,   '{"id":"staff:valA","value":{"clinics":["T_clinicA"],"hash":"x"}}', false),
  ('settings',   'staff:wrongclinic_tagged', 'T_clinicA', '{"clinics":["T_clinicB"],"hash":"x"}', false),
  ('settings',   'stafflock:A', null,   '{"clinics":["T_clinicA"]}', false),
  ('settings',   'stafflock:B', null,   '{"clinics":["T_clinicB"]}', false),
  ('settings',   'T_hidden',    null,   '{}', false)
) t(e, i, c, p, d);
insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted)
values ('aaaaaaaa-0000-4000-8000-000000000009', 'records', 'T_R_STRANGER', 'T_clinicA', '{"patient_id":"x"}', '1:0:test', false);

-- ───────────── الاختبارات (تبديل الهوية بـ set_config + set local role authenticated) ─────────────

-- ===== 1) OWNER: يرى كل صفوف مستأجره (25) ولا يرى المستأجر الغريب =====
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000001","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000001', true);
set local role authenticated;

do $t$
declare got text;
begin
  select coalesce(string_agg(entity||':'||id, '|' order by (entity||':'||id) collate "C"),'') into got
    from public.sync_rows where id like 'T\_%' escape '\' or id like 'app.config' or id like 'cfg:%' or id like 'staff%';
  if got is distinct from 'debts:T_D_A|debts:T_D_B|patients:T_P_A|patients:T_P_B|patients:T_P_DELLINK|patients:T_P_NULL|patients:T_P_SHARED|records:T_R_A|records:T_R_A2|records:T_R_B|records:T_R_B2|records:T_R_DEL|records:T_R_NULL|settings:T_hidden|settings:app.config|settings:cfg:l:clinics:x|settings:cfg:misc|settings:staff:A|settings:staff:AB|settings:staff:B|settings:staff:none|settings:staff:valA|settings:staff:wrongclinic_tagged|settings:stafflock:A|settings:stafflock:B' then
    raise exception 'OWNER: visible set mismatch. got=%', got;
  end if;
end $t$;

do $t$ begin
  if (select count(*) from public.sync_rows where id='T_R_STRANGER') <> 0 then raise exception 'OWNER sees STRANGER tenant row'; end if;
  if app_private.my_tenant() <> 'aaaaaaaa-0000-4000-8000-000000000001' then raise exception 'owner my_tenant must equal auth.uid()'; end if;
  if app_private.my_clinics() is not null then raise exception 'owner my_clinics must be NULL'; end if;
  if (public.my_membership()->>'is_owner')::boolean is not true then raise exception 'owner is_owner'; end if;
end $t$;

reset role;

-- ===== 2) MEMBER A: عيادته + المريض المشترك + القائمة البيضاء فقط =====
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000002","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000002', true);
set local role authenticated;

do $t$
declare got text;
begin
  select coalesce(string_agg(entity||':'||id, '|' order by (entity||':'||id) collate "C"),'') into got
    from public.sync_rows where id like 'T\_%' escape '\' or id like 'app.config' or id like 'cfg:%' or id like 'staff%';
  if got is distinct from 'debts:T_D_A|patients:T_P_A|patients:T_P_SHARED|records:T_R_A|records:T_R_A2|records:T_R_DEL|settings:app.config|settings:cfg:l:clinics:x|settings:cfg:misc|settings:staff:A|settings:staff:AB|settings:staff:valA|settings:stafflock:A' then
    raise exception 'MEM_A: visible set mismatch. got=%', got;
  end if;
end $t$;

do $t$ begin
  -- شواهد سلبية صريحة (لو أُزيل الفرع المعني لفشل واحدٌ منها)
  if exists (select 1 from public.sync_rows where id in ('T_P_DELLINK','T_P_NULL','T_R_B','T_R_NULL','T_D_B','T_hidden','staff:B','staff:none','stafflock:B')) then
    raise exception 'MEM_A sees forbidden rows'; end if;
  if exists (select 1 from public.sync_rows where id='staff:wrongclinic_tagged') then
    raise exception 'MEM_A sees staff row tagged with its clinic but payload.clinics=[B] (hash leak)'; end if;
  if not exists (select 1 from public.sync_rows where id='T_P_SHARED') then
    raise exception 'MEM_A must see shared patient via linked record'; end if;
  if (public.my_membership()->>'is_owner')::boolean then raise exception 'member is_owner'; end if;
  if app_private.my_tenant() <> 'aaaaaaaa-0000-4000-8000-000000000001' then raise exception 'member my_tenant'; end if;
end $t$;

reset role;

-- ===== 3) MEMBER B: متماثل =====
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000003","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000003', true);
set local role authenticated;

do $t$
declare got text;
begin
  select coalesce(string_agg(entity||':'||id, '|' order by (entity||':'||id) collate "C"),'') into got
    from public.sync_rows where id like 'T\_%' escape '\' or id like 'app.config' or id like 'cfg:%' or id like 'staff%';
  if got is distinct from 'debts:T_D_B|patients:T_P_B|patients:T_P_DELLINK|patients:T_P_SHARED|records:T_R_B|records:T_R_B2|settings:app.config|settings:cfg:l:clinics:x|settings:cfg:misc|settings:staff:AB|settings:staff:B|settings:staff:wrongclinic_tagged|settings:stafflock:B' then
    raise exception 'MEM_B: visible set mismatch. got=%', got;
  end if;
end $t$;

do $t$ begin
  if exists (select 1 from public.sync_rows where id in ('T_P_A','T_P_NULL','T_R_A','T_R_A2','T_R_DEL','T_R_NULL','T_D_A','T_hidden','staff:A','staff:none','staff:valA','stafflock:A')) then
    raise exception 'MEM_B sees forbidden rows'; end if;
end $t$;

reset role;

-- ===== 4) can_write_row: وحدات مباشرة =====
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000002","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000002', true);
set local role authenticated;

do $t$ begin
  if app_private.can_write_row('records','x','T_clinicA',null) is not null then raise exception 'A write own clinic should pass'; end if;
  if app_private.can_write_row('records','x','T_clinicB',null) is distinct from 'clinic_forbidden' then raise exception 'A write other clinic'; end if;
  if app_private.can_write_row('records','x',null,null) is distinct from 'clinic_forbidden' then raise exception 'A write NULL clinic'; end if;
  if app_private.can_write_row('records','x','T_clinicA','T_clinicB') is distinct from 'clinic_forbidden' then raise exception 'A stored other clinic'; end if;
  if app_private.can_write_row('settings','app.config',null,null) is distinct from 'clinic_forbidden' then raise exception 'app.config'; end if;
  if app_private.can_write_row('settings','cfg:l:clinics:z',null,null) is distinct from 'clinic_forbidden' then raise exception 'cfg:l:clinics'; end if;
  if app_private.can_write_row('settings','staff:q',null,null) is distinct from 'clinic_forbidden' then raise exception 'staff'; end if;
  if app_private.can_write_row('settings','stafflock:q',null,null) is distinct from 'clinic_forbidden' then raise exception 'stafflock'; end if;
  if app_private.can_write_row('settings','cfg:misc2',null,null) is not null then raise exception 'cfg other should pass'; end if;
  -- قرار المالك: مريض مشترك (T_P_SHARED: عيادة B، مرئي لـA عبر سجلّ مرتبط) **للقراءة فقط**
  -- (الشاهد الإيجابي السابق انعكس): التعديل/الحذف (tombstone) بنفس العيادة المخزَّنة مرفوض.
  if app_private.can_write_row('patients','T_P_SHARED','T_clinicB',null) is distinct from 'clinic_forbidden' then raise exception 'A edit/tombstone shared patient (clinic B) must be rejected'; end if;
  -- شاهد إيجابي: تعديل مريض عيادته (T_P_A، مخزَّن T_clinicA) مسموح
  if app_private.can_write_row('patients','T_P_A','T_clinicA',null) is not null then raise exception 'A edit own-clinic patient must pass'; end if;
  -- شواهد سلبية: نقل المريض المشترك إلى عيادة A / إلى NULL / مريض غير مرئي / مريض جديد بعيادة B
  if app_private.can_write_row('patients','T_P_SHARED','T_clinicA',null) is distinct from 'clinic_forbidden' then raise exception 'A re-stamp shared patient to A'; end if;
  if app_private.can_write_row('patients','T_P_SHARED',null,null) is distinct from 'clinic_forbidden' then raise exception 'A re-stamp shared patient to NULL'; end if;
  if app_private.can_write_row('patients','T_P_B','T_clinicB',null) is distinct from 'clinic_forbidden' then raise exception 'A edit invisible clinic-B patient'; end if;
  if app_private.can_write_row('patients','T_P_NULL',null,null) is distinct from 'clinic_forbidden' then raise exception 'A edit invisible NULL-clinic patient'; end if;
  if app_private.can_write_row('patients','T_P_NEW','T_clinicB',null) is distinct from 'clinic_forbidden' then raise exception 'A create patient in clinic B'; end if;
  if app_private.can_write_row('patients','T_P_NEW','T_clinicA',null) is not null then raise exception 'A create patient in clinic A must pass'; end if;
end $t$;

reset role;

select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000001","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000001', true);
set local role authenticated;

do $t$ begin
  if app_private.can_write_row('records','x',null,'T_clinicB') is not null then raise exception 'owner can_write must be NULL'; end if;
  if app_private.can_write_row('settings','app.config',null,null) is not null then raise exception 'owner app.config'; end if;
end $t$;

reset role;

-- ===== 5) MEMBER A: كتابات (RLS الفعلي) =====
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000002","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000002', true);
set local role authenticated;

do $t$ begin
  begin
    insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'records', 'T_W1', 'T_clinicB', '{}'::jsonb, '2:0:test', false);
    raise exception 'A insert other clinic: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A insert other clinic: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'records', 'T_W2', null, '{}'::jsonb, '2:0:test', false);
    raise exception 'A insert NULL clinic: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A insert NULL clinic: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'settings', 'staff:new', null, '{"clinics":["T_clinicA"]}'::jsonb, '2:0:test', false);
    raise exception 'A insert staff: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A insert staff: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'settings', 'cfg:l:clinics:new', null, '{}'::jsonb, '2:0:test', false);
    raise exception 'A insert cfg:l:clinics: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A insert cfg:l:clinics: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000009','records','T_W3','T_clinicA','{}'::jsonb,'2:0:t',false);
    raise exception 'A insert as other tenant: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A insert as other tenant: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    update public.sync_rows set clinic_id='T_clinicB' where id='T_R_A2' and entity='records';
    raise exception 'A move own row to clinic B: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A move own row to clinic B: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    update public.sync_rows set payload='{"clinics":["T_clinicA","T_clinicB","T_new"]}'::jsonb where id='app.config' and entity='settings';
    raise exception 'A update app.config: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A update app.config: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ declare n int; begin
  update public.sync_rows set payload='{"x":1}'::jsonb where id='T_R_B' and entity='records';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'A updated invisible clinic-B row'; end if;
  update public.sync_rows set payload='{"x":1}'::jsonb where id='T_R_NULL' and entity='records';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'A updated invisible NULL-clinic row'; end if;
  -- مسموح: صفّ جديد بعيادته + إعداد cfg عام
  insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'records', 'T_W_OK', 'T_clinicA', '{}'::jsonb, '2:0:test', false);
  insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'settings', 'cfg:misc2', null, '{}'::jsonb, '2:0:test', false);
end $t$;

-- قرار المالك: تعديل مريض عيادته مسموح (شاهد إيجابي) + إنشاء بعيادته مسموح
do $t$ declare n int; begin
  update public.sync_rows set payload='{"name":"T pa edited"}'::jsonb where id='T_P_A' and entity='patients';
  get diagnostics n = row_count;
  if n <> 1 then raise exception 'A edit own-clinic patient must update 1 row, got %', n; end if;
  -- مريض جديد بعيادته مسموح
  insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted)
  values ('aaaaaaaa-0000-4000-8000-000000000001', 'patients', 'T_P_NEW_A', 'T_clinicA', '{"name":"T new"}'::jsonb, '3:0:test', false);
  -- غير مرئي: لا يُحدَّث
  update public.sync_rows set payload='{"x":1}'::jsonb where id in ('T_P_B','T_P_NULL') and entity='patients';
  get diagnostics n = row_count;
  if n <> 0 then raise exception 'A updated invisible patients'; end if;
end $t$;

-- شواهد سلبية (قرار المالك): المريض المشترك للقراءة فقط — تعديل، upsert، tombstone كلها مرفوضة
do $t$ begin
  begin
    update public.sync_rows set payload='{"name":"T shared edited"}'::jsonb where id='T_P_SHARED' and entity='patients';
    raise exception 'A edit shared patient: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A edit shared patient: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted)
    values ('aaaaaaaa-0000-4000-8000-000000000001', 'patients', 'T_P_SHARED', 'T_clinicB', '{"name":"T shared upsert"}'::jsonb, '3:0:test', false)
    on conflict (user_id, entity, id) do update set payload = excluded.payload, clinic_id = excluded.clinic_id, _hlc = excluded._hlc;
    raise exception 'A upsert shared patient: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A upsert shared patient: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    update public.sync_rows set _deleted = true where id='T_P_SHARED' and entity='patients';
    raise exception 'A tombstone shared patient: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A tombstone shared patient: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    update public.sync_rows set clinic_id='T_clinicA' where id='T_P_SHARED' and entity='patients';
    raise exception 'A re-stamp shared patient: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A re-stamp shared patient: wrong error: %', sqlerrm; end if;
  end;
end $t$;

do $t$ begin
  begin
    insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted)
    values ('aaaaaaaa-0000-4000-8000-000000000001', 'patients', 'T_P_NEW_B', 'T_clinicB', '{}'::jsonb, '3:0:test', false);
    raise exception 'A create patient in clinic B: write unexpectedly succeeded';
  exception when insufficient_privilege then
    if sqlerrm not like '%row-level security%' then raise exception 'A create patient in clinic B: wrong error: %', sqlerrm; end if;
  end;
end $t$;

reset role;

do $t$ begin
  if not exists (select 1 from public.sync_rows where id='T_W_OK' and clinic_id='T_clinicA') then raise exception 'A allowed write missing'; end if;
  if exists (select 1 from public.sync_rows where id in ('T_W1','T_W2','T_W3','staff:new','cfg:l:clinics:new')) then raise exception 'forbidden write leaked'; end if;
  if (select clinic_id from public.sync_rows where id='T_R_A2') is distinct from 'T_clinicA' then raise exception 'row moved'; end if;
  if (select clinic_id from public.sync_rows where id='T_P_SHARED') is distinct from 'T_clinicB' then raise exception 'shared patient clinic changed'; end if;
  if (select payload->>'name' from public.sync_rows where id='T_P_SHARED') is distinct from 'T shared' then raise exception 'shared patient was modified by member A (must be read-only)'; end if;
  if (select _deleted from public.sync_rows where id='T_P_SHARED') then raise exception 'shared patient tombstoned by member A'; end if;
  if (select payload->>'name' from public.sync_rows where id='T_P_A') is distinct from 'T pa edited' then raise exception 'own-clinic patient edit missing'; end if;
  if not exists (select 1 from public.sync_rows where id='T_P_NEW_A' and clinic_id='T_clinicA') then raise exception 'new patient in clinic A missing'; end if;
  if exists (select 1 from public.sync_rows where id='T_P_NEW_B') then raise exception 'patient in clinic B leaked'; end if;
  if exists (select 1 from public.sync_rows where id in ('T_P_B','T_P_NULL') and payload ? 'x') then raise exception 'invisible patient modified'; end if;
end $t$;

-- ===== 6) OWNER: كتابة حرة (سلوك بلا تغيير) =====
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000001","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000001', true);
set local role authenticated;

insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'records', 'T_OW_B', 'T_clinicB', '{}'::jsonb, '2:0:test', false);
insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'records', 'T_OW_NULL', null, '{}'::jsonb, '2:0:test', false);
insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'settings', 'staff:ownernew', null, '{}'::jsonb, '2:0:test', false);
update public.sync_rows set payload='{"clinics":["T_clinicA","T_clinicB"]}'::jsonb where id='app.config' and entity='settings';
do $t$ begin
  if (select count(*) from public.sync_rows where id in ('T_OW_B','T_OW_NULL','staff:ownernew')) <> 3 then raise exception 'owner writes failed'; end if;
end $t$;

reset role;

-- ===== 7) سحب العضو B: لا قراءة ولا كتابة، وrenew يُرفض =====
update app_private.tenant_members set active=false, revoked_at=now(), epoch=epoch+1 where user_id='aaaaaaaa-0000-4000-8000-000000000003';
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000003","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000003', true);
set local role authenticated;

do $t$ begin
  if app_private.my_tenant() is not null then raise exception 'revoked my_tenant must be NULL'; end if;
  if (select count(*) from public.sync_rows) <> 0 then raise exception 'revoked member still reads rows'; end if;
  if (public.my_membership()->>'active')::boolean is not false then raise exception 'my_membership.active must be false'; end if;
  if public.renew_membership()->>'error' is distinct from 'membership_revoked' then raise exception 'renew must be refused'; end if;
  begin
    insert into public.sync_rows (user_id, entity, id, clinic_id, payload, _hlc, _deleted) values ('aaaaaaaa-0000-4000-8000-000000000001', 'records', 'T_REV', 'T_clinicB', '{}'::jsonb, '2:0:test', false);
    raise exception 'revoked write succeeded';
  exception when insufficient_privilege then null; end;
end $t$;

reset role;

-- ===== 8) تفعيل المسحوب وتجديد العضو A وإطفاء المفتاح (isolation_config) =====
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000002","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000002', true);
set local role authenticated;

do $t$ begin
  if (public.renew_membership()->>'active')::boolean is not true then raise exception 'A renew'; end if;
end $t$;

reset role;

insert into app_private.isolation_config (tenant_id, enforce) values ('aaaaaaaa-0000-4000-8000-000000000001', false);
select set_config('request.jwt.claims', '{"sub":"aaaaaaaa-0000-4000-8000-000000000002","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', 'aaaaaaaa-0000-4000-8000-000000000002', true);
set local role authenticated;

do $t$ begin
  if app_private.my_clinics() is not null then raise exception 'non-enforcing => my_clinics NULL'; end if;
  if (select count(*) from public.sync_rows where user_id='aaaaaaaa-0000-4000-8000-000000000001') < 25 then raise exception 'non-enforcing member should see whole tenant'; end if;
end $t$;

reset role;

select 'ISOLATION TESTS PASSED' as result;
rollback;
