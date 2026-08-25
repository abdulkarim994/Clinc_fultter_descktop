-- ════════════════════════════════════════════════════════════════════════════
--  م198 — المساحة تُحرَّر فعلاً عند الحذف
-- ════════════════════════════════════════════════════════════════════════════
--
--  بلاغ المالك بالرقم (لقطات 2026-08-25): قبل الحذف 21.0م.ب و14 صورة ⇒ بعد
--  حذف الأربع عشرة كلها 20.7م.ب و**صفر** صورة. أي أن حذف 14 صورة حرّر
--  0.3م.ب فقط. «لايحذف من الجذر».
--
--  ثلاثُ سقّاطاتٍ متراكبة، كلها من م197 — أي من عملي:
--
--   (أ) **سقّاطة العميل.** `_reportLoop` كان يكتب في `xray.storage.server_used`
--       القيمةَ المحسوبة محلياً `max(الأجهزة، حقيقة الصفوف)`، ويكتب في
--       `last_reported` مساهمةَ الجهاز وحدها. والفرقُ بينهما يُقرأ بعد ذلك
--       باسم «مساهمة الأجهزة الأخرى» — فتقديرُ صفوفنا نحن يُقيَّد باسم غيرنا،
--       وهو رقمٌ **لا ينقص عند الحذف أبداً**. القياس أثبته: الخادم يقول
--       2,023,746 بايت لحساب اللقطات، والتطبيق يقول 20.7م.ب.
--
--   (ب) **نموذج الأجهزة كان معطَّلاً.** `report_my_storage` صار يقبل
--       `p_device_id`، لكن ناقل العميل ظلّ ثنائيَّ الوسائط فلا يمرّره —
--       فكل الأجهزة تكتب في صفٍّ واحد اسمه `legacy`. القياس: جدول
--       `storage_by_device` كان **فارغاً تماماً** بعد م197.
--
--   (ج) **حدٌّ أعلى يمنع النزول.** `get_my_storage` كانت تعيد
--       `greatest(المبلَّغ المخبَّأ، إعادة العدّ)`. والمبلَّغُ عمودٌ مخبَّأ لا
--       يهبط إلا بتبليغٍ جديد — فأي رقمٍ مرتفعٍ عُلق فيه يصير أرضيةً دائمة.
--
--  العلاج هنا: **تفصيلٌ صريح بدل الطرح التخميني.** الخادم يصدّر مكوّنات
--  الرقم منفصلةً (صفوف · مجموع الأجهزة · مساهمة جهازك) فيحسب العميل نصيبَ
--  الغير طرحاً **معلوماً** لا مقدَّراً، ويُسقط الحدُّ الأعلى المخبَّأ.
--
--  ولا يُحذف شيء: هذه الهجرة عدٌّ وقراءةٌ فقط، لا تلمس صفاً ولا ملفاً.

-- ── ١) عمرُ صلاحية صفِّ الجهاز ──────────────────────────────────────────────
-- جهازٌ بلّغ مرةً ثم اختفى (مسحٌ · بيعٌ · تنصيبٌ جديد) كان يُبقي مساهمته
-- أبداً، و`greatest` تمنع الرقمَ من النزول. وهو أمانٌ زائد لا لزوم له بعد
-- م197: صفوفُ الأشعة تتزامن إلى الخادم بأحجامها، فإعادةُ العدّ ترى ما رفعه
-- ذلك الجهاز أصلاً. فمساهمةٌ لم تُحدَّث منذ شهر تُهمَل، وإعادةُ العدّ تكفلها.
create or replace function public.storage_device_sum(p_user uuid)
returns jsonb
language sql
stable
security definer
set search_path to ''
as $$
  select jsonb_build_object(
    'bytes', coalesce(sum(d.used_bytes), 0),
    'files', coalesce(sum(d.file_count), 0)
  )
  from public.storage_by_device d
  where d.user_id = p_user
    and d.updated_at > now() - interval '30 days';
$$;
revoke all on function public.storage_device_sum(uuid) from public, anon;
grant execute on function public.storage_device_sum(uuid) to authenticated;

