-- ============================================================================
--  م218 (Phase 3 من تدقيق م214) — عزلُ منعِ التكرار بالحساب + إحياءُ التقليم
-- ============================================================================
--
--  بندان اجتمع عليهما ثلاثةُ وكلاء من ستة في تدقيق م214:
--
--  ١) **`applied_ops` مفتاحُه `op_id` وحدَه — خرقُ عزلٍ عابرُ الحسابات.**
--     `op_id = <entity>:<id>:<ms>:<counter>:<device>`، ومعرّفاتُ الإعدادات
--     **حتميةٌ ومتطابقةٌ بين الحسابات** (`app.config` · `cfg:s:logo` ·
--     `cfg:s:centerName` — والأخير يملكه 14 مستخدماً بالنص نفسه)،
--     ومعرّفُ جهازٍ واحد (`dmssbulnb5fj34zvd`) يتقاسمه 11-12 حساباً
--     (استنساخُ تنصيب). فيبقى `ms:counter` وحدهما للتفرّق، وهما
--     يتطابقان حتماً عند تهيئةٍ أوليةٍ من نسخةٍ مستنسخة (العدّاد يبدأ
--     من صفر) ⇒ عمليةُ الحساب الثاني تُقرأ تكراراً (`skipped`) فتُفقد
--     كتابتُه **عبر حدود المستأجرين**. ومع إصلاح م215 (قراءة `applied`)
--     صار الفقدُ مرئياً لا صامتاً — وهذا يسدُّ منبعَه.
--
--     والتغيير **موسِّع**: كلُّ ما كان يُقرأ تكراراً صحيحاً **داخل**
--     الحساب يبقى كذلك (مُثّل قبل الاعتماد: دفعةٌ جديدة applied:true،
--     ونفسُ العملية مرتين skipped:true). والجدول 9977 صفاً فالهجرة
--     لحظية، والعميلُ لا يتغير إطلاقاً.
--
--     ⚠ موضعان يجب تغييرهما معاً (قِيس بالتجربة): فحصُ الوجود **و**
--     `on conflict` — وإلا رمت الدالة 42P10 عند أول دفعة.
--
--  ٢) **أفقُ التقليم لا يُرسل أبداً ⇒ `runCompaction` شيفرةٌ ميتة.**
--     العميل يقرأ `horizon` من حمولة `pull_changes` منذ زمن، والخادم
--     يُرسل `archive_horizon` **وحده** — فوحدةُ تقليمِ شواهدِ العناصر
--     لم تعمل يوماً (28% من أقساط الديون شواهدُ بلا سقف). إضافةُ
--     مفتاحٍ واحد تُحييها — والأفقُ أدنى مؤشرٍ لأجهزة الحساب (نفسُ
--     حارس `purge_expired`) فلا يُقلّم ما لم يرَه جهازٌ بعد.
--     وإضافةٌ محضة: عميلٌ أقدم يقرأ null ⇒ أفقٌ صفر ⇒ لا تقليم (فشلٌ آمن).
--
--  والترقيعُ محكوم: استبدالاتٌ معدودة تفشل صراحةً إن انحرف النصُّ
--  الحيُّ عمّا قِيس — لا إعادةَ كتابةٍ لجسمٍ قد تغيّر (نفسُ نمط 0079).

-- ١) المفتاح المركّب
alter table applied_ops drop constraint if exists applied_ops_pkey;
alter table applied_ops add constraint applied_ops_pkey primary key (user_id, op_id);

-- ٢) apply_changes: ربطُ منع التكرار بالحساب (موضعان معاً)
do $mig$
declare
  src text := pg_get_functiondef('public.apply_changes(jsonb)'::regprocedure);
  patched text;
  n int := 0;
begin
  if position('applied_ops where user_id = v_uid' in src) > 0 then
    raise notice 'm218: apply_changes already tenant-scoped';
    return;
  end if;
  patched := replace(src,
    'exists (select 1 from applied_ops where op_id = v_opid)',
    'exists (select 1 from applied_ops where user_id = v_uid and op_id = v_opid)');
  if patched <> src then n := n + 1; end if;
  src := patched;
  patched := replace(src,
    'on conflict (op_id) do nothing',
    'on conflict (user_id, op_id) do nothing');
  if patched <> src then n := n + 1; end if;
  if n <> 2 then
    raise exception 'm218: expected 2 patches in apply_changes, got % - live text drifted', n;
  end if;
  execute patched;
end
$mig$;

-- ٣) pull_changes: إرجاعُ أفق التقليم (إضافةٌ محضة)
do $mig2$
declare
  src text := pg_get_functiondef('public.pull_changes(bigint,bigint,bigint,bigint,integer)'::regprocedure);
  patched text;
begin
  if position('''horizon''' in src) > 0 then
    raise notice 'm218: pull_changes already returns horizon';
    return;
  end if;
  patched := replace(src,
    E'''archive_horizon'', coalesce(v_hor, 0));',
    E'''archive_horizon'', coalesce(v_hor, 0),\n    ''horizon'', coalesce((select min(cursor_txid) from public.device_sync_state where user_id = v_uid), 0));');
  if patched = src then
    raise exception 'm218: pull_changes tail not found - live text drifted';
  end if;
  execute patched;
end
$mig2$;
