-- ONLY for run_representative_clinic_local.mjs's new in-memory PGlite DB.
-- Not a migration, not a Supabase staging upload, never invoke on production.
do $fixture$
begin
  if position('(PGlite ' in version()) = 0 or position('wasm32-' in version()) = 0
     or current_setting('clinic.fixture_mode', true) is distinct from 'disposable-pglite'
     or exists(select 1 from public.sync_rows)
     or exists(select 1 from app_private.tenant_members) then
    raise exception 'fixture_refuses_nonempty_or_non_fixture_database';
  end if;
end
$fixture$;

create temp table fixture_tenants (uid uuid primary key, cohort text, patient_count int);
insert into fixture_tenants values
 ('11111111-0000-4000-8000-000000000001','QA-A',5000),
 ('22222222-0000-4000-8000-000000000002','QA-B',1000),
 ('33333333-0000-4000-8000-000000000003','QA-C',500);

-- Non-personal Arabic test strings deliberately repeat, vary spelling and
-- include compound names, diacritics, normalization and exact-code collisions
-- across tenants. Phone field is blank to avoid real dialable numbers.
create temp table fixture_patients as
select t.uid,t.cohort,i,
       'syn-p-'||lpad(i::text,5,'0') id,
       case when i=1 then 'اختبار مُحَمَّد عَلي'
            when i=2 then 'اختبار مُحَمَّد عَلي'
            else 'اختبار ' || (array['أحمد','أحمد','إبراهيم','آمنة','هدى','محمد','محمّد','نور الدين','عبد الرحمن','سالم'])[1+(i%10)]
              || ' ' || (array['علي','إبراهيم','الصيد','حسن','عبد الله','سليم','أمين','يوسف','يحيى','عمر','مختار'])[1+((i/10)%11)]
       end name,
       case when i%2=1 then 'qa-A' else 'qa-B' end clinic_id
from fixture_tenants t cross join lateral generate_series(1,t.patient_count) i;

insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'patients',id,jsonb_build_object('id',id,'name',name,'phone','',
  'file_code','SYN-'||lpad(i::text,5,'0'),'clinic_id',clinic_id,
  'notes',repeat('synthetic-only ',24)),clinic_id,'1760000000000:0:fixture','fixture',i,1,false
from fixture_patients;

-- Ten historical visits per patient; varied years/months, deletion shadows,
-- exact registry links, cash/transfer receipts and a bounded subset of analysis.
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'records','syn-r-'||i||'-'||j,
 jsonb_build_object('id','syn-r-'||i||'-'||j,'patient_id',id,'patient_name',name,
   'date',(date '2021-01-01' + ((i*31+j*113)%2100))::text,'clinic',clinic_id,
   'amount',100.25,'payment',case when j%2=0 then 'تحويل' else 'كاش' end,
   'service','اختبار زيارة','isAnalysis',case when j=9 then 1 else 0 end,
   'notes',repeat('synthetic-only ',8)),
 clinic_id,'1760000000000:0:fixture','fixture',100000+i*10+j,2+i/100,
 i%17=0 and j=10
from fixture_patients cross join generate_series(1,10) j;

-- One debt for each third patient, paired with its exact origin visit.
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'records','syn-d-origin-'||i,
 jsonb_build_object('id','syn-d-origin-'||i,'patient_id',id,'patient_name',name,
 'date','2026-11-12','clinic',clinic_id,'amount',125.50,'payment','دين','isDebt',1),
 clinic_id,'1760000000000:0:fixture','fixture',200000+i,100,false
from fixture_patients where i%3=0;
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'debts','syn-d-'||i,
 jsonb_build_object('id','syn-d-'||i,'recordId','syn-d-origin-'||i,'patient_id',id,'patient_name',name,
 'date','2026-11-12','type','regular','clinic',clinic_id,'totalAmount',125.50,'paidAmount',25.25,'remaining',100.25),
 clinic_id,'1760000000000:0:fixture','fixture',210000+i,101,false
from fixture_patients where i%3=0;
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'records','syn-d-pay-'||i,
 jsonb_build_object('id','syn-d-pay-'||i,'patient_id',id,'patient_name',name,
 'date','2026-12-05','clinic',clinic_id,'amount',25.25,'payment','كاش','isDebtPayment',1,'debtId','syn-d-'||i),
 clinic_id,'1760000000000:0:fixture','fixture',220000+i,102,false
from fixture_patients where i%3=0;

insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'appointments','syn-a-'||i||'-'||j,
 jsonb_build_object('patient_id',id,'patient_name',name,'clinic_id',clinic_id,
 'date',(date '2026-12-01'+((i+j)%60))::text,
 'time',case when j=1 then '' else '10:30' end,'status','confirmed','service','اختبار موعد'),
 clinic_id,'1760000000000:0:fixture','fixture',300000+i*2+j,110,false
