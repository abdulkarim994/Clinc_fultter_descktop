-- Rollback لـ 0126_sync_read_rpcs_v2.sql — دوالُّ v2 جديدةٌ فقط؛ لا شيء قديم عُدِّل.
-- العميلُ يعود تلقائياً إلى الدوال القديمة عند «function does not exist».
begin;
drop function if exists public.pull_changes_v2(bigint, bigint, bigint, bigint, integer);
drop function if exists public.fetch_entity_range_v2(text, text, text, text, text, integer, boolean);
drop function if exists public.fetch_patient_history_v2(text, text, bigint, text, text, integer);
commit;