-- ── ٢) الحقيقة الواحدة ومكوّناتها ───────────────────────────────────────────
-- مصدرٌ واحد يعتمد عليه التطبيق واللوحة معاً، ويصدّر **المكوّنات** لا الحصيلة
-- وحدها — كي يحسب العميل نصيبَ الأجهزة الأخرى بطرحٍ معلوم بدل أن يخمّنه.
create or replace function public.storage_truth_of(
  p_user uuid,
  p_device_id text default null
)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_rc   jsonb := public.storage_recount(p_user);
  v_ds   jsonb := public.storage_device_sum(p_user);
  v_dev  text  := nullif(trim(coalesce(p_device_id, '')), '');
  v_mine bigint := 0;
  v_minf int := 0;
  v_rb   bigint := (v_rc->>'bytes')::bigint;
  v_db   bigint := (v_ds->>'bytes')::bigint;
begin
  if v_dev is not null then
    select coalesce(used_bytes, 0), coalesce(file_count, 0)
      into v_mine, v_minf
      from public.storage_by_device
     where user_id = p_user and device_id = v_dev;
  end if;
  return jsonb_build_object(
    -- الحصيلة: الأكبر بين حقيقة الصفوف ومجموع مساهمات الأجهزة الحيّة.
    'bytes',           greatest(v_rb, v_db),
    'files',           greatest((v_rc->>'files')::int, (v_ds->>'files')::int),
    -- المكوّنات — بها يستغني العميل عن التخمين:
    'rows_bytes',      v_rb,
    'rows_files',      (v_rc->>'files')::int,
    'device_bytes',    v_db,
    'device_files',    (v_ds->>'files')::int,
    'my_device_bytes', coalesce(v_mine, 0),
    'my_device_files', coalesce(v_minf, 0),
    'exact_files',     (v_rc->>'exact_files')::int,
    'estimated_files', (v_rc->>'estimated_files')::int
  );
end;
$$;
revoke all on function public.storage_truth_of(uuid, text) from public, anon;
grant execute on function public.storage_truth_of(uuid, text) to authenticated;

