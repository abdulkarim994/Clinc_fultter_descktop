-- شاهدُ 0091 (B-04) — يُشغَّل **قبل** الهجرة و**بعدها**.
--
-- ينتهي دائماً بـ`raise exception` فلا يبقى صفٌّ مهما كانت النتيجة.
-- ولا يطبع معرّفَ مستخدمٍ ولا بريداً ولا محتوى صفّ — نتيجةً منطقيةً فقط.
--
--  قبل الهجرة  ⇒ WITNESS_BEFORE: LEAK_CONFIRMED (حسابٌ قرأ خصائصَ غيره)
--  بعد الهجرة  ⇒ WITNESS_AFTER: BLOCKED (الحارسُ رفع 42501)

do $$
declare
  a uuid;
  b uuid;
  got jsonb;
  leaked boolean := false;
  blocked boolean := false;
  quota_direct boolean := null;
  self_ok boolean := false;
begin
  -- حسابان مختلفان لهما اشتراكٌ (بياناتٌ تجريبية بقرار المالك).
  -- 🔴 A **غيرُ مسؤول** بقصد: الحارسُ يسمح للمسؤول بحقّ، فاختيارُ مسؤولٍ
  -- يجعل الشاهدَ يقيس صلاحيةً مشروعةً لا تسريباً (وقع فعلاً في أوّل تشغيل).
  select s.user_id into a from public.subscriptions s
   where not exists (select 1 from public.admins ad where ad.user_id = s.user_id)
   order by s.user_id limit 1;
  -- وB له اشتراكٌ غيرُ فارغٍ كي يكون التسريبُ مرئياً لو وقع.
  select s.user_id into b from public.subscriptions s
   where s.user_id <> a
     and coalesce(s.features, '{}'::jsonb) <> '{}'::jsonb
   order by s.user_id limit 1;
  if b is null then
    select s.user_id into b from public.subscriptions s
     where s.user_id <> a order by s.user_id limit 1;
  end if;
  if a is null or b is null then
    raise exception 'WITNESS_SETUP_FAILED: حسابان مطلوبان';
  end if;

  -- تمثيلُ الحساب A كمستخدمٍ عاديّ (يقرؤه auth.uid()).
  perform set_config('request.jwt.claims',
    json_build_object('sub', a, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- ① القراءةُ العابرة: A يطلب خصائصَ B
  begin
    got := public.effective_features(b);
    leaked := got is not null;
  exception
    when insufficient_privilege then blocked := true;
    when others then
      raise exception 'WITNESS_UNEXPECTED: % / %', sqlstate, sqlerrm;
  end;

  -- ② الذاتيةُ يجب أن تبقى تعمل: A يطلب خصائصَ نفسِه
  begin
    perform public.effective_features(a);
    self_ok := true;
  exception when others then self_ok := false;
  end;

  -- ③ المساعدُ المسحوب: نداءٌ مباشرٌ لـstorage_quota_bytes بصفة العميل
  begin
    perform public.storage_quota_bytes(b);
    quota_direct := true;      -- ما زال منشوراً (قبل الهجرة)
  exception
    when insufficient_privilege then quota_direct := false;  -- سُحب (بعدها)
    when others then quota_direct := true;
  end;

  if leaked then
    raise exception
      'WITNESS_BEFORE: LEAK_CONFIRMED · self_ok=% · quota_exec=%',
      self_ok, quota_direct;
  end if;
  if blocked then
    raise exception
      'WITNESS_AFTER: BLOCKED · self_ok=% · quota_exec=%',
      self_ok, quota_direct;
  end if;
  raise exception
    'WITNESS_INCONCLUSIVE: لا تسريبَ ولا رفضٌ (اشتراكُ B فارغٌ؟) · self_ok=% · quota_exec=%',
    self_ok, quota_direct;
end;
$$;
