-- ============================================================================
-- 0074 — م197: مصدرُ حقيقةٍ واحد للمساحة — مجموعُ صفوف الأشعة لا تقريرُ جهاز
-- ============================================================================
--
--  العطل مقيسٌ على حساب المالك (dam3t7zn995) لحظةَ البلاغ:
--      storage_usage.used_bytes = 724,780   (= 707.8 ك.ب في لقطته حرفياً)
--      storage_usage.file_count = 4
--      صفوف الأشعة الحيّة فعلاً = **81**
--  وقبل ساعاتٍ كان الرقم 2,208,993 و77 ملفاً.
--
--  الجذر: `report_my_storage` تكتب `set used_bytes = excluded.used_bytes` —
--  **استبدالٌ لا جمع**. والجهاز يبلّغ مجموعَ خريطته المحلية وحدها
--  (`xray.storage.sizes`)، وهي لا تعرف إلا ما مرّ **من هذا الجهاز**. فجهازٌ
--  جديد أو إعادةُ تنصيبٍ أو خروجٌ مصنعي يبدأ بخريطةٍ فارغة، فيبلّغ 4 ملفات
--  ويمحو الـ77. آخرُ مبلِّغٍ يفوز، والحساب يفقد تاريخه. (بلاغ المالك:
--  «مساحة التخزين عم تطلع آخر شي رفعتهم مو كل صور المرفوعة بالحساب».)
--  ومحاولةُ م191/أ للعلاج تنهار هنا: «مساهمة الغير» = serverUsed − lastReported،
--  وحين يُستبدل serverUsed بمجموعنا تصير صفراً للأبد.
--
--  القاعدة الجديدة (قرار المالك): **مصدر حقيقةٍ خادميّ واحد، واللوحة تقرأ
--  الرقم نفسه لكل حساب.** الحجم يسكن صفَّ الصورة (payload->>'bytes')
--  فيُزامَن مع الصف، والخادم يجمع — فلا جهاز يمحو غيره، والرقم يشمل كل
--  صور الحساب من كل أجهزته.
--
--  الصور القديمة بلا حجمٍ مسجَّل: تُقدَّر بمتوسطٍ **مقيسٍ من صفوف الحساب
--  نفسه** (وإلا متوسطٌ عام محافظ)، وتُصحَّح كلٌّ منها عند أول مرورٍ حقيقي.
--  لا حذفَ ولا تضخيمَ كاذب — والتقدير معلَّمٌ في الحمولة كي يُعرَف.

-- ── ١) المجموع الحقيقي من صفوف الأشعة ───────────────────────────────────────
-- يعيد {bytes, files, exact_files, estimated_files}. الحجم من payload->>'bytes'
-- (يكتبه العميل عند الالتقاط/الرفع)، والصفوف بلا حجم تُقدَّر.
create or replace function public.storage_recount(p_user uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_exact_bytes bigint := 0;
  v_exact_n     int := 0;
  v_missing_n   int := 0;
  v_avg         bigint;
  -- متوسطٌ عام محافظ حين لا عيّنة في الحساب: صورةٌ مضغوطة نموذجية.
  v_fallback    bigint := 180 * 1024;
begin
  select coalesce(sum((r.payload->>'bytes')::bigint), 0),
         count(*)
    into v_exact_bytes, v_exact_n
    from public.sync_rows r
   where r.user_id = p_user and r.entity = 'xrays'
     and coalesce(r._deleted, false) = false
     and (r.payload->>'bytes') ~ '^[0-9]+$'
     and (r.payload->>'bytes')::bigint > 0;

  select count(*) into v_missing_n
    from public.sync_rows r
   where r.user_id = p_user and r.entity = 'xrays'
     and coalesce(r._deleted, false) = false
     and coalesce(nullif(r.payload->>'bytes', ''), '0') !~ '^[1-9][0-9]*$';

  -- المتوسط: (أ) من صفوفٍ بأحجامٍ حقيقية إن وُجدت — الأصدق.
  --           (ب) وإلا من **تاريخ الحساب نفسه**: أفضل لقطةٍ يومية مبلَّغة
  --               (بايتات/ملفات) — صورُ هذا الحساب مضغوطةٌ بدرجاتٍ معلومة،
  --               فمتوسطُه أصدق بمراتٍ من رقمٍ عام. (قيست على حساب المالك:
  --               2,208,993 ÷ 77 ≈ 28.7ك.ب للصورة، لا 180ك.ب.)
  --           (ج) وإلا الافتراض المحافظ.
  if v_exact_n > 0 then
    v_avg := v_exact_bytes / v_exact_n;
  else
    -- **الأكثر ملفاتٍ** لا الأعلى نسبةً: اللقطة الأشمل هي الأصدق. (ترتيبُ
    -- النسبة تنازلياً انتقى لقطةً شاذة بملفٍ واحدٍ ضخم فأنتج 395م.ب لحسابٍ
    -- حقيقته ~2.3م.ب — قيست ورُفضت.)
    select (d.used_bytes / d.file_count)
      into v_avg
      from public.storage_usage_daily d
     where d.user_id = p_user and d.file_count > 1 and d.used_bytes > 0
     order by d.file_count desc, d.used_bytes desc
     limit 1;
    v_avg := coalesce(v_avg, v_fallback);
  end if;

  return jsonb_build_object(
    'bytes',           v_exact_bytes + (v_missing_n::bigint * v_avg),
    'files',           v_exact_n + v_missing_n,
    'exact_files',     v_exact_n,
    'estimated_files', v_missing_n,
    'avg_bytes',       v_avg
  );
end;
$$;
revoke all on function public.storage_recount(uuid) from public, anon;
grant execute on function public.storage_recount(uuid) to authenticated;

-- ── ٢) مساهمةُ كل جهازٍ على حِدة (لا استبدالَ للإجمالي) ─────────────────────
create table if not exists public.storage_by_device (
  user_id    uuid not null references auth.users(id) on delete cascade,
  device_id  text not null,
  used_bytes bigint not null default 0,
  file_count integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (user_id, device_id)
);
alter table public.storage_by_device enable row level security;
revoke all on table public.storage_by_device from anon, authenticated;

