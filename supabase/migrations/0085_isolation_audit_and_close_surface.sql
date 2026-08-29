-- ============================================================================
--  0085 — م257 (خارطةُ الطريق أ-2): تدقيقُ العزل + إغلاقُ السطح المتبقّي
-- ============================================================================
--
--  🔴 تصحيحٌ لتقدير خارطة الطريق (وهذا جوهرُ هذه المهاجرة):
--  ─────────────────────────────────────────────────────────
--  قالت الخطةُ إن العزلَ «3/10 لأن 73 جدولاً بلا سياسات RLS». **القياسُ
--  أثبت أن هذا خطأٌ في الجداول الحرجة**، وكان استنتاجاً من عدّاد مستشار
--  Supabase لا فحصاً للسياسات نفسِها. الحقيقةُ المقيسة (2026-08-29):
--
--    • `sync_rows` **جدولٌ مقسَّمٌ إلى 64 قسماً**، و**عليه ثلاثُ سياساتٍ
--      صحيحةٍ سلفاً**:
--         SELECT  USING  (user_id = auth.uid())
--         INSERT  CHECK  (user_id = auth.uid())
--         UPDATE  USING + CHECK (user_id = auth.uid())
--      و**لا سياسةَ DELETE إطلاقاً** — وهو قرارٌ صحيحٌ يحفظ عقدَ المشروع:
--      لا حذفَ صريحاً، الحذفُ شاهدُ قبرٍ يُكتب بـUPDATE.
--
--    • الأقسامُ الـ64 عليها RLS بلا سياسات ⇒ منعٌ كاملٌ للوصول المباشر،
--      **وفوقه لا منحةَ SELECT لها أصلاً** للأدوار العامة (مُجرَّب:
--      «permission denied for table sync_rows_p17») ⇒ حاجزان لا واحد.
--      و«74 جدولاً بلا سياسة» في تقرير المستشار **معظمُها هذه الأقسام**.
--
--    • `user_data` · `profiles` · `applied_ops` معزولةٌ صحيحةً كذلك.
--
--  فالثغرةُ الحقيقيةُ في محور العزل كانت **TRUNCATE** (م256/أ-1) — وقد
--  أُغلقت. وما بقي بعدها سطحٌ لا تسريب.
--
--  اختبارُ الاختراق الفعليّ (لا استنتاج):
--  ────────────────────────────────────────
--  انتحلتُ هويةَ مستخدمٍ حقيقيٍّ (`request.jwt.claims.sub`) بدور
--  `authenticated` وحاولتُ على مستخدمٍ آخرَ لديه 20,052 صفاً:
--      قراءةُ صفوف الضحية   ⇒ 0
--      تعديلُ صفوف الضحية   ⇒ 0 صفاً تأثّر
--      وصولٌ مباشرٌ لقسمٍ    ⇒ محجوبٌ بالمنح (insufficient_privilege)
--      دورُ anon على sync_rows ⇒ 0 صفاً
--  ⇒ العزلُ سليمٌ **مُثبَتاً تجريبياً** لا مفترضاً.
--
--  ما تفعله هذه المهاجرةُ فعلاً:
--  ─────────────────────────────
--   ① إغلاقُ سطحِ جدولَي نسخٍ احتياطيةٍ مخلَّفَين من 2026-07-31 كانا ما
--     زالا يحملان منحاً للأدوار العامة:
--        `_deleted_test_accounts_20260731` — بُرَدُ حساباتٍ محذوفة (email،
--          raw_user_meta_data) ⇒ مسؤوليةُ خصوصيةٍ بلا غرض.
--        `_bool_flags_backup_20260731` — payload jsonb.
--     كلاهما عليه RLS بلا سياسات (أي محجوبٌ عملياً)، لكنَّ بقاءَ المنح
--     سطحُ هجومٍ بلا مقابل. **لا يُحذف الجدولان** — الحذفُ فعلٌ لا رجعةَ
--     فيه ويبقى قرارَ المالك؛ هنا يُسحب الوصولُ وحدَه.
--
--   ② 🔑 **حارسٌ دائمٌ يمنع تكرارَ الحالة**: يفشل إن وُجد في `public`
--     جدولٌ (غيرُ قسم) **ممنوحٌ** للأدوار العامة وعليه RLS **بلا سياسة
--     واحدة**. فأيُّ جدولٍ يُضاف غداً بمنحٍ وبلا سياسةٍ يُسقط الهجرة —
--     يتحول التدقيقُ اليدويُّ إلى شرطٍ بنيويٍّ دائم.
--
--  ⚠️ ولا تُضاف سياساتٌ جديدةٌ على `sync_rows` عمداً: الموجودةُ صحيحةٌ،
--  و`apply_changes` تعمل **بصلاحية المُنادي** (SECURITY INVOKER) فأيُّ
--  سياسةٍ زائدةٍ أو مُقيِّدةٍ (RESTRICTIVE) تقطع المزامنةَ على كلِّ
--  الأجهزة فوراً. القاعدة: **لا تلمس ما ثبت أنه يعمل**.
-- ============================================================================

