-- Synthetic tenants only. No real person, phone, e-mail or key.
\set ON_ERROR_STOP 1
set session_replication_role=replica;
create or replace function public.t_uid(n int) returns uuid language sql immutable as $$ select ('00000000-0000-4000-8000-'||lpad(n::text,12,'0'))::uuid $$;
insert into auth.users(id,email) select public.t_uid(n),'user'||n||'@example.test' from generate_series(1,20) n;
insert into auth.sessions(id,user_id) select public.t_uid(1000+n),public.t_uid(n) from generate_series(1,20) n;
-- 1 owner; 2 clinic C03 no grants; 3 C03 records+finance; 4 C03+C04 records; 5 C03 finance; 6 internal admin; 7 revoked; 8 clinic without clinics
-- 11 other owner; 12 its clinic account (same clinic name C03)
insert into app_private.tenant_members(user_id,tenant_id,role,label,active,revoked_at,permissions) values
 (t_uid(2),t_uid(1),'clinic','عيادة ٣',true,null,'{"patients_records":false,"finance":false,"xrays":false,"inventory":false}'),
 (t_uid(3),t_uid(1),'clinic','C03 full',true,null,'{"patients_records":true,"finance":true,"xrays":false,"inventory":false}'),
 (t_uid(4),t_uid(1),'clinic','C03+C04',true,null,'{"patients_records":true,"finance":false,"xrays":true,"inventory":false}'),
 (t_uid(5),t_uid(1),'clinic','C03 fin',true,null,'{"patients_records":false,"finance":true,"xrays":false,"inventory":true}'),
 (t_uid(6),t_uid(1),'admin','admin',true,null,'{}'),
 (t_uid(7),t_uid(1),'clinic','revoked',false,now(),'{"patients_records":true,"finance":true}'),
 (t_uid(8),t_uid(1),'clinic','none',true,null,'{"patients_records":true,"finance":true}'),
 (t_uid(12),t_uid(11),'clinic','other',true,null,'{"patients_records":true,"finance":true}');
