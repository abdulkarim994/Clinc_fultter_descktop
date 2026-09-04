-- شاهدُ الخادم لهجرة 0090 — يُنفَّذ **قبل** التطبيق (يجب أن يسقط عند «إعادةُ
-- التثبيت استهلكت مقعداً») و**بعده** (يجب أن يصل إلى WITNESS_OK).
--
-- 🔴 لا يبقى أثرٌ: الكتلةُ ترفع استثناءً في نهايتها دائماً (WITNESS_OK أو
-- ASSERT) فتُلغى المعاملةُ كلُّها — لا صفَّ يُكتب ولا يُقرأ خارج القاعدة.
-- المستخدمُ المختارُ للتمثيل حسابٌ تجريبيٌّ قائم (بيانات المشروع كلُّها
-- تجريبية بقرار المالك)، ومعرّفُه لا يُطبع.
do $$
declare
  u        uuid;
  adm      uuid;
  r        jsonb;
  n        int;
  ok       boolean;
  row_one  jsonb;
  page     jsonb;
begin
  -- مستخدمٌ نشطٌ غيرُ قريبِ الانتهاء (كي لا يقلب verify_license حالتَه).
  select s.user_id into u
    from public.subscriptions s
   where s.status in ('active','trial')
     and (s.expires_at is null or s.expires_at > now() + interval '2 days')
   order by s.created_at asc
   limit 1;
  if u is null then
    raise exception 'ASSERT precondition: لا مشتركٌ نشطٌ للتمثيل';
  end if;
  select a.user_id into adm from public.admins a limit 1;

  -- ── تمثيلُ المستخدم: auth.uid() = u داخل هذه المعاملة فقط ──
  perform set_config('request.jwt.claims',
                     json_build_object('sub', u, 'role', 'authenticated')::text,
                     true);
  if (select auth.uid()) is distinct from u then
    raise exception 'ASSERT precondition: auth.uid() لم يُمثَّل';
  end if;

  -- لوحٌ نظيف: كلُّ أجهزته مُبطَلةٌ (يُلغى مع المعاملة) وحدُّه جهازان.
  update public.devices set revoked = true where user_id = u and revoked = false;
  update public.subscriptions
     set limits_override = coalesce(limits_override, '{}'::jsonb)
                           || '{"max_devices": 2}'::jsonb
   where user_id = u;

  -- ١) الجهازُ A (بصمة H1) — مقعدٌ أوّل.
  r := public.verify_license('{"device_id":"dW0A","hw_id":"hW0H1","platform":"android","app_version":"w"}'::jsonb);
  if (r->>'device_enforced')::boolean is distinct from true then
    raise exception 'ASSERT precondition: enforce_devices مطفأ على الخادم — الشاهدُ يحتاجه مفعَّلاً';
  end if;
  if (r->>'device_block')::boolean then
    raise exception 'ASSERT 1: الجهازُ الأوّل حُجب';
  end if;

  -- ٢) الجهازُ B (بصمة H2) — مقعدٌ ثانٍ؛ العدُّ 2.
  r := public.verify_license('{"device_id":"dW0B","hw_id":"hW0H2","platform":"android","app_version":"w"}'::jsonb);
  if (r->>'device_block')::boolean or (r->>'device_count')::int <> 2 then
    raise exception 'ASSERT 2: الجهازُ الثاني: block=% count=%', r->>'device_block', r->>'device_count';
  end if;

  -- ٣) 🔴 إعادةُ تثبيت A: معرّفُ تنصيبٍ جديد C بالبصمة H1 نفسِها ⇒ يجب أن
  --    يُعاد استعمالُ مقعد A: لا حجبٌ والعدُّ يبقى 2.
  r := public.verify_license('{"device_id":"dW0C","hw_id":"hW0H1","platform":"android","app_version":"w"}'::jsonb);
  if (r->>'device_block')::boolean or (r->>'device_count')::int <> 2 then
    raise exception 'ASSERT 3: إعادةُ التثبيت استهلكت مقعداً — block=% count=%',
      r->>'device_block', r->>'device_count';
  end if;
  if r->>'hw_seat' is distinct from 'reused' then
    raise exception 'ASSERT 3b: hw_seat=% (المتوقَّع reused)', r->>'hw_seat';
  end if;
  select count(*) into n from public.devices
   where user_id = u and revoked = false and hw_id = 'hW0H1' and device_id = 'dW0C';
  if n <> 1 then
    raise exception 'ASSERT 3c: صفُّ المقعد لم يُنقل إلى معرّف التنصيب الجديد (n=%)', n;
  end if;

  -- ٤) جهازٌ فيزيائيٌّ ثالث D (بصمة H3) ⇒ يُحجب.
  r := public.verify_license('{"device_id":"dW0D","hw_id":"hW0H3","platform":"android","app_version":"w"}'::jsonb);
  if not (r->>'device_block')::boolean then
    raise exception 'ASSERT 4: الجهازُ الثالث لم يُحجب (count=%)', r->>'device_count';
  end if;

  -- ٥) الخروجُ من C لا يحرّر المقعد: release false والعدُّ 2.
  ok := public.release_my_device('dW0C');
  select count(*) into n from public.devices where user_id = u and revoked = false;
  if ok or n <> 2 then
    raise exception 'ASSERT 5: الخروجُ حرّر المقعد — release=% active=%', ok, n;
  end if;

  -- ٦) حارسُ الأشعة على الخادم.
  update public.subscriptions
     set limits_override = limits_override || '{"allow_xray": false}'::jsonb
   where user_id = u;
  r := public.storage_can_upload(1024);
  if (r->>'allowed')::boolean or r->>'reason' is distinct from 'xray_disabled' then
    raise exception 'ASSERT 6: الرفعُ مسموحٌ رغم إيقاف الأشعة: %', r::text;
  end if;
  update public.subscriptions
     set limits_override = limits_override || '{"allow_xray": true}'::jsonb
   where user_id = u;
  r := public.storage_can_upload(0);
  if r->>'reason' = 'xray_disabled' then
    raise exception 'ASSERT 6b: الأشعةُ مسموحةٌ لكنَّ الخادم يرفض';
  end if;

  -- ٧) صفُّ المستخدم الواحد للوحة = صفُّه في الصفحة (بشكلٍ مطابق).
  if adm is null then
    raise exception 'ASSERT precondition: لا مشرفَ للتمثيل';
  end if;
  perform set_config('request.jwt.claims',
                     json_build_object('sub', adm, 'role', 'authenticated')::text,
                     true);
  row_one := public.admin_user_row(u);
  if row_one->>'user_id' is distinct from u::text then
    raise exception 'ASSERT 7: admin_user_row أعاد مستخدماً آخر';
  end if;
  if (row_one->>'device_count')::int <> 2 then
    raise exception 'ASSERT 7b: device_count=% (المتوقَّع 2)', row_one->>'device_count';
  end if;
  page := public.admin_users_page(200, 0);
  select exists (
    select 1 from jsonb_array_elements(page->'rows') e where e = row_one
  ) into ok;
  if not ok then
    raise exception 'ASSERT 7c: صفُّ admin_user_row لا يطابق صفَّ admin_users_page';
  end if;

  -- ٨) النشرُ الفوري.
  if not exists (select 1 from pg_publication_tables where pubname='supabase_realtime'
                   and schemaname='public' and tablename in ('subscriptions','storage_usage')
                 having count(*) = 2) then
    raise exception 'ASSERT 8: الجدولان غيرُ منشورَين في supabase_realtime';
  end if;

  raise exception 'WITNESS_OK — كلُّ الشواهد الثمانية مرّت (والمعاملةُ تُلغى الآن عمداً)';
end $$;