-- ① سحبُ الوصول عن جدولَي النسخ المخلَّفَين (غيرُ مدمِّر — لا حذف)
do $$
declare
  leftovers text[] := array[
    '_deleted_test_accounts_20260731',
    '_bool_flags_backup_20260731'
  ];
  t text;
begin
  foreach t in array leftovers loop
    if exists (
      select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
       where n.nspname = 'public' and c.relname = t and c.relkind = 'r'
    ) then
      execute format('revoke all on table public.%I from anon, authenticated', t);
      raise notice 'م257: سُحب الوصولُ عن %', t;
    end if;
  end loop;
end $$;

-- ② الحارسُ الدائم: لا جدولَ ممنوحاً بلا سياسةٍ في `public`
do $$
declare
  bad text;
  n int;
begin
  select string_agg(relname, ', '), count(*)
    into bad, n
  from (
    select c.relname
      from pg_class c
      join pg_namespace n2 on n2.oid = c.relnamespace
     where n2.nspname = 'public'
       and c.relkind in ('r', 'p')
       -- الأقسامُ تُستثنى: سياسةُ الأب تحكمها، ولا منحَ لها أصلاً.
       and not exists (select 1 from pg_inherits i where i.inhrelid = c.oid)
       and (select count(*) from pg_policies p
             where p.schemaname = 'public' and p.tablename = c.relname) = 0
       and (
         has_table_privilege('authenticated',
           'public.' || quote_ident(c.relname), 'SELECT')
         or has_table_privilege('anon',
           'public.' || quote_ident(c.relname), 'SELECT')
       )
  ) s;

  if n > 0 then
    raise exception
      'م257 فشلت: % جدولاً ممنوحاً للأدوار العامة بلا سياسةِ عزلٍ واحدة: %',
      n, bad;
  end if;
  raise notice 'م257 ✅ لا جدولَ ممنوحاً بلا سياسة في public';
end $$;

-- ③ حارسُ عقدِ المزامنة: سياساتُ sync_rows الثلاثُ قائمةٌ ولا سياسةَ حذف
do $$
declare
  has_select bool;
  has_insert bool;
  has_update bool;
  has_delete bool;
begin
  select
    bool_or(cmd = 'SELECT'),
    bool_or(cmd = 'INSERT'),
    bool_or(cmd = 'UPDATE'),
    coalesce(bool_or(cmd = 'DELETE'), false)
    into has_select, has_insert, has_update, has_delete
  from pg_policies
  where schemaname = 'public' and tablename = 'sync_rows';

  if not (has_select and has_insert and has_update) then
    raise exception
      'م257 فشلت: سياساتُ عزلِ sync_rows ناقصة (select=% insert=% update=%)',
      has_select, has_insert, has_update;
  end if;
  if has_delete then
    raise exception
      'م257 فشلت: ظهرت سياسةُ DELETE على sync_rows — عقدُ المشروع أن '
      'الحذفَ شاهدُ قبرٍ بـUPDATE لا حذفٌ صريح';
  end if;
  raise notice 'م257 ✅ عزلُ sync_rows سليم · لا سياسةَ حذفٍ (كما يجب)';
end $$;
