-- Rollback لـ 0110_search_patients_v2.sql — يُسقط فقط دالةَ البحث الموحّد الجديدة.
-- لا يُسقط norm_name / norm_phone ولا فهارس trigram لأنها قائمةٌ قبل 0110 (من 0107).
begin;
drop function if exists public.search_patients_v2(text, integer, text, text, integer);
commit;
