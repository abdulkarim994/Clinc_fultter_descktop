-- Every member read, as one role; compared before/after the speed change.
\set VERBOSITY terse
set role authenticated; set statement_timeout='300s';
select t_as(:u) \g /dev/null
\echo boot
select ph, a, md5((bootstrap_window(current_date-60,ph,a,b,100000000,lim,current_date-90))::text), length((bootstrap_window(current_date-60,ph,a,b,100000000,lim,current_date-90))::text)
  from generate_series(0,13) ph cross join (values(null,null,1000),(null,'p3',40),('2025-10-01','r2',7),('d1','',25),('records','',30)) k(a,b,lim) order by ph,a nulls first,lim;
select x->'max_file_seq', x->'max_txid', x->'max_server_seq' from (select bootstrap_window(current_date-30) x) q;
\echo pull2
select md5((pull_changes_v2(lo,pt,ps,100000000,lim))::text) from (values(0,null::bigint,0,500),(0,null,0,2000),(1010,null,0,300),(6000,6010,30,50),(9000,null,0,1000),(12000,null,0,2000),(15000,null,0,2000),(0,1020,0,2000))k(lo,pt,ps,lim);
\echo pull1
select md5((pull_changes(lo,pt,ps,100000000,lim))::text) from (values(0,null::bigint,0,500),(0,null,0,2000),(1010,null,0,300),(6000,6010,30,50),(9000,null,0,1000),(15000,null,0,2000))k(lo,pt,ps,lim);
\echo tail
select n,md5(coalesce(string_agg(t::text,'|'),'')),count(t.id) from (values(5),(300),(2000))v(n) left join lateral (select * from pull_tail(n)) t on true group by n order by n;
\echo active
select m,aft,md5(coalesce(string_agg(t::text,'|'),'')),count(t.id) from (values(1,null,200),(6,null,500),(12,'p5',100))v(m,aft,l) left join lateral (select * from list_active_patients(m,aft,l)) t on true group by m,aft order by m;
\echo view
select entity,count(*),md5(string_agg(m::text,'|' order by id)) from member_sync_rows m group by 1 order by 1;
select md5(coalesce(string_agg(m::text,'|' order by id),'')) from member_sync_rows m where entity='patients' and id in('p1','p14','p27','p40','p53','p300');
\echo high
select server_high_water()-'safe', hot_window_watermark();
\echo range
select e,md5((fetch_entity_range_v2(e,'2026-01-01','2027-03-01',null,null,l,d))::text) from unnest(array['records','prosthetics','expenses','debts','appointments','patients'])e,(values(1000,true),(20,false))z(l,d) order by 1,2;
select e,md5(coalesce(string_agg(t::text,'|'),'')) from unnest(array['records','prosthetics','expenses','debts','appointments'])e left join lateral (select * from fetch_entity_month(e,to_char(current_date,'YYYY-MM'),500) union all select * from fetch_entity_range(e,'2026-01-01','2026-12-31',null,null,50)) t on true group by 1 order by 1;
\echo history
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from fetch_patient_history('p14',100) order by id) t;
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from fetch_patient_history('p14','Patient 01-14') order by id) t;
select md5(fetch_patient_history_v2('p14','Patient 01-14',null,null,null,50)::text);
\echo search
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from list_patients_page(null,null,null,50)) t;
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from list_patients_page('C03',null,null,50)) t;
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from search_patients_page('Patient 01-1',null,null,null,null,20)) t;
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from search_patients_paged('Patient',null,null,20) order by id) t;
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from search_patients_v2('Patient 01-1',20)) t;
select md5(search_debts('open')::text);
select md5(clinic_registry_match('p14','Patient 01-14')::text);
\echo hot
select md5(coalesce(string_agg(t::text,'|'),'')),count(*) from (select * from pull_hot_window(6,null,null,1000)) t;
\echo alerts
select md5(get_clinic_booking_inbox_v2(null,null,30)::text), md5(get_clinic_booking_inbox_v2(60,5,100)::text), get_clinic_booking_inbox_v2()->'unread', jsonb_array_length(get_clinic_booking_inbox_v2(null,null,100)->'events');
select md5(coalesce((select string_agg(e::text,'|' order by e->>'booking_id') from jsonb_array_elements(get_owner_booking_alerts_v2('appointments',array(select 'a'||i from generate_series(1,480) i))->'events') e),'none'));
select md5(get_booking_event_details(e.event_id)::text) from (values('00000000-0000-0000-0000-000000000000'::uuid)) e(event_id);
\echo money
select md5(coalesce(string_agg(t::text,'|'),'')) from get_monthly_summary(to_char(current_date,'YYYY-MM'),6) t;
select (account_config_probe()-'server_time');
\echo money, profile and other callers of the shared helpers
reset role; set role authenticated;
select md5(treasury_single_clinic_summary('C03',to_char(current_date,'YYYY-MM'))::text);
select md5(treasury_month_summary(to_char(current_date,'YYYY-MM'))::text);
select md5(coalesce(string_agg(t::text,'|' order by t::text),'')) from compute_money_month(to_char(current_date,'YYYY-MM'),50) t;
select md5(coalesce(string_agg(t::text,'|'),'')) from month_fingerprints(to_char(current_date-90,'YYYY-MM'),to_char(current_date,'YYYY-MM')) t;
select s, md5(clinic_profile_page_v1('p35','C03',s)::text) from unnest(array['visits','appts']) s;
select md5(clinic_profile_page_v1('p35','C03','debts')::text);
select md5(clinic_registry_search('Patient',20)::text), md5(clinic_directory_search('Patient',20)::text);
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from search_patients_by_name('Patient 01-14') order by id) t;
select md5(coalesce(string_agg(t::text,'|'),'')) from (select * from find_duplicate_phones()) t;
select md5((my_membership()-'server_now')::text);
