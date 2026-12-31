\set VERBOSITY terse
\pset format unaligned
set role authenticated; set statement_timeout='120s';
select t_as(:u) \g /dev/null
\timing on
\echo inbox
select length(get_clinic_booking_inbox_v2(null,null,30)::text) \g /dev/null
select length(get_clinic_booking_inbox_v2(null,null,30)::text) \g /dev/null
\echo bootstrap: first page of each phase
select length(bootstrap_window(current_date-60,0,null,null,null,1000,current_date-60)::text) \g /dev/null
select length(bootstrap_window(current_date-60,1,null,null,100000000,1000)::text) \g /dev/null
select length(bootstrap_window(current_date-60,3,null,null,100000000,1000)::text) \g /dev/null
select length(bootstrap_window(current_date-60,6,null,null,100000000,1000)::text) \g /dev/null
select length(bootstrap_window(current_date-60,8,null,null,100000000,1000)::text) \g /dev/null
select length(bootstrap_window(current_date-60,9,null,null,100000000,1000)::text) \g /dev/null
select length(bootstrap_window(current_date-60,10,null,null,100000000,1000)::text) \g /dev/null
select length(bootstrap_window(current_date-60,11,null,null,100000000,1000)::text) \g /dev/null
select length(bootstrap_window(current_date-60,12,null,null,100000000,1000)::text) \g /dev/null
\echo pull_tail / active / pull v2 full / pull v2 tip / high water
select count(*) from pull_tail(1000) \g /dev/null
select count(*) from list_active_patients(2,null,200) \g /dev/null
select length(pull_changes_v2(0,null,0,null,500)::text) \g /dev/null
select length(pull_changes_v2(14900,null,0,null,500)::text) \g /dev/null
select server_high_water() \g /dev/null
\echo range / month / history / list / search / view count
select length(fetch_entity_range_v2('appointments','2026-01-01','2027-12-01')::text) \g /dev/null
select count(*) from fetch_entity_month('appointments','2026-12') \g /dev/null
select count(*) from fetch_patient_history('p14','Patient 01-14') \g /dev/null
select count(*) from list_patients_page(null,null,null,20) \g /dev/null
select count(*) from search_patients_page('Patient 01-1',null,null,null,null,20) \g /dev/null
select count(*) from member_sync_rows where entity='appointments' \g /dev/null
select length(fetch_patient_history_v2('p14','Patient 01-14',null,null,null,100)::text) \g /dev/null
