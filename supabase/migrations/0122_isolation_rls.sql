-- ============================================================================
--  م-P10a / هجرة 0122 — سياسات RLS للعزل (مسودة — غير مطبَّقة)
-- ============================================================================
--  ⚠ مسودة. تتطلّب 0120 (الدوال) قبلها. الأصل الحيّ (pg_policies، قراءة فقط):
--    sync_rows_select  SELECT {public}  USING (user_id = (SELECT auth.uid()))
--    sync_rows_insert  INSERT {public}  CHECK (user_id = (SELECT auth.uid()))
--    sync_rows_update  UPDATE {public}  USING/CHECK (user_id = (SELECT auth.uid()))
--    (لا delete — الحذف ناعم.)  applied_ops_rw ALL {public} USING/CHECK user_id = auth.uid()
--
--  ── البرهان: بلا صفوف عضوية السلوك مطابق للحالي ──
--  لمستخدم u بلا صفّ في tenant_members (كل المستخدمين الحاليين):
--    my_tenant()  = auth.uid() = u   (فرع not found في الدالة)
--    my_clinics() = NULL
--  ⇒ USING = (user_id = u) AND (NULL IS NULL OR …) = (user_id = u) AND TRUE
--            = (user_id = auth.uid())       ← حرفيّاً الشرط الحالي.
--  ⇒ WITH CHECK مثله. الحدّ الأيمن لـOR لا أثر له دلاليّاً (can_see_row/can_write_row
--  لا ترميان أخطاء) فلا تعتمد صحّةُ النتيجة على ترتيب تقييم OR.
--  بلا جلسة: auth.uid() NULL ⇒ my_tenant NULL ⇒ user_id = NULL ⇒ لا صفوف (كما اليوم).
--  الأداء للمالك: (select app_private.my_tenant()) InitPlan يُحسب مرة (يحافظ على
--  تقليم الأقسام)، و(select my_clinics()) IS NULL يُقصّر الفرع. الكلفة الإضافية:
--  استعلامان بمفتاح أساسي لكل جملة (لا لكل صف).
--
--  ── تغيير الدور: {public} → authenticated ──
--  الدوال مسحوبة من anon (تكليف). سياسة {public} تُقيَّم لـanon فتُسقط الاستعلام بـ
--  «permission denied for function» بدل إرجاع صفر صفوف. بجعلها TO authenticated:
--  anon بلا سياسة ⇒ صفر صفوف (النتيجة السابقة نفسها: auth.uid() NULL ⇒ صفر).
--  service_role يتجاوز RLS. لا دور آخر يقرأ sync_rows عبر RLS (غير مُتحقَّق: أدوار
--  لوحة Supabase تتجاوز RLS أيضاً).
--
--  ── قرار لكل جدول user_id آخر ──
--  • applied_ops (applied_ops_rw ALL): ⇒ يُغيَّر إلى user_id = my_tenant() (قراءة وكتابة).
--    السبب: apply_changes (0123, INVOKER) سيسجّل العمليات بمفتاح المستأجر (قرار التصميم
--    ٣.٥) فيجب أن يقدر العضو على INSERT/SELECT بـuser_id = المستأجر. لا بيانات سريرية
--    فيه (user_id, op_id, applied_at). op_id معرّفات فريدة عمليّاً فلا تضارب بين الأعضاء.
--    المسحوب: my_tenant NULL ⇒ لا وصول. المالك: مطابق للحالي.
--  • device_sync_state / archive_horizon / archive_log: RLS مفعّل وبلا سياسات (٠) ⇒ لا
--    يصلها العميل مباشرة؛ تلمسها دوال DEFINER فقط (pull_changes/archive_rows). لا تغيير
--    هنا؛ تُفتَّح بمفتاح المستأجر داخل 0123/0124 (غير في نطاق هذه الدفعة).
--  • devices (devices_select/insert/update): تبقى user_id = auth.uid() — جهاز العضو يُسجَّل
--    باسم العضو (هويته) لا المالك. ⚠ حدّ عدد الأجهزة/الترخيص قد يُحسب بـuser_id —
--    غير مُتحقَّق؛ يُراجع في 0124.
--  • subscriptions: owner-only (user_id = auth.uid() OR is_admin) — لا تغيير (تكليف).
--    العضو يقرأ حالة الترخيص عبر دوال DEFINER تُقيّم المستأجر (قرار 8).
--  • storage_usage: يبقى للمالك؛ record_storage_delta/الدوال DEFINER تعمل بالمستأجر.
--  • notifications: تبقى للمستخدم نفسه؛ إشعارات المالك قد تحوي مالية/ترخيص فلا تُكشف.
--  • audit_log: يبقى «للمستخدم نفسه» (إدراج وقراءة). ⚠ فجوة معروفة: المالك لا يرى
--    سجلّات أعضائه. اقتراح لاحق (غير مُضمَّن، لتقليل التغيير): سياسة SELECT إضافية
--    user_id IN (select user_id from tenant_members where tenant_id = auth.uid()) عبر دالة DEFINER.
--  • user_data / profiles / user_presence / client_errors: بيانات المستخدم نفسه — لا تغيير.
--
--  🔴 يعتمد على تعديل المُشغِّل (غير في هذه الدفعة — انظر CHANGES.md «حاجز»):
--     app_private.assert_write_licensed() يستعمل auth.uid() و license_allows_sync(uid) —
--     عضو بلا اشتراك سيُرفض كل كتابته 'subscription inactive'. يجب تحويله إلى my_tenant()
--     في 0124 قبل تفعيل أيّ عضو.
--
--  التراجع: انظر ROLLBACK_0122.sql (الأصل حرفيّاً من pg_policies).
-- ============================================================================

-- ───────────── sync_rows ─────────────
drop policy if exists sync_rows_select on public.sync_rows;
create policy sync_rows_select on public.sync_rows
  for select to authenticated
  using (
    user_id = (select app_private.my_tenant())
    and (
      (select app_private.my_clinics()) is null
      or app_private.can_see_row(entity, id, clinic_id, payload)
    )
  );

drop policy if exists sync_rows_insert on public.sync_rows;
create policy sync_rows_insert on public.sync_rows
  for insert to authenticated
  with check (
    user_id = (select app_private.my_tenant())
    and (
      (select app_private.my_clinics()) is null
      or app_private.can_write_row(entity, id, clinic_id, null) is null
    )
  );

-- UPDATE: USING يحمي الصف المخزَّن (can_see_row)، WITH CHECK يحمي الصف الجديد.
drop policy if exists sync_rows_update on public.sync_rows;
create policy sync_rows_update on public.sync_rows
  for update to authenticated
  using (
    user_id = (select app_private.my_tenant())
    and (
      (select app_private.my_clinics()) is null
      or app_private.can_see_row(entity, id, clinic_id, payload)
    )
  )
  with check (
    user_id = (select app_private.my_tenant())
    and (
      (select app_private.my_clinics()) is null
      or app_private.can_write_row(entity, id, clinic_id, null) is null
    )
  );

-- ───────────── applied_ops ─────────────
drop policy if exists applied_ops_rw on public.applied_ops;
create policy applied_ops_rw on public.applied_ops
  for all to authenticated
  using      (user_id = (select app_private.my_tenant()))
  with check (user_id = (select app_private.my_tenant()));
