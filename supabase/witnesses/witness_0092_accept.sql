-- شاهدُ القبول لـ0092 — «معاييرُ الرفض لا تمنع العمليات الشرعية».
-- كلُّ شيءٍ في معاملةٍ تنتهي بـ`raise` ⇒ لا أثرَ باقياً.
do $$
declare
  u uuid;
  r_active_write text := '?';
  r_apply        text := '?';
  r_verify       text := '?';
  r_report       text := '?';
  r_getstorage   text := '?';
  r_canupload    text := '?';
begin
  -- مستخدمٌ عاديٌّ **فعّالُ الاشتراك** (نضمن فعاليتَه مؤقّتاً ثم يُلغى)
  select s.user_id into u from public.subscriptions s
   where not exists (select 1 from public.admins ad where ad.user_id = s.user_id)
   order by s.user_id limit 1;
  update public.subscriptions
     set status = 'active', expires_at = now() + interval '30 days'
   where user_id = u;

  perform set_config('request.jwt.claims',
    json_build_object('sub', u, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- ① الكتابةُ المشروعةُ لمشتركٍ فعّال تمرّ (البوابةُ لا تحجب الشرعيّ)
  begin
    insert into public.sync_rows (user_id, entity, id, payload, _hlc)
    values (u, 'witness_probe', 'ok-' || gen_random_uuid()::text,
            '{"probe":"accept"}'::jsonb,
            to_char(now(), 'YYYYMMDDHH24MISSMS') || '-accept');
    r_active_write := 'نجح';
  exception when others then r_active_write := 'سقط ' || sqlstate; end;

  -- ② مسارُ المزامنة الرسميّ (دفعةٌ فارغةٌ = لا صفوفَ، والبوابةُ تُقيَّم)
  begin
    perform public.apply_changes('[]'::jsonb);
    r_apply := 'نجح';
  exception when others then r_apply := 'سقط ' || sqlstate || ' / ' || sqlerrm; end;

  -- ③ الترخيصُ والمقاعد: DEFINER يكتب `devices` رغم سحبِ المنح من العميل
  begin
    perform public.verify_license(jsonb_build_object(
      'device_id', 'witness-accept-dev', 'platform', 'probe',
      'model', 'witness', 'app_version', '2304'));
    r_verify := 'نجح';
  exception when others then r_verify := 'سقط ' || sqlstate; end;

  -- ④ تقريرُ المخزن: DEFINER يكتب storage_by_device رغم السحب
  begin
    perform public.report_my_storage(1024, 1, 'witness-accept-dev');
    r_report := 'نجح';
  exception when others then r_report := 'سقط ' || sqlstate; end;

  -- ⑤ قراءاتُ المخزن التي يستعملها التطبيقُ والعامل
  begin perform public.get_my_storage(p_device_id => 'witness-accept-dev');
    r_getstorage := 'نجح';
  exception when others then r_getstorage := 'سقط ' || sqlstate; end;

  begin perform public.storage_can_upload(2048); r_canupload := 'نجح';
  exception when others then r_canupload := 'سقط ' || sqlstate; end;

  raise exception
    'WITNESS_0092_ACCEPT · كتابةُ الفعّال=% · apply_changes=% · verify_license=% · report_my_storage=% · get_my_storage=% · storage_can_upload=%',
    r_active_write, r_apply, r_verify, r_report, r_getstorage, r_canupload;
end;
$$;
