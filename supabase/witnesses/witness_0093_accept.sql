-- شاهدُ قبولِ 0093: التفريغُ **مسموحٌ** لحسابٍ تحت الحدّ (لا حجبَ للشرعيّ).
do $$
declare u uuid; v_names int; r text := '?'; r2 text := '?';
begin
  select s.user_id, coalesce(jsonb_array_length(public.clinic_names(s.user_id)), 0)
    into u, v_names
    from public.subscriptions s
   where not exists (select 1 from public.admins ad where ad.user_id = s.user_id)
     and coalesce(jsonb_array_length(public.clinic_names(s.user_id)), 0) >= 2
   order by 2 desc limit 1;
  -- حدٌّ **أعلى** من عدد العيادات ⇒ الحسابُ تحت الحدّ
  update public.subscriptions
     set status='active', expires_at = now() + interval '30 days',
         limits_override = coalesce(limits_override,'{}'::jsonb)
           || jsonb_build_object('max_clinics', v_names + 5,
                                 'active_clinics', jsonb_build_array('ع1'))
   where user_id = u;
  perform set_config('request.jwt.claims',
    json_build_object('sub', u, 'role','authenticated')::text, true);
  perform set_config('role','authenticated', true);
  begin perform public.set_active_clinics(null); r := 'نجح';
  exception when others then r := 'سقط ' || sqlstate; end;
  -- وتعيينُ قائمةٍ صالحةٍ يعمل أيضاً
  begin perform public.set_active_clinics(jsonb_build_array('ع1')); r2 := 'نجح';
  exception when others then r2 := 'سقط ' || sqlstate; end;
  raise exception 'WITNESS_0093_ACCEPT · تفريغٌ تحت الحدّ=% · تعيينُ قائمةٍ صالحة=%', r, r2;
end $$;