-- ── ٣) get_my_storage v4 — بلا حدٍّ أعلى مخبَّأ، وبمعرّف الجهاز ──────────────
-- الفرق الجوهري عن v3: لم تبقَ `greatest(المبلَّغ المخبَّأ، الحقيقة)`. العمودُ
-- المخبَّأ يُعرض للتشخيص باسمه (`reported_bytes`) ولا يشارك في الحكم — فحذفٌ
-- ينزل، وهذا كل المطلوب.
create or replace function public.get_my_storage(p_device_id text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_rep   bigint;
  v_repf  int;
  v_over  bigint;
  v_eff   jsonb;
  v_t     jsonb;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  select coalesce(used_bytes, 0), coalesce(file_count, 0), quota_bytes
    into v_rep, v_repf, v_over
    from public.storage_usage where user_id = v_uid;
  v_eff := coalesce(public.effective_features(v_uid), '{}'::jsonb);
  v_t   := public.storage_truth_of(v_uid, p_device_id);

  return v_t || jsonb_build_object(
    'used_bytes',     (v_t->>'bytes')::bigint,
    'file_count',     (v_t->>'files')::int,
    'quota_bytes',    public.storage_quota_bytes(v_uid),
    'base_mb',        coalesce(nullif(v_eff->>'storage_mb', '')::bigint, 200),
    'extra_mb',       coalesce(nullif(v_eff->>'extra_storage_mb', '')::bigint, 0),
    'override_bytes', v_over,
    -- للتشخيص وحده: لا يشارك في الحكم (كان يُقيَّد بـgreatest فيصير أرضية).
    'reported_bytes', coalesce(v_rep, 0),
    'reported_files', coalesce(v_repf, 0)
  );
end;
$$;
revoke all on function public.get_my_storage(text) from public, anon;
grant execute on function public.get_my_storage(text) to authenticated;

-- التوقيع بلا وسائط يبقى عاملاً (عملاء لم يُحدَّثوا بعد).
create or replace function public.get_my_storage()
returns jsonb
language sql
stable
security definer
set search_path to ''
as $$
  select public.get_my_storage(null::text);
$$;
revoke all on function public.get_my_storage() from public, anon;
grant execute on function public.get_my_storage() to authenticated;

-- ── ٤) report_my_storage v3 — يخبّئ الحقيقة لا الحدَّ الأعلى ─────────────────
-- الجديد: يهمل مساهمات الأجهزة البائتة (البند ١)، ويكتب في `storage_usage`
-- **الحقيقة** لا `greatest` معها — فالعمود يهبط مع الحذف كما يصعد مع الرفع.
create or replace function public.report_my_storage(
  p_used_bytes bigint,
  p_file_count integer,
  p_device_id  text default null
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_used  bigint := greatest(coalesce(p_used_bytes, 0), 0);
  v_files int := greatest(coalesce(p_file_count, 0), 0);
  v_dev   text := coalesce(nullif(trim(p_device_id), ''), 'legacy');
  v_t     jsonb;
  v_final bigint;
  v_finf  int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  -- مساهمة هذا الجهاز تُستبدل لجهازه وحده — لا تمسّ الآخرين. والاستبدال
  -- (لا greatest) هو ما يجعل الحذف ينزل: حذفنا يُنقص خريطتنا فينزل صفُّنا.
  insert into public.storage_by_device
    (user_id, device_id, used_bytes, file_count, updated_at)
  values (v_uid, v_dev, v_used, v_files, now())
  on conflict (user_id, device_id) do update
    set used_bytes = excluded.used_bytes,
        file_count = excluded.file_count,
        updated_at = now();

  v_t     := public.storage_truth_of(v_uid, v_dev);
  v_final := (v_t->>'bytes')::bigint;
  v_finf  := (v_t->>'files')::int;

  insert into public.storage_usage (user_id, used_bytes, file_count, updated_at)
  values (v_uid, v_final, v_finf, now())
  on conflict (user_id) do update
    set used_bytes = excluded.used_bytes,
        file_count = excluded.file_count,
        updated_at = now();

  insert into public.storage_usage_daily (user_id, day, used_bytes, file_count)
  values (v_uid, current_date, v_final, v_finf)
  on conflict (user_id, day) do update
    set used_bytes = excluded.used_bytes,
        file_count = excluded.file_count;

  return public.get_my_storage(v_dev);
end;
$$;
revoke all on function public.report_my_storage(bigint, integer, text)
  from public, anon;
grant execute on function public.report_my_storage(bigint, integer, text)
  to authenticated;

-- ── ٥) أداة اللوحة: تفصيلٌ يفسّر الانحراف ──────────────────────────────────
create or replace function public.admin_storage_truth(p_user uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_email text := public._admin_guard();
  v_rep   bigint;
  v_repf  int;
  v_t     jsonb;
begin
  select coalesce(used_bytes, 0), coalesce(file_count, 0)
    into v_rep, v_repf
    from public.storage_usage where user_id = p_user;
  v_t := public.storage_truth_of(p_user, null);
  return jsonb_build_object(
    'reported_bytes',  coalesce(v_rep, 0),
    'reported_files',  coalesce(v_repf, 0),
    'real_bytes',      (v_t->>'bytes')::bigint,
    'real_files',      (v_t->>'files')::int,
    'rows_bytes',      (v_t->>'rows_bytes')::bigint,
    'device_bytes',    (v_t->>'device_bytes')::bigint,
    'exact_files',     (v_t->>'exact_files')::int,
    'estimated_files', (v_t->>'estimated_files')::int,
    'quota_bytes',     public.storage_quota_bytes(p_user)
  );
end;
$$;
revoke all on function public.admin_storage_truth(uuid) from public, anon;
grant execute on function public.admin_storage_truth(uuid) to authenticated;

-- ── ٦) مصالحةٌ لمرةٍ واحدة: كل حسابٍ يعود إلى حقيقته الآن ───────────────────
-- الأرقام المخبَّأة العالية التي علقت بسبب `greatest` تُستبدل بالحقيقة.
-- عدٌّ فقط — ولا يُحذف صفٌّ ولا ملفٌ ولا صورة.
do $$
declare
  r record;
  v_t jsonb;
begin
  for r in select user_id from public.storage_usage
  loop
    v_t := public.storage_truth_of(r.user_id, null);
    update public.storage_usage
       set used_bytes = (v_t->>'bytes')::bigint,
           file_count = (v_t->>'files')::int,
           updated_at = now()
     where user_id = r.user_id;
  end loop;
end;
$$;
