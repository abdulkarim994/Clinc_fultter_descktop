-- ============================================================================
-- 0070 — م192/د: قراءة عيادات مستخدمٍ للّوحة (لحوار «العيادات النشطة»)
-- ============================================================================
--  اللوحة تحتاج — قبل أن تغيّر القائمة النشطة — أن ترى: كل عيادات الحساب
--  (من صف الإعدادات المُزامَن)، والقائمة النشطة الحالية، وحدّ الخطة،
--  والمساحة الإضافية الحالية (لحوار «مساحة إضافية» في الشاشة نفسها).
--  قراءةٌ خالصة خلف حارس الإدارة — لا تمسّ شيئاً.

create or replace function public.admin_get_clinics(p_user uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_email  text := public._admin_guard();
  v_eff    jsonb := coalesce(public.effective_features(p_user), '{}'::jsonb);
  v_all    jsonb;
begin
  select payload->'value'->'clinics' into v_all
    from public.sync_rows
   where user_id = p_user and entity = 'settings' and id = 'app.config'
     and coalesce(_deleted, false) = false;

  return jsonb_build_object(
    'clinics',        coalesce(
                        case when jsonb_typeof(v_all) = 'array' then v_all end,
                        '[]'::jsonb),
    'active_clinics', coalesce(
                        case when jsonb_typeof(v_eff->'active_clinics') = 'array'
                             then v_eff->'active_clinics' end,
                        '[]'::jsonb),
    'max_clinics',    nullif(v_eff->>'max_clinics', '')::int,
    'extra_storage_mb', coalesce(
                        nullif(v_eff->>'extra_storage_mb', '')::bigint, 0),
    'readonly',       coalesce(public.clinic_readonly_set(p_user), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.admin_get_clinics(uuid) from public, anon;
grant execute on function public.admin_get_clinics(uuid) to authenticated;
