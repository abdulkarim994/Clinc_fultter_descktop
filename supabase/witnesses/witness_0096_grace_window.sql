-- شاهدُ م374 — نافذةُ إتمامِ ما بدأ بعد انتهاء الاشتراك (هجرة 0096)
--
-- 🔴 يُنفَّذ داخل معاملةٍ **تنتهي دائماً بـ`raise`** ⇒ لا صفَّ يبقى مهما
-- كانت النتيجة. والحسابُ **اصطناعيٌّ بالكامل** (مستخدمٌ يُنشأ ويُلغى معها)
-- فلا يُمَسّ حسابُ مريضٍ ولا تُقرأ بياناتُه.
--
-- شغّلْه **قبل** الهجرة: يجب أن تسقط أ وب بـ42501.
-- وشغّلْه **بعدها**: يجب أن تنجح أ وب وتسقط ج ود وهـ.

do $$
declare
  r text := '';
  v_uid uuid := '000000aa-0000-4000-8000-0000000000aa';
  v_old text; v_new text;
begin
  insert into auth.users(id, instance_id, aud, role, email)
  values (v_uid, '00000000-0000-0000-0000-000000000000',
          'authenticated', 'authenticated', 'witness-m374@invalid.test');

  -- مشترِكٌ سليمٌ أوّلاً: نزرع صفّاً موجوداً على الخادم.
  insert into public.subscriptions(user_id, status, expires_at)
  values (v_uid, 'active', now() + interval '30 days');
  perform set_config('request.jwt.claims',
    json_build_object('sub', v_uid, 'role', 'authenticated')::text, true);
  -- 🔴 السطرُ الثاني لازم: بدونه تعمل الكتلةُ كـpostgres فتتجاوز RLS
  --    والمنحَ فلا يقيس الشاهدُ شيئاً.
  perform set_config('role', 'authenticated', true);
  begin
    insert into public.sync_rows(user_id, entity, id, _hlc, payload)
    values (v_uid, 'appointments', 'appt-1', '1000:0', '{}'::jsonb);
    r := r || '[٣ مشترِكٌ سليمٌ يكتب = نجح ✅] ';
  exception when others then r := r || '[٣ سليم => ' || sqlstate || ' 🔴] ';
  end;

  -- انتهى منذ يومَين (داخل نافذة السبعة)
  perform set_config('role', 'postgres', true);
  update public.subscriptions set expires_at = now() - interval '2 days'
   where user_id = v_uid;
  v_old := (extract(epoch from (now() - interval '5 days')) * 1000)::bigint::text || ':1';
  v_new := (extract(epoch from now()) * 1000)::bigint::text || ':1';
  perform set_config('role', 'authenticated', true);

  begin
    update public.sync_rows set payload = '{"status":"arrived"}'::jsonb, _hlc = v_new
     where user_id = v_uid and entity = 'appointments' and id = 'appt-1';
    r := r || '[أ تعليمُ موعدٍ موجودٍ = نجح ✅] ';
  exception when others then r := r || '[أ موجود => ' || sqlstate || ' 🔴] ';
  end;

  begin
    insert into public.sync_rows(user_id, entity, id, _hlc, payload)
    values (v_uid, 'records', 'w-old', v_old, '{}'::jsonb);
    r := r || '[ب طابعٌ قبل الانتهاء = نجح ✅] ';
  exception when others then r := r || '[ب قبل الانتهاء => ' || sqlstate || ' 🔴] ';
  end;

  begin
    insert into public.sync_rows(user_id, entity, id, _hlc, payload)
    values (v_uid, 'records', 'w-new', v_new, '{}'::jsonb);
    r := r || '[ج إدخالٌ جديد = نجح 🔴] ';
  exception when others then r := r || '[ج جديد => ' || sqlstate || ' ✅] ';
  end;

  -- خارج النافذة: انتهى منذ ثلاثين يوماً
  perform set_config('role', 'postgres', true);
  update public.subscriptions set expires_at = now() - interval '30 days'
   where user_id = v_uid;
  perform set_config('role', 'authenticated', true);

  begin
    update public.sync_rows set payload = '{"x":2}'::jsonb
     where user_id = v_uid and entity = 'appointments' and id = 'appt-1';
    r := r || '[د بعد النافذة: تعديلٌ = نجح 🔴] ';
  exception when others then r := r || '[د بعد النافذة => ' || sqlstate || ' ✅] ';
  end;

  begin
    -- طابعٌ قديمٌ مُلفَّقٌ: النافذةُ وحدَها ما يحدّ التلاعب.
    insert into public.sync_rows(user_id, entity, id, _hlc, payload)
    values (v_uid, 'records', 'w-forged', '1:0', '{}'::jsonb);
    r := r || '[هـ طابعٌ مُلفَّقٌ قديم = نجح 🔴] ';
  exception when others then r := r || '[هـ مُلفّق => ' || sqlstate || ' ✅] ';
  end;

  raise exception 'WITNESS_AFTER %', r;
end $$;
