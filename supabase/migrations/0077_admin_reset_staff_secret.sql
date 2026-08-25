-- ════════════════════════════════════════════════════════════════════════════
--  م203 — إعادةُ تعيين كلمة مرور المدير من لوحة التحكم
-- ════════════════════════════════════════════════════════════════════════════
--
--  طلب المالك: «أحياناً صاحب الحساب ينسى كلمة المرور أو لا يحتفظ بكود إعادة
--  التعيين»، فيريد من اللوحة: اختيارَ الحساب ← إدارته ← إعادةَ تعيين كلمة
--  مرور المدير، بآليةٍ آمنة: لا تُظهر كلمة المرور الحالية، ومصادَقةٌ من
--  اللوحة، ومسجَّلةٌ في سجل التدقيق، ومرتبطةٌ بالحساب الصحيح، ولا تُستخدم
--  لتغيير حساب آخر بالخطأ.
--
--  وقرارُه: **الأسلوبان معاً** — كلمةٌ مباشرة أو رمزُ استرداد، باختيار
--  المسؤول في كل حالة.
--
--  ── ما قيسَ قبل البناء ──────────────────────────────────────────────────
--
--  ١) لا توجد «كلمة مرور مديرٍ» مفردة: هي كلمةُ مرور حسابٍ دورُه `admin`
--     في نظام الموظفين، مخزَّنةً **هاشاً PBKDF2-HMAC-SHA256** (120000 تكرار،
--     ملحٌ 16 بايت، مغلَّف `pbkdf2$sha256$…` بطوله 90 محرفاً) في الحقل `hash`
--     داخل صفٍّ مُزامَن `settings/staff:<id>`. لا نصَّ صريحاً أبداً.
--
--  ٢) **اللوحة لم تكتب قط في بيانات مستخدم.** فحصٌ لكل ملفاتها: صفرُ
--     إشاراتٍ إلى `sync_rows`. وأقربُ ما يبدو كذلك (`admin_set_active_clinics`)
--     يكتب في `subscriptions.limits_override` لا في إعدادات المستخدم.
--     فهذه أولُ كتابةٍ من نوعها — ولذلك بُنيت بأضيق نطاقٍ ممكن.
--
--  ٣) الآلية المتاحة: `server_seq` و`txid` يضبطهما مُشغِّلٌ على الجدول
--     (`bump_server_seq` BEFORE INSERT OR UPDATE)، فتحديثٌ عاديّ يُلتقَط في
--     سحب العميل تلقائياً — لا حاجة لاختراع ترقيم.
--
--  ٤) وصفوفُ `settings` غير `app.config` تُحسم في العميل بـ**آخر ساعةٍ
--     تفوز على القيمة كاملة** (`_mergeSetting` ← `_putSettingServer`). فكتابةُ
--     القيمة مدموجةً بساعةٍ أحدث تُقبل كما هي — لا دمجَ حقلٍ بحقل يفاجئنا.
--
--  ── قواعد الأمان المطبَّقة ───────────────────────────────────────────────
--   • `_admin_guard()` أولاً — لا تنفيذَ بلا صلاحية لوحة.
--   • الصفُّ مقيَّدٌ بـ`user_id = p_user` **و**`id = 'staff:<p_staff_id>'`،
--     فلا يمكن أن تُغيَّر كلمةُ حسابٍ آخر بالخطأ.
--   • الهاشُ يُحسَب في اللوحة ويُمرَّر جاهزاً — والدالة **لا تعيده ولا
--     تسجّله** في التدقيق. ولا تُقرأ كلمةُ المرور الحالية ولا تُعاد.
--   • رفضُ أي مغلَّفٍ غير صالح: العميل يرفض المغلَّف المنكسر
--     (`expected.length < 16 || salt.isEmpty` في `password_hash.dart`)، وقد
--     كان مغلَّفٌ فارغُ الهاش يقبل **أي** كلمة مرور. فنتحقق هنا أيضاً —
--     طبقتان لا واحدة.
--   • تعيينُ كلمة مرورٍ جديدة **يُسقط رمزَ الاسترداد المعلَّق**: تركُه
--     يُبقي بياناً ثانياً يفتح الحساب.
--   • `pwdAt` يُبصَم فيُبطل جلساتَ المدير القائمة على الأجهزة (يقرؤه حارسُ
--     الجلسة في العميل).
--   • كلُّ عملية في `admin_audit`.