-- ── ٣) report_my_storage v2 — جمعٌ لا استبدال، والمرجَّح هو مجموع الصفوف ────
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
  v_sum   bigint;
  v_sumf  int;
  v_rc    jsonb;
  v_final bigint;
  v_finf  int;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;

  -- مساهمة هذا الجهاز (تُستبدل لجهازه وحده — لا تمسّ الآخرين).
  insert into public.storage_by_device (user_id, device_id, used_bytes, file_count, updated_at)
  values (v_uid, v_dev, v_used, v_files, now())
  on conflict (user_id, device_id) do update
    set used_bytes = excluded.used_bytes,
        file_count = excluded.file_count,
        updated_at = now();

  select coalesce(sum(used_bytes), 0), coalesce(sum(file_count), 0)
    into v_sum, v_sumf
    from public.storage_by_device where user_id = v_uid;

  -- ★ المرجَّح: مجموع صفوف الأشعة (مستقلٌّ عن الأجهزة كلها). نأخذ الأكبر
  --   بين المجموعين كي لا يُنقِص جهازٌ ناقصُ الخريطة رقمَ الحساب أبداً —
  --   وهو جوهر إصلاح البلاغ.
  v_rc    := public.storage_recount(v_uid);
  v_final := greatest((v_rc->>'bytes')::bigint, v_sum);
  v_finf  := greatest((v_rc->>'files')::int, v_sumf);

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

  return public.get_my_storage();
end;
$$;
revoke all on function public.report_my_storage(bigint, integer, text) from public, anon;
grant execute on function public.report_my_storage(bigint, integer, text) to authenticated;

-- التوقيع القديم يبقى عاملاً (عملاء لم يُحدَّثوا) ويوجَّه للجديد.
create or replace function public.report_my_storage(
  p_used_bytes bigint,
  p_file_count integer
)
returns jsonb
language sql
security definer
set search_path to ''
as $$
  select public.report_my_storage(p_used_bytes, p_file_count, null);
$$;
revoke all on function public.report_my_storage(bigint, integer) from public, anon;
grant execute on function public.report_my_storage(bigint, integer) to authenticated;

-- ── ٤) get_my_storage v3 — يعرض الحقيقة المحسوبة وتفصيلها ───────────────────
create or replace function public.get_my_storage()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_uid   uuid := (select auth.uid());
  v_used  bigint;
  v_files int;
  v_eff   jsonb;
  v_over  bigint;
  v_rc    jsonb;
