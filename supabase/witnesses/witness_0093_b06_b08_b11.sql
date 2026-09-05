-- شاهدُ 0093 (B-06 · B-08 · B-11) — قبل الهجرة وبعدها. معاملةٌ تنتهي بـraise.
do $$
declare
  u uuid;
  v_names int;
  r_clear   text := '?';
  r_purge0  text := '?';
  r_purgex  text := '?';
  r_del_has text := '?';
begin
  -- 🔴 حسابٌ **له عيادتان على الأقلّ**: شرطُ B-06 «فوق الحدّ» لا يتحقّق على
  -- حسابٍ بلا عيادات، وأوّلُ تشغيلٍ اختار حساباً فارغاً فقاس لا شيء.
  select s.user_id, coalesce(jsonb_array_length(public.clinic_names(s.user_id)), 0)
    into u, v_names
    from public.subscriptions s
   where not exists (select 1 from public.admins ad where ad.user_id = s.user_id)
     and coalesce(jsonb_array_length(public.clinic_names(s.user_id)), 0) >= 2
   order by coalesce(jsonb_array_length(public.clinic_names(s.user_id)), 0) desc
   limit 1;
  if u is null then raise exception 'WITNESS_SETUP: لا حسابَ بعيادتين'; end if;
  update public.subscriptions
     set status = 'active',
         expires_at = now() + interval '30 days',
         limits_override = coalesce(limits_override, '{}'::jsonb)
           || jsonb_build_object('max_clinics', greatest(v_names - 1, 1),
                                 'active_clinics', jsonb_build_array('ع1'))
   where user_id = u;

  perform set_config('request.jwt.claims',
    json_build_object('sub', u, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- تفريغُ القائمة النشطة وحسابُه فوق الحدّ
  begin
    perform public.set_active_clinics(null);
    r_clear := 'نجح (فشلٌ باتجاه السماح!)';
  exception when others then r_clear := 'مرفوض ' || sqlstate; end;

  -- ② B-08: purge_rows بصفر أيامٍ بصفة العميل
  begin
    perform public.purge_rows('[]'::jsonb, 0);
    r_purge0 := 'نجح (مدخلٌ بديل!)';
  exception
    when insufficient_privilege then r_purge0 := 'محجوب 42501';
    when others then r_purge0 := 'محجوب ' || sqlstate;
  end;

  -- والمسارُ الذي يستعمله التطبيقُ فعلاً يجب أن يبقى يعمل
  begin
    perform public.purge_expired(7, 30);
    r_purgex := 'نجح';
  exception when others then r_purgex := 'سقط ' || sqlstate; end;

  -- ③ B-11: هل client_errors في قائمة تنظيف حذف الحساب؟ (فحصُ مصدرٍ لا حذف)
  select case when exists (
    select 1 from pg_proc p
     where p.pronamespace = 'public'::regnamespace
       and p.proname = 'delete_my_account'
       and p.prosrc like '%client_errors%')
    then 'مذكور' else 'غائب' end
    into r_del_has;

  raise exception
    'WITNESS_0093 · تفريغُ العيادات=% · purge_rows(0)=% · purge_expired=% · client_errors في الحذف=%',
    r_clear, r_purge0, r_purgex, r_del_has;
end;
$$;