-- ── ١) قراءةٌ آمنة: حسابات الموظفين بلا أي سرّ ──────────────────────────────
create or replace function public.admin_list_staff(p_user uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $$
declare
  v_email text := public._admin_guard();
begin
  return coalesce((
    select jsonb_agg(
             jsonb_build_object(
               -- المعرّف بلا البادئة: هو ما تمرّره اللوحة لاحقاً.
               'id',       substr(s.id, char_length('staff:') + 1),
               'username', s.payload->'value'->>'username',
               'name',     s.payload->'value'->>'name',
               'role',     s.payload->'value'->>'role',
               'active',   coalesce(s.payload->'value'->>'active', 'true')
                             <> 'false',
               -- **وجودُ** رمز استرداد لا الرمز نفسه ولا هاشه.
               'has_recovery', (s.payload->'value' ? 'recovery'),
               'pwd_at',   s.payload->'value'->>'pwdAt'
             )
             order by (s.payload->'value'->>'role') desc,
                      (s.payload->'value'->>'username')
           )
      from public.sync_rows s
     where s.user_id = p_user
       and s.entity = 'settings'
       and s.id like 'staff:%'
       and coalesce(s._deleted, false) = false
  ), '[]'::jsonb);
end;
$$;
revoke all on function public.admin_list_staff(uuid) from public, anon;
grant execute on function public.admin_list_staff(uuid) to authenticated;

-- ── ٢) الكتابة: كلمةُ مرورٍ جاهزةُ الهاش، أو رمزُ استرداد ───────────────────
-- تكتب حقلاً واحداً أو حقلين داخل `value` ولا تلمس شيئاً غيرهما (لا اسمَ
-- دخولٍ ولا دور ولا صلاحيات ولا حالةَ تفعيل) — فلا صلاحيةٌ تُفقد بالخطأ.
create or replace function public.admin_reset_staff_secret(
  p_user     uuid,
  p_staff_id text,
  p_hash     text default null,  -- مغلَّف PBKDF2 لكلمة المرور الجديدة
  p_recovery text default null   -- مغلَّف PBKDF2 لرمز الاسترداد
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare
  v_actor  uuid := (select auth.uid());
  v_email  text := public._admin_guard();
  v_rowid  text := 'staff:' || btrim(coalesce(p_staff_id, ''));
  v_target text;
  cur      record;
  v_val    jsonb;
  v_ms     bigint;
  v_cnt    int;
  v_hlc    text;
  v_now_ms bigint := (extract(epoch from now()) * 1000)::bigint;
begin
  if btrim(coalesce(p_staff_id, '')) = '' then
    raise exception 'staff id required' using errcode = '22023';
  end if;
  if p_hash is null and p_recovery is null then
    raise exception 'nothing to set' using errcode = '22023';
  end if;

  -- المغلَّف الصالح فقط: `pbkdf2$sha256$<iters>$<salt>$<hash>` بأجزاءٍ
  -- غيرِ فارغة. مغلَّفٌ فارغُ الهاش كان يقبل أي كلمة مرور (عطلٌ موثَّق في
  -- `password_hash.dart`) — فلا يُكتب من هنا أبداً.
  if p_hash is not null and not (
       p_hash ~ '^pbkdf2\$sha256\$[0-9]+\$[A-Za-z0-9+/=]{16,}\$[A-Za-z0-9+/=]{16,}$'
     ) then
    raise exception 'invalid password envelope' using errcode = '22023';
  end if;
  if p_recovery is not null and not (
       p_recovery ~ '^pbkdf2\$sha256\$[0-9]+\$[A-Za-z0-9+/=]{16,}\$[A-Za-z0-9+/=]{16,}$'
     ) then
    raise exception 'invalid recovery envelope' using errcode = '22023';
  end if;

  select * into cur
    from public.sync_rows
   where user_id = p_user and entity = 'settings' and id = v_rowid
     and coalesce(_deleted, false) = false;
  if not found then
    raise exception 'staff account not found for this user'
      using errcode = 'P0002';
  end if;

  v_val := coalesce(cur.payload->'value', '{}'::jsonb);
  if jsonb_typeof(v_val) <> 'object' then
    raise exception 'unexpected staff row shape' using errcode = '22023';
  end if;

  if p_hash is not null then
    v_val := v_val || jsonb_build_object('hash', p_hash);
    -- بصمةُ التغيير: يقرؤها حارسُ الجلسة في العميل فيُخرج الجلسات القائمة.
    v_val := v_val || jsonb_build_object('pwdAt', v_now_ms);
    -- كلمةٌ جديدة ⇒ يسقط رمزُ الاسترداد المعلَّق (بيانٌ ثانٍ يفتح الحساب).
    v_val := v_val - 'recovery';
  end if;
  if p_recovery is not null then
    v_val := v_val || jsonb_build_object('recovery', p_recovery);
  end if;

  -- ساعةٌ تفوز حتماً: أكبرُ من (الآن، ساعة الصف) وبعدّادٍ أعلى — فلا يُغلب
  -- التعيينُ بساعةِ جهازٍ متقدّمة. والصيغة `ms:counter:node` كما في العميل.
  v_ms := greatest(
    v_now_ms,
    coalesce(nullif(split_part(coalesce(cur._hlc, ''), ':', 1), '')::bigint, 0)
  );
  v_cnt := coalesce(
             nullif(split_part(coalesce(cur._hlc, ''), ':', 2), '')::int, 0
           ) + 1;
  v_hlc := v_ms::text || ':' || v_cnt::text || ':panel';

  update public.sync_rows
     set payload = jsonb_set(
                     jsonb_set(cur.payload, '{value}', v_val, true),
                     '{_hlc}', to_jsonb(v_hlc), true
                   ),
         _hlc = v_hlc,
         _origin = 'panel'
   where user_id = p_user and entity = 'settings' and id = v_rowid;
  -- `server_seq`/`txid` يضبطهما المُشغِّل، فيلتقطه سحبُ العميل تلقائياً.

  select email into v_target from auth.users where id = p_user;
  insert into public.admin_audit
    (actor, actor_email, action, target_user, target_email, detail)
  values (
    v_actor, v_email,
    case when p_hash is not null then 'staff_password_reset'
         else 'staff_recovery_issued' end,
    p_user, v_target,
    -- بلا أي سرّ: لا هاشَ ولا رمزَ ولا ملح.
    jsonb_build_object(
      'staff_id', btrim(p_staff_id),
      'username', v_val->>'username',
      'role',     v_val->>'role',
      'set_password', p_hash is not null,
      'set_recovery', p_recovery is not null,
      'recovery_cleared', p_hash is not null
    )
  );

  return jsonb_build_object(
    'ok', true,
    'staff_id', btrim(p_staff_id),
    'username', v_val->>'username',
    'role', v_val->>'role',
    'pwd_at', v_val->>'pwdAt',
    'has_recovery', (v_val ? 'recovery'),
    'hlc', v_hlc
  );
end;
$$;
revoke all on function public.admin_reset_staff_secret(uuid, text, text, text)
  from public, anon;
grant execute on function public.admin_reset_staff_secret(uuid, text, text, text)
  to authenticated;
