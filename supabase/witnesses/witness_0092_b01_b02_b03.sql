-- شاهدُ 0092 (B-01 · B-02 · B-03) — قبل الهجرة وبعدها.
--
-- 🔴 ينتحل **دورَ `authenticated` نفسَه** (`set_config('role', …)`) لا دورَ
-- postgres: لأنّ postgres يتجاوز RLS والمنحَ فيمرُّ كلُّ شيءٍ فلا يقيس شيئاً.
-- وكلُّ شيءٍ داخل معاملةٍ تنتهي بـ`raise` ⇒ حتى تعليقُ الاشتراك يُلغى.
do $$
declare
  u uuid;
  r_sync    text := '?';
  r_device  text := '?';
  r_delta   text := '?';
  r_read    text := '?';
begin
  -- حسابٌ عاديٌّ (غيرُ مسؤول) له اشتراك
  select s.user_id into u from public.subscriptions s
   where not exists (select 1 from public.admins ad where ad.user_id = s.user_id)
   order by s.user_id limit 1;
  if u is null then raise exception 'WITNESS_SETUP_FAILED'; end if;

  -- تعليقُ الاشتراك مؤقّتاً (يُلغى مع المعاملة) — هذه حالةُ التقرير حرفياً
  update public.subscriptions
     set status = 'expired', expires_at = now() - interval '1 day'
   where user_id = u;

  -- ══ انتحالُ هويةِ المستخدم ودورِه ══
  perform set_config('request.jwt.claims',
    json_build_object('sub', u, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- ① B-01: إدراجٌ مباشرٌ في sync_rows بمشتركٍ منتهٍ
  begin
    -- الأعمدةُ الإلزاميةُ بلا افتراضيّ: entity · id · _hlc (مقيسةٌ من الكتالوج؛
    -- إغفالُ _hlc أسقط أوّلَ تشغيلٍ بـ23502 فقاس عموداً ناقصاً لا تفويضاً).
    insert into public.sync_rows (user_id, entity, id, payload, _hlc)
    values (u, 'witness_probe', 'w-' || gen_random_uuid()::text,
            '{"probe":"m365"}'::jsonb,
            to_char(now(), 'YYYYMMDDHH24MISSMS') || '-witness');
    r_sync := 'نجح (تجاوزٌ!)';
  exception
    when insufficient_privilege then r_sync := 'محجوب 42501';
    when others then r_sync := 'محجوب ' || sqlstate;
  end;

  -- ② B-02: إدراجُ مقعدِ جهازٍ ذاتيّاً
  begin
    insert into public.devices (user_id, device_id, platform, first_seen, last_seen)
    values (u, 'witness-seat', 'probe', now(), now());
    r_device := 'نجح (تجاوزٌ!)';
  exception
    when insufficient_privilege then r_device := 'محجوب 42501';
    when others then r_device := 'محجوب ' || sqlstate;
  end;

  -- ③ B-03: تخفيضُ العدّاد المعتمد بنداءٍ من العميل
  begin
    perform public.record_storage_delta(-1048576, -1);
    r_delta := 'نجح (تجاوزٌ!)';
  exception
    when insufficient_privilege then r_delta := 'محجوب 42501';
    when others then r_delta := 'محجوب ' || sqlstate;
  end;

  -- ④ الحفاظُ على القراءة: «حجبٌ بلا مخرجٍ ممنوع» — المنتهي يقرأ بياناته
  begin
    perform count(*) from public.sync_rows where user_id = u;
    r_read := 'نجح';
  exception when others then r_read := 'سقط ' || sqlstate;
  end;

  raise exception
    'WITNESS_0092 · sync_rows=% · devices=% · storage_delta=% · قراءةُ المنتهي=%',
    r_sync, r_device, r_delta, r_read;
end;
$$;
