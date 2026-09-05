-- شاهدُ القبول لـ0091 — «الرفضُ لا يمنع العمليات الشرعية».
-- كلُّ شيءٍ داخل معاملةٍ تُلغى دائماً (تنتهي بـraise) فلا يبقى أثرٌ.
do $$
declare
  u uuid;          -- مستخدمٌ عاديّ (غيرُ مسؤول)
  adm uuid;        -- مسؤولٌ موثَّق
  other uuid;      -- حسابٌ آخر
  r_self      text := 'لم يُجرَّب';
  r_lic       text := 'لم يُجرَّب';
  r_ro        text := 'لم يُجرَّب';
  r_mystorage text := 'لم يُجرَّب';
  r_canupload text := 'لم يُجرَّب';
  r_admin     text := 'لم يُجرَّب';
  r_guard     text := 'لم يُجرَّب';
begin
  select s.user_id into u from public.subscriptions s
   where not exists (select 1 from public.admins ad where ad.user_id = s.user_id)
   order by s.user_id limit 1;
  select ad.user_id into adm from public.admins ad limit 1;
  select s.user_id into other from public.subscriptions s
   where s.user_id <> u order by s.user_id limit 1;

  -- ══ بصفة مستخدمٍ عاديّ ══
  perform set_config('request.jwt.claims',
    json_build_object('sub', u, 'role', 'authenticated')::text, true);

  begin perform public.effective_features(u);      r_self := 'نجح';
  exception when others then r_self := 'سقط: ' || sqlstate; end;

  begin perform public.license_allows_sync(u);     r_lic := 'نجح';
  exception when others then r_lic := 'سقط: ' || sqlstate; end;

  begin perform public.clinic_readonly_set(u);     r_ro := 'نجح';
  exception when others then r_ro := 'سقط: ' || sqlstate; end;

  begin perform public.clinics_guard(u, 1);        r_guard := 'نجح';
  exception when others then r_guard := 'سقط: ' || sqlstate; end;

  -- المسارُ الذي يستعمله التطبيقُ فعلاً: DEFINER يستدعي المساعدَ المسحوب
  begin perform public.get_my_storage();           r_mystorage := 'نجح';
  exception when others then r_mystorage := 'سقط: ' || sqlstate; end;

  -- المسارُ الذي يستعمله العاملُ: بوابةُ الحصة
  begin perform public.storage_can_upload(1024);   r_canupload := 'نجح';
  exception when others then r_canupload := 'سقط: ' || sqlstate; end;

  -- ══ بصفة مسؤول: القراءةُ العابرةُ **مشروعة** ══
  perform set_config('request.jwt.claims',
    json_build_object('sub', adm, 'role', 'authenticated')::text, true);
  begin perform public.effective_features(other);  r_admin := 'نجح';
  exception when others then r_admin := 'سقط: ' || sqlstate; end;

  raise exception
    'WITNESS_ACCEPT · ذاتي=% · ترخيص=% · عياداتُ القراءة=% · حارسُ العيادات=% · مخزني=% · بوابةُ الرفع=% · مسؤولٌ عابر=%',
    r_self, r_lic, r_ro, r_guard, r_mystorage, r_canupload, r_admin;
end;
$$;
