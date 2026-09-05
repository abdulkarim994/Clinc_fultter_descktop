-- شاهدُ 0094 (B-05) — قبل الهجرة وبعدها. معاملةٌ تنتهي بـraise ⇒ لا أثر.
--
-- ⚠️ `apply_changes` تعيد **كائناً** مفتاحُه `results` لا مصفوفةً عارية
--    (قرأتُه خطأً أوّلَ مرّةٍ فبدت العملياتُ «مطبَّقةً» وهي مرفوضة).
-- ⚠️ صيغةُ HLC هي `<ملي>:<عدّاد>` بنقطتَين رأسيتَين (`hlc_clamp_future`
--    تقرأ `split_part(h, ':', 1)::bigint`) — والشرطةُ تُسقط النداءَ بـ22P02.
--
--  الشرطُ الذي يبنيه الشاهد: حسابٌ فعّالٌ فوق حدِّ العيادات مع قائمةٍ نشطةٍ
--  صالحة ⇒ `clinic_readonly_set` تُنتج عيادةً مقيّدة. ثمّ عمليتان على صفٍّ
--  في تلك العيادة: واحدةٌ **تذكر** العيادةَ (كانت تُرفض) وأخرى **تُغفلها**
--  (كانت تمرّ — وهي الثغرة).
do $$
declare
  u uuid;
  v_names jsonb;
  v_ro jsonb;
  v_ro_cl text;
  v_row_id text := 'b05-probe-' || gen_random_uuid()::text;
  v_res jsonb;
  r_with text := '?';
  r_without text := '?';
  r_normal text := '?';
begin
  select s.user_id into u from public.subscriptions s
   where not exists (select 1 from public.admins ad where ad.user_id = s.user_id)
     and coalesce(jsonb_array_length(public.clinic_names(s.user_id)), 0) >= 2
   order by coalesce(jsonb_array_length(public.clinic_names(s.user_id)), 0) desc
   limit 1;
  if u is null then raise exception 'WITNESS_SETUP: لا حسابَ بعيادتين'; end if;

  v_names := public.clinic_names(u);
  -- العيادةُ الأولى نشطةٌ والباقيةُ مقيّدة، والحدُّ واحد
  update public.subscriptions
     set status = 'active', expires_at = now() + interval '30 days',
         limits_override = coalesce(limits_override, '{}'::jsonb)
           || jsonb_build_object('max_clinics', 1,
                'active_clinics', jsonb_build_array(v_names->>0))
   where user_id = u;

  v_ro := public.clinic_readonly_set(u);
  if v_ro is null or jsonb_array_length(v_ro) = 0 then
    raise exception 'WITNESS_SETUP: لم تُنتج عيادةً مقيّدة';
  end if;
  v_ro_cl := v_ro->>0;

  -- صفٌّ موجودٌ في العيادة المقيّدة (تهيئةٌ بصفة postgres)
  insert into public.sync_rows (user_id, entity, id, payload, clinic_id, _hlc)
  values (u, 'records', v_row_id,
          jsonb_build_object('id', v_row_id, 'clinic_id', v_ro_cl, 'amount', 100),
          v_ro_cl, '1700000000000:0001');

  perform set_config('request.jwt.claims',
    json_build_object('sub', u, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- ① عمليةٌ **تذكر** العيادةَ المقيّدة ⇒ يجب أن تُرفض (قبل الإصلاح وبعده)
  v_res := public.apply_changes(jsonb_build_array(jsonb_build_object(
    'op_id', 'w-b05-with-' || v_row_id, 'entity', 'records', 'id', v_row_id,
    'row', jsonb_build_object('id', v_row_id, 'clinic_id', v_ro_cl,
                              'amount', 999, '_hlc', ((extract(epoch from now())*1000)::bigint)::text || ':0002'))));
  r_with := coalesce(v_res->'results'->0->>'rejected', 'طُبِّقت!');

  -- ② العمليةُ نفسُها **بلا حقل العيادة** ⇒ الثغرة: كانت تمرّ
  v_res := public.apply_changes(jsonb_build_array(jsonb_build_object(
    'op_id', 'w-b05-without-' || v_row_id, 'entity', 'records', 'id', v_row_id,
    'row', jsonb_build_object('id', v_row_id, 'amount', 777,
                              '_hlc', ((extract(epoch from now())*1000)::bigint)::text || ':0003'))));
  r_without := coalesce(v_res->'results'->0->>'rejected', 'طُبِّقت (تجاوزٌ!)');

  -- ③ صفٌّ في العيادة **النشطة** يجب أن يبقى قابلاً للتطبيق (لا حجبَ للشرعيّ)
  v_res := public.apply_changes(jsonb_build_array(jsonb_build_object(
    'op_id', 'w-b05-ok-' || v_row_id, 'entity', 'records',
    'id', 'ok-' || v_row_id,
    'row', jsonb_build_object('id', 'ok-' || v_row_id,
                              'clinic_id', v_names->>0, 'amount', 55,
                              '_hlc', ((extract(epoch from now())*1000)::bigint)::text || ':0004'))));
  r_normal := case when v_res->'results'->0 ? 'rejected'
                   then 'مرفوضة: ' || (v_res->'results'->0->>'rejected')
                   else 'طُبِّقت' end;

  raise exception
    'WITNESS_0094 · بذكر العيادة=% · بإغفالها=% · العيادةُ النشطة=%',
    r_with, r_without, r_normal;
end;
$$;