insert into app_private.member_clinics values (t_uid(2),'C03'),(t_uid(3),'C03'),(t_uid(4),'C03'),(t_uid(4),'C04'),(t_uid(5),'C03'),(t_uid(7),'C03'),(t_uid(12),'C03');
create or replace function public.t_seed(p_owner uuid,np int,na int,nr int) returns void language plpgsql as $f$
declare tag text := right(p_owner::text,2);
begin
 insert into sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_deleted,txid,updated_at)
 select p_owner,'patients','p'||i,jsonb_build_object('id','p'||i,'name','Patient '||tag||'-'||i,'phone','09'||lpad((i*7919%100000000)::text,8,'0'),
   'file_code','F'||lpad(i::text,6,'0'),'clinic',c,'clinic_id',c,'total_paid',i%900,'notes',repeat('n',60),'_mod',i), c, lpad(i::text,20,'0'), i%97=0, 1000+i/20, now()-((np-i)%900||' days')::interval
 from (select i, case when i%10=0 then null else 'C'||lpad((1+i%12)::text,2,'0') end c from generate_series(1,np) i) q;
 insert into sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_deleted,txid,updated_at)
 select p_owner,'appointments','a'||i,jsonb_build_object('id','a'||i,'patient_id','p'||(1+i*13%np),'patient_name','Patient '||tag||'-'||(1+i*13%np),
   'date',to_char(current_date+14-(i%700),'YYYY-MM-DD'),'time',lpad((8+i%10)::text,2,'0')||':30','clinic',c,'clinic_id',c,'service','S'||i%9,'status',(array['scheduled','completed','cancelled','upcoming'])[1+i%4],'price',i%300),c,lpad(i::text,20,'0'),i%83=0,6000+i/10,now()-(i%700||' days')::interval
 from (select i,'C'||lpad((1+i%12)::text,2,'0') c from generate_series(1,na) i) q;
 insert into sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_deleted,txid,updated_at)
 select p_owner,'records','r'||i,jsonb_build_object('id','r'||i,'patient_id',case when i%5=0 then null else 'p'||(1+i*17%np) end,'patient_name','Patient '||tag||'-'||(1+i*17%np),
   'date',case when i%211=0 then null else to_char(current_date-(i%700),'YYYY-MM-DD') end,'clinic',c,'clinic_id',c,'diagnosis','dx'||i,'amount',i%500,'incomeDate',to_char(current_date-(i%700),'YYYY-MM-DD'),'debtId',case when i%9=0 then 'd'||(1+i%(nr/5)) end,
   'data',jsonb_build_object('treatment','x','cost',5)::text),c,lpad(i::text,20,'0'),i%89=0,9000+i/10,now()-(i%700||' days')::interval
 from (select i,'C'||lpad((1+i%12)::text,2,'0') c from generate_series(1,nr) i) q;
 insert into sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_deleted,txid)
 select p_owner,'prosthetics','x'||i,jsonb_build_object('id','x'||i,'patient_id','p'||(1+i*19%np),'patient_name','Patient '||tag||'-'||(1+i*19%np),'date',to_char(current_date-(i%700),'YYYY-MM-DD'),'clinic',c,'clinic_id',c,'labValue',i%90,'tooth','11'),c,lpad(i::text,20,'0'),false,12000+i/10
 from (select i,'C'||lpad((1+i%12)::text,2,'0') c from generate_series(1,nr/6) i) q;
 insert into sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_deleted,txid)
 select p_owner,'debts','d'||i,jsonb_build_object('id','d'||i,'patient_id','p'||(1+i*23%np),'patient_name','Patient '||tag||'-'||(1+i*23%np),'date',to_char(current_date-(i%700),'YYYY-MM-DD'),'clinic',c,'clinic_id',c,'total',300,'amount',300,'paidAmount',case when i%2=0 then 300 else 100 end,'remaining',case when i%2=0 then 0 else 200 end,'status',case when i%2=0 then 'paid' else 'open' end,'prostheticId',case when i%4=1 then 'x'||(1+i%(nr/6)) end,'notes','clinical','installments',jsonb_build_array(jsonb_build_object('id','i1','amount',100,'date','2026-01-01','note','private'))),c,lpad(i::text,20,'0'),false,13000+i/10
 from (select i,'C'||lpad((1+i%12)::text,2,'0') c from generate_series(1,nr/5) i) q;
 insert into sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_deleted,txid)
 select p_owner,e,left(e,2)||i,jsonb_build_object('id',left(e,2)||i,'date',to_char(current_date-(i%400),'YYYY-MM-DD'),'clinic',c,'clinic_id',c,'amount',i%70,'patient_id',case when e='queue_patients' then 'p'||(1+i*29%np) end,'patient_name','Patient '||tag||'-'||(1+i*29%np),'state','waiting'),case when i%40=0 then null else c end,lpad(i::text,20,'0'),false,14000+i/10
 from (select e,i,'C'||lpad((1+i%12)::text,2,'0') c from generate_series(1,nr/12) i, unnest(array['expenses','queue_patients','xrays','inventory','employees','staff']) e) q;
 insert into sync_rows(user_id,entity,id,payload,clinic_id,_hlc,_deleted,txid)
 select p_owner,'settings',id,jsonb_build_object('id',id,'value',v),null,'1',false,15000 from (values
  ('app.config',jsonb_build_object('centerName','Center '||tag,'clinics',jsonb_build_array('C01','C02','C03'),'rates','secret','bookingSystem','queue')),
  ('cfg:s:centerName',jsonb_build_object('v','Center '||tag)),('cfg:s:setupStep','{"v":3}'),('cfg:s:bookingSystem','{"v":"traditional"}'),('cfg:s:doctorPct','{"v":40}'),('staff:1','{"v":"pin"}'),('stafflock:1','{"v":1}')) t(id,v)
 union all select p_owner,'settings','cfg:l:clinics:'||i,jsonb_build_object('id','cfg:l:clinics:'||i,'value',jsonb_build_object('v','C'||lpad(i::text,2,'0'))),null,'1',false,15000 from generate_series(1,12) i;
end $f$;
select t_seed(t_uid(1),:np,:na,:nr); select t_seed(t_uid(11),2000,1500,1200);
insert into app_private.patient_directory(tenant_id,patient_key,display_name,norm_name,file_code,phone_norm,clinic_ids,last_activity,registered)
 select user_id,id,payload->>'name',norm_name(payload->>'name'),payload->>'file_code',norm_phone(payload->>'phone'),case when clinic_id is null then '{}' else array[clinic_id] end,'2026-01-01',true from sync_rows where entity='patients' and not _deleted on conflict do nothing;
-- alert history
with b as (select s.*,row_number() over(order by id) rn from sync_rows s where user_id=t_uid(1) and entity='appointments' and clinic_id='C03' and not _deleted limit 120),
 e as (insert into app_private.booking_events(tenant_id,entity,booking_id,clinic_id,revision,recipient_ids) select user_id,entity,id,clinic_id,server_seq,array[t_uid(2),t_uid(3),t_uid(4)] from b returning *),
 r as (insert into app_private.booking_event_recipients(event_id,user_id,tenant_id,delivered_at,read_at) select event_id,u,tenant_id,case when event_seq%3>0 then now() end,case when event_seq%3=2 then now() end from e,unnest(recipient_ids) u)
 insert into app_private.booking_delivery_outbox(event_id,recipient_id,state) select event_id,u,'sent' from e,unnest(recipient_ids) u;
insert into public.plans(code) select 'x' where false;
set session_replication_role=origin;
create or replace function public.t_as(n int) returns void language sql as $$ select set_config('request.jwt.claims',json_build_object('sub',t_uid(n),'role','authenticated','session_id',t_uid(1000+n))::text,false) $$;
grant execute on function public.t_as(int),public.t_uid(int) to public;
vacuum (analyze);
select user_id,count(*) from sync_rows group by 1;