begin
  if v_uid is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  select coalesce(used_bytes, 0), coalesce(file_count, 0), quota_bytes
    into v_used, v_files, v_over
    from public.storage_usage where user_id = v_uid;
  v_eff := coalesce(public.effective_features(v_uid), '{}'::jsonb);
  v_rc  := public.storage_recount(v_uid);

  -- ★ م197 — الحقيقة أولاً: مجموعُ الصفوف يفوز على أي رقمٍ مبلَّغ أقل منه.
  v_used  := greatest(coalesce(v_used, 0), (v_rc->>'bytes')::bigint);
  v_files := greatest(coalesce(v_files, 0), (v_rc->>'files')::int);

  return jsonb_build_object(
    'used_bytes',      v_used,
    'file_count',      v_files,
    'quota_bytes',     public.storage_quota_bytes(v_uid),
    'base_mb',         coalesce(nullif(v_eff->>'storage_mb', '')::bigint, 200),
    'extra_mb',        coalesce(nullif(v_eff->>'extra_storage_mb', '')::bigint, 0),
    'override_bytes',  v_over,
    -- تفصيلٌ يجعل الرقم قابلاً للتفسير في التطبيق واللوحة معاً.
    'exact_files',     (v_rc->>'exact_files')::int,
    'estimated_files', (v_rc->>'estimated_files')::int
  );
end;
$$;
revoke all on function public.get_my_storage() from public, anon;
grant execute on function public.get_my_storage() to authenticated;

-- ── ٥) أدوات اللوحة: القراءة نفسها لكل حساب + إعادة حسابٍ صريحة ─────────────
create or replace function public.admin_storage_recount(p_user uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_actor uuid := (select auth.uid());
  v_email text := public._admin_guard();
  v_rc    jsonb;
  v_before bigint;
begin
  select used_bytes into v_before from public.storage_usage where user_id = p_user;
  v_rc := public.storage_recount(p_user);

  insert into public.storage_usage (user_id, used_bytes, file_count, updated_at)
  values (p_user, (v_rc->>'bytes')::bigint, (v_rc->>'files')::int, now())
  on conflict (user_id) do update
    set used_bytes = excluded.used_bytes,
        file_count = excluded.file_count,
        updated_at = now();

  insert into public.admin_audit
    (actor, actor_email, action, target_user, detail)
  values (v_actor, v_email, 'storage_recounted', p_user,
          v_rc || jsonb_build_object('before', coalesce(v_before, 0)));
  return v_rc || jsonb_build_object('before', coalesce(v_before, 0));
end;
$$;
revoke all on function public.admin_storage_recount(uuid) from public, anon;
grant execute on function public.admin_storage_recount(uuid) to authenticated;

-- قراءةٌ خالصة: المبلَّغ مقابل المحسوب لأي حساب (شارة اللوحة).
create or replace function public.admin_storage_truth(p_user uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_email text := public._admin_guard();
  v_rc    jsonb;
  v_rep   bigint;
  v_repf  int;
begin
  select coalesce(used_bytes, 0), coalesce(file_count, 0)
    into v_rep, v_repf
    from public.storage_usage where user_id = p_user;
  v_rc := public.storage_recount(p_user);
  return jsonb_build_object(
    'reported_bytes', coalesce(v_rep, 0),
    'reported_files', coalesce(v_repf, 0),
    'real_bytes',     (v_rc->>'bytes')::bigint,
    'real_files',     (v_rc->>'files')::int,
    'exact_files',    (v_rc->>'exact_files')::int,
    'estimated_files',(v_rc->>'estimated_files')::int,
    'quota_bytes',    public.storage_quota_bytes(p_user)
  );
end;
$$;
revoke all on function public.admin_storage_truth(uuid) from public, anon;
grant execute on function public.admin_storage_truth(uuid) to authenticated;

-- ── ٦) إعادة حسابٍ لمرةٍ واحدة لكل الحسابات القائمة ────────────────────────
-- يصحّح كل حسابٍ مُحي رقمُه بتقرير جهازٍ ناقص — بلا لمس أي بيانات.
do $$
declare
  r record;
  v_rc jsonb;
begin
  for r in select distinct user_id from public.sync_rows where entity = 'xrays'
  loop
    v_rc := public.storage_recount(r.user_id);
    insert into public.storage_usage (user_id, used_bytes, file_count, updated_at)
    values (r.user_id, (v_rc->>'bytes')::bigint, (v_rc->>'files')::int, now())
    on conflict (user_id) do update
      set used_bytes = greatest(public.storage_usage.used_bytes,
                                excluded.used_bytes),
          file_count = greatest(public.storage_usage.file_count,
                                excluded.file_count),
          updated_at = now();
  end loop;
end;
$$;