from fixture_patients cross join generate_series(1,2) j;
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'prosthetics','syn-pros-'||i,
 jsonb_build_object('id','syn-pros-'||i,'patient_id',id,'patient_name',name,'clinic',clinic_id,
 'date','2026-10-14','total',150.50,'payment','كاش','service','اختبار تركيب'),
 clinic_id,'1760000000000:0:fixture','fixture',400000+i,120,false
from fixture_patients where i%5=0;
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'xrays','syn-x-'||i,
 jsonb_build_object('patient_id',id,'name','synthetic metadata','file_key','fixture/'||i||'.invalid',
 'thumbnail_data','synthetic-not-an-image','data',jsonb_build_object('image','synthetic-never-send')),
 clinic_id,'1760000000000:0:fixture','fixture',500000+i,130,false
from fixture_patients where i%10=0;
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'expenses','syn-e-'||i,
 jsonb_build_object('clinic',case when i%2=1 then 'qa-A' else 'qa-B' end,
 'date',(date '2024-01-01'+(i*7)%1000)::text,'amount',10.25,'payment','كاش'),
 case when i%2=1 then 'qa-A' else 'qa-B' end,'1760000000000:0:fixture','fixture',600000+i,140,false
from fixture_tenants cross join generate_series(1,240) i;

-- Unlinked old rows deliberately match duplicate names, never assign by name.
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select uid,'records','syn-legacy-'||i,
 jsonb_build_object('patient_name',name,'date','2022-02-03','clinic',clinic_id,'amount',999),
 clinic_id,'1760000000000:0:fixture','fixture',700000+i,150,false
from fixture_patients where i=1 or i%43=0;

-- Heavy exact profile in tenant A: 42 extra visits, stable keyset ties,
-- one debt-origin and its already-accounted payment, one tombstone.
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted)
select '11111111-0000-4000-8000-000000000001','records','syn-heavy-'||lpad(j::text,2,'0'),
 jsonb_build_object('patient_id','syn-p-00001','patient_name','اختبار مُحَمَّد عَلي','date','2026-12-01',
 'clinic','qa-A','amount',50.50,'payment','كاش'),
 'qa-A','1760000000000:0:fixture','fixture',800000+j,160,false
from generate_series(1,42) j;
insert into public.sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_origin,server_seq,txid,_deleted) values
 ('11111111-0000-4000-8000-000000000001','records','syn-heavy-origin','{"id":"syn-heavy-origin","patient_id":"syn-p-00001","date":"2026-11-01","clinic":"qa-A","amount":100.25,"isDebt":1,"payment":"دين"}','qa-A','1760000000000:0:fixture','fixture',800101,161,false),
 ('11111111-0000-4000-8000-000000000001','debts','syn-heavy-debt','{"id":"syn-heavy-debt","recordId":"syn-heavy-origin","patient_id":"syn-p-00001","totalAmount":100.25,"paidAmount":27.25,"remaining":73,"type":"regular","date":"2026-11-01","clinic":"qa-A"}','qa-A','1760000000000:0:fixture','fixture',800102,161,false),
 ('11111111-0000-4000-8000-000000000001','records','syn-heavy-payment','{"id":"syn-heavy-payment","patient_id":"syn-p-00001","debtId":"syn-heavy-debt","isDebtPayment":1,"amount":27.25,"date":"2026-12-05","clinic":"qa-A","payment":"كاش"}','qa-A','1760000000000:0:fixture','fixture',800103,162,false),
 ('11111111-0000-4000-8000-000000000001','records','syn-heavy-deleted','{"patient_id":"syn-p-00001","amount":99999,"date":"2026-12-01","clinic":"qa-A"}','qa-A','1760000000000:0:fixture','fixture',800104,163,true),
 ('11111111-0000-4000-8000-000000000001','xrays','syn-heavy-xray','{"patient_id":"syn-p-00001","name":"synthetic metadata","file_key":"fixture/heavy.invalid","thumbnail_data":"synthetic-not-an-image","data":{"image":"synthetic-never-send"}}','qa-A','1760000000000:0:fixture','fixture',800105,164,false);

insert into app_private.tenant_members(user_id,tenant_id,role,permissions,active) values
 ('11111111-0000-4000-8000-000000000011','11111111-0000-4000-8000-000000000001','clinic','{"patients_records":true,"finance":false}',true),
 ('11111111-0000-4000-8000-000000000012','11111111-0000-4000-8000-000000000001','clinic','{"patients_records":false,"finance":true}',true),
 ('11111111-0000-4000-8000-000000000013','11111111-0000-4000-8000-000000000001','clinic','{"patients_records":true,"finance":true}',true),
 ('11111111-0000-4000-8000-000000000014','11111111-0000-4000-8000-000000000001','clinic','{"patients_records":true,"finance":true}',false);
insert into app_private.member_clinics
select user_id,'qa-A' from app_private.tenant_members;
analyze public.sync_rows;
