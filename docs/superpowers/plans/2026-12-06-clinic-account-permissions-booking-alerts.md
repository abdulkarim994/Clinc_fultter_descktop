# حسابات العيادات وتنبيهات الحجوزات — خطة التنفيذ

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** إعطاء صاحب المركز تحكمًا خادميًا بقراءة أربعة أقسام لكل حساب عيادة، والسماح بإضافة/تعديل المواعيد والدور فقط، وإرسال تنبيه Android قابل لإثبات القراءة وإعادة الإرسال.

**Architecture:** تحفظ العضوية والصلاحيات في `app_private` ويفرضها الخادم داخل RLS وعمليات المزامنة وRPCs. تحفظ أحداث الحجوزات وإيصالات القراءة وصندوق الإرسال في Supabase؛ ترسل Edge Function إشعارات FCM ذات بيانات عامة، بينما يجلب التطبيق الحجز بعد التحقق من الجلسة والعضوية. يربط Flutter ذلك بمنسق الجلسة الحالي وواجهات حسابات العيادات والمواعيد والدور.

**Tech Stack:** Flutter/Dart/Riverpod، Supabase Postgres/RLS/RPC/Edge Functions (Deno)، Firebase Cloud Messaging Android، اختبارات Flutter وpgTAP.

**Spec:** `docs/superpowers/specs/2026-12-06-clinic-accounts-booking-alerts-design.md`

## القيود العامة

- الصلاحيات الأربعة (`patients_records`, `xrays`, `finance`, `inventory`) مغلقة افتراضيًا للحسابات الحالية والجديدة؛ المواعيد والدور للقراءة والإنشاء والتعديل والإلغاء المنطقي فقط.
- لا يقبل الخادم أي صلاحية أو هوية مستأجر/عيادة مصدرها حمولة العميل دون مطابقتها بالعضوية الحالية.
- بيانات المرضى والعلاج لا تشمل مفاتيح المال أو الديون عند غياب `finance`؛ يُنفذ الإسقاط على الخادم.
- تجديد حق العرض المحلي لحساب العيادة كل 15 دقيقة؛ عند انتهاء المهلة تُحجب البيانات الحساسة حتى التحقق من الخادم.
- لا تُفتح صلاحية الأشعة قبل أن يتحقق عامل R2 من JWT والعضوية والعيادة والصلاحية لكل مسار ملف.
- لا تحتوي حمولة push اسم المريض أو بيانات طبية؛ قبول FCM ليس إثباتًا للتسليم أو القراءة.
- إذا لم توجد خدمة/كيان مخزون في النسخة الحالية، تبقى صلاحية المخزون بلا بيانات حتى إضافة القسم نفسه.
- اشتراك حساب العيادة يتبع اشتراك صاحب المركز.

## نقاط المراجعة التي يجب أن تثبتها الاختبارات

- استعمال مسار القراءة القديم عند غياب RPC v2 لا يعيد بيانات أوسع من المسار الجديد.
- المرضى المشتركون بين عيادتين لا يكشفون سجلات أو مبالغ العيادة غير المسندة.
- تغيير الصلاحية أو إيقاف الحساب أثناء جلسة يرفض الطلبات الجديدة، يمسح بيانات القسم بعد عودة الاتصال، ويحذف كتاباته المحلية المعلقة.
- إعادة ترقيم الدور وحقول المزامنة الداخلية لا تنشئ تنبيهات؛ قبول إعادة المزامنة لا يكرر الحدث.
- رفض إذن Android أو غياب رمز صالح يبقي الحجز في الصندوق ولا يحرك مؤشر القراءة.

---

### المهمة 1: عقد الصلاحيات وإدارة حساب العيادة

**الملفات:**
- تعديل: `supabase/functions/clinic-accounts/index.ts`
- تعديل: `lib/data/cloud/clinic_accounts_client.dart`
- تعديل: `lib/features/settings/clinic_accounts_section.dart`
- إنشاء: `lib/data/cloud/clinic_permissions.dart`
- إنشاء: `supabase/migrations/0142_clinic_member_permissions.sql`
- إنشاء: `test/p10e_clinic_permission_model_test.dart`
- إنشاء: `supabase/functions/clinic-accounts/index.test.ts`

**الواجهات:**
- تنتج الهجرة أعلام JSONB خاصة بأسماء الأقسام الأربعة، افتراضيها `false`، وتزيد `tenant_members.epoch` ذريًا عند تغييرها أو تغيير عيادات العضو.
- يضيف Edge Function الفعل `update_permissions { user_id, permissions }`، ويعيد `permissions` في `list` ونتيجة العضو في `create`؛ يتحقق الخادم من قائمة المفاتيح وأن القيم Boolean ومن كون الهدف عضو `clinic` تابعًا للمالك.
- يضيف Flutter `ClinicAccount.permissions` و`ClinicAccountsApi.updatePermissions(String userId, ClinicPermissions permissions)`؛ الحقول الناقصة في رد قديم تُفسر على أنها `false`.
- ينتج `ClinicPermissions` الأعلام الأربعة الثابتة مع JSON parse/serialize؛ تستخدمه بقية المهام.

- [ ] اكتب اختبارات Dart لفك صلاحيات الحساب، افتراضية `false`، رفض المفتاح غير المعروف، ونداء `update_permissions` بالـbody الصحيح.
- [ ] شغّل `flutter test test/p10e_clinic_permission_model_test.dart` وتأكد أن الاختبار يفشل قبل التنفيذ.
- [ ] اكتب اختبارات Deno تتحقق من رفض غير المالك، ورفض صلاحيات إضافية/غير Boolean، وتحديث أعلام العضو مع زيادة epoch داخل معاملة واحدة.
- [ ] شغّل `deno test supabase/functions/clinic-accounts/index.test.ts` وتأكد من فشل حالات التحقق المطلوبة قبل التنفيذ.
- [ ] أضف العمود/backfill في الهجرة، واجعل الصلاحيات كلها مغلقة للحسابات القديمة والجديدة، وارفع epoch عند `update_clinics` و`update_permissions`.
- [ ] نفذ التحقق وإعادة القراءة من Edge Function، ثم أظهر أربعة مفاتيح مستقلة بوصف عربي؛ أظهر «لا توجد وحدة مخزون في هذا الإصدار» عند خيار المخزون.
- [ ] شغّل الاختبارين السابقين و`flutter test test/p10c_membership_widgets_test.dart`.
- [ ] راجع الهجرة في قاعدة Supabase محلية قبل أي تطبيق بعيد.

### المهمة 2: فرض الصلاحيات في المزامنة وقراءات Supabase

**الملفات:**
- إنشاء: `supabase/migrations/0143_enforce_clinic_member_permissions.sql`
- إنشاء: `supabase/tests/clinic_member_permissions.test.sql`
- إنشاء: `test/p10e_clinic_member_sql_guard_test.dart`
- قد تتطلب قراءة/تعديل: `supabase/migrations/0120_isolation_membership.sql` إلى `0141_tenant_entitlements.sql` لتأسيس جسم الدالة النهائية الحي؛ لا تعدل الهجرات السابقة المنشورة.

**الواجهات:**
- تنتج `app_private.member_has_permission(text)` قراءة أعلام العضوية من `auth.uid()` والمستأجر الحالي فقط.
- يفرض `can_see_row` و`can_write_row` والـRLS والمنح أن حساب `clinic` يقرأ الأقسام الممنوحة ويكتب فقط `appointments` و`queue_patients` وفق عياداته؛ يُرفض حذف صفوف الحجوزات من حساب العيادة.
- تحذف الإسقاطات الخادمية مفاتيح المبالغ والدفعات والديون والحصص من `records` و`prosthetics` عندما تكون `finance=false`.
- تُراجع تعريفات قاعدة البيانات الفعلية قبل كتابة الهجرة الجديدة حتى لا تُنسخ نسخ محلية قديمة من دوال تجاوزتها تغييرات الإنتاج.

- [ ] أضف سيناريوهات pgTAP لمالك وعضوين في عيادتين وعضو في مركز آخر؛ تثبت منع تعديل صلاحيات الذات ومنع الكتابة إلى السجلات الطبية والمالية والإعدادات.
- [ ] شغّل `supabase test db supabase/tests/clinic_member_permissions.test.sql` وتأكد من فشل كل حالة غير مسموحة.
- [ ] طبّق القرار في RLS و`apply_changes` و`sync_rows` ثم كل قارئات `pull_changes` و`pull_changes_v2` و`bootstrap_window` و`fetch_entity_range(_v2)` و`fetch_entity_month` وتاريخ المريض القديم و`fetch_patient_history_v2` وبحث المرضى و`search_debts` و`list_active_patients` و`account_config_probe` وقراءات/كتابات المالية واللقطات والبصمات.
- [ ] امنع `staff:*` و`app.config` و`cfg:*` الحساسة، وقدّم فقط إعدادات الحد الأدنى للحجوزات؛ افحص نتائج الصفحات قبل حساب المؤشر أو حدود الصفحة.
- [ ] اختبر إسقاط مفاتيح المالية في كل شكل رد (مزامنة، بحث، تاريخ مريض)، مع بقاء الحقول السريرية عند `patients_records=true` و`finance=false`.
- [ ] شغّل `supabase test db` و`flutter test test/p10e_clinic_member_sql_guard_test.dart test/m35_clinic_isolation_test.dart test/s1_transport_v2_test.dart test/p4_debts_cloud_search_test.dart`.

### المهمة 3: صلاحيات الجلسة ومسح التخزين المحلي

**الملفات:**
- تعديل: `lib/data/cloud/membership_transport.dart`
- تعديل: `lib/app/providers.dart`
- تعديل: `lib/features/auth/account_cleaner.dart`
- تعديل: `lib/features/auth/membership_lock.dart`
- إنشاء: `test/p10e_member_permission_session_test.dart`

**الواجهات:**
- تضيف `Membership.permissions` و`Membership.permissionEpoch` إلى نتيجة `my_membership` و`renew_membership`.
- يضيف متحكم العضوية انتهاء تصريح العرض المحلي بعد 15 دقيقة؛ تُحسب المهلة بمؤقت monotonic أثناء الجلسة، وبعد إعادة تشغيل التطبيق يجدد العضوية قبل إظهار البيانات الحساسة. تغير epoch يجدد التصريح أو يمسح طبقات البيانات المحجوبة.
- يستهلك `ClinicPermissions` المنتج في المهمة 1.

- [ ] اكتب اختبارات لحساب عيادة بصلاحيات محدودة، انتهاء التصريح بعد 15 دقيقة، تغير epoch، إزالة الجداول/الصفوف وعمليات الكتابة المعلقة المحجوبة، وبقاء بيانات المالك كما هي.
- [ ] شغّل `flutter test test/p10e_member_permission_session_test.dart` وتأكد من فشل الحالات الجديدة.
- [ ] نفذ parsing للعضوية والتحقق من المهلة، واجعل إبطال القسم يتحقق عند الدخول واستئناف التطبيق وقبل فتح بياناته.
- [ ] امسح الذاكرة المحلية ونقاط التصدير المعلقة للأقسام المسحوبة، ثم أعد جلب نطاق القسم بعد تجديد العضوية.
- [ ] شغّل `flutter test test/p10e_member_permission_session_test.dart test/p10c_membership_controller_test.dart test/m30_account_switch_wipe_test.dart test/p10c_engine_revoked_test.dart`.

### المهمة 4: سجل أحداث الحجز وإيصالات القراءة

**الملفات:**
- إنشاء: `supabase/migrations/0144_booking_alert_outbox.sql`
- إنشاء: `supabase/tests/booking_alerts.test.sql`
- تعديل: `lib/data/cloud/supabase_transport.dart`
- إنشاء: `lib/data/cloud/booking_alerts_transport.dart`
- إنشاء: `lib/data/sync/booking_alert_event.dart`
- إنشاء: `test/p10e_booking_alert_contract_test.dart`

**الواجهات:**
- تنشئ قاعدة البيانات `booking_events`, `booking_receipts`, `booking_delivery_outbox`, `push_installations` في `app_private` مع مفاتيح فريدة على المستأجر والحجز والنسخة والمستلم.
- يضيف `get_clinic_booking_inbox(after, limit)` صفحات للأعضاء المخولين، و`get_booking_event_details(event_id)` لتفاصيل الحجز الحالية بعد فحص الصلاحية، و`mark_booking_event_read(event_id, revision)` إيصالًا idempotent للحدث المحدد، و`get_owner_booking_alerts(entity, booking_ids)` لحالة آخر حدث، و`resend_booking_event(event_id)` للمالك فقط مع تحقق unread وحدّ إرسال.
- يضيف `register_push_installation(installation_id, token, platform)` و`unregister_push_installation(installation_id)` ويربطهما بالمستخدم الحالي دون قبول هوية من العميل.
- تنشئ `apply_changes` حدثًا بعد قبول إنشاء/تعديل المالك، وتستثني حقول المزامنة وإعادة ترقيم الدور والصفوف الاصطناعية.
- ينتج المستودع `BookingAlertEvent` مع `eventId`, `entity`, `bookingId`, `clinicId`, `revision`, `readBy`, و`deliveryState`.

- [ ] اختبر أن قبول تعديل المالك وحده ينشئ حدثًا، وأن retry لـ`op_id` لا يكرر الحدث.
- [ ] اختبر تجاهل `_mod`, `_hlc`, `_origin`, `server_seq`, إعادة ترتيب الدور و`est_time` التلقائي، واستثناء `rec-*`, `pros-*` والفواصل.
- [ ] اختبر أن القراءة لا تُسجل من قائمة أو push، وأن إيصال حدث لا يقرّ حدثًا أحدث، وأن تغيير العيادة من حساب العيادة لا يفسد إيصال الحدث المفتوح، وأن الإعادة ترفض المقروء وتخضع للمهلة.
- [ ] شغّل `supabase test db supabase/tests/booking_alerts.test.sql` و`flutter test test/p10e_booking_alert_contract_test.dart`.
- [ ] أنشئ الجداول والدوال مع search_path ثابت وgrants ضيقة؛ اجعل حدث الحجز وصندوق الإرسال يكتبان في معاملة `apply_changes` نفسها بعد قبول العملية.
- [ ] أضف ناقل Flutter للصفحات، الإيصال والإعادة مع أخطاء typed وإزالة التكرار.
- [ ] شغّل اختبارات العقد السابقة و`flutter test test/m141_notifications_test.dart test/m56_queue_parity_test.dart`.

### المهمة 5: واجهات المواعيد والدور وحساب العيادة

**الملفات:**
- تعديل: `lib/features/appointments/appointments_tab.dart`
- تعديل: `lib/features/desktop/screens/appointments_desktop.dart`
- تعديل: `lib/features/desktop/screens/appointments_week_view.dart`
- تعديل: `lib/features/queue/queue_screen.dart`
- تعديل: `lib/features/queue/queue_desktop.dart`
- تعديل: `lib/features/shell/app_shell.dart`
- إنشاء: `lib/features/clinic_booking_inbox/clinic_booking_inbox_screen.dart`
- إنشاء: `lib/features/clinic_booking_inbox/clinic_booking_inbox_provider.dart`
- إنشاء: `test/p10e_booking_alert_ui_test.dart`

**الواجهات:**
- يستهلك الصندوق `BookingAlertsRepository.getClinicInbox({String? after, int limit = 50})`, `getEventDetails(eventId)`, و`markRead(eventId, revision)`.
- يستهلك مؤشر المالك `BookingAlertsRepository.getOwnerAlerts(entity, bookingIds)` ويعرض غير مقروء/قُرئ مع هوية قارئ الإيصال.
- واجهة الإعادة تستدعي `resend(eventId)` ولا تعرض إلا «أضيفت محاولة» أو خطأً مفهومًا.
- يحمل الإيصال `event_id + revision` للحدث الذي فتحه الحساب؛ لا يُقارن بتعديل أحدث أجراه حساب العيادة، بينما ينتج تعديل مالك لاحق حدثًا جديدًا وإيصالًا مستقلًا.

- [ ] اكتب اختبارات UI لحالات التحميل/فارغ/خطأ/غير متصل، مفتاحي قراءة لا يعتمدان اللون وحده، تأخر إيصال القراءة، رفض التكرار أثناء الإرسال، وصلاحيات القسم لا تتغير من حساب العيادة.
- [ ] شغّل `flutter test test/p10e_booking_alert_ui_test.dart` وتأكد من فشلها أولًا.
- [ ] أضف صندوق حجوزات الحساب ومرور فتح الحدث عبر بوابات تسجيل الدخول والعضوية والقفل، ثم حمل التفاصيل قبل إقرار القراءة.
- [ ] أضف مؤشر العلامتين في شاشات المالك التقليدية والدور على الهاتف وسطح المكتب؛ لا تعرضه للصفوف الاصطناعية.
- [ ] اجعل العلامة نصيًا «غير مقروء/قُرئ» لقارئ الشاشة، واضبط التركيز وأهداف اللمس وتعطيل الإرسال المكرر.
- [ ] شغّل `flutter test test/p10e_booking_alert_ui_test.dart test/m470_appointments_scoped_test.dart test/m56_queue_parity_test.dart test/desktop_appointments_test.dart`.

### المهمة 6: تنبيهات Android عبر FCM

**الملفات:**
- تعديل: `pubspec.yaml` و`pubspec.lock`
- تعديل: `android/app/src/main/AndroidManifest.xml`
- تعديل: `android/app/src/main/kotlin/com/dental/clinic/MainActivity.kt` إذا احتاج إنشاء قناة Android الأصلية.
- إعداد: FlutterFire Android app registration للمعرّفين `com.dental.clinic` و`com.dental.clinic.debug`؛ لا تُحفظ بيانات خدمة الإرسال في التطبيق.
- تعديل: `lib/main.dart` و`lib/app/providers.dart`
- تعديل: `lib/features/shell/app_shell.dart` لفتح الحدث بعد اكتمال بوابات الجلسة.
- إنشاء: `lib/data/cloud/push_registration_transport.dart`
- إنشاء: `lib/features/notifications/booking_push_coordinator.dart`
- إنشاء: `supabase/functions/send-booking-push/index.ts`
- إنشاء: `supabase/functions/send-booking-push/index.test.ts`
- تعديل: `lib/data/cloud/booking_alerts_transport.dart`
- إنشاء: `test/p10e_booking_push_test.dart`

**الواجهات:**
- يسجل `PushRegistrationTransport` التثبيت والرمز عبر RPC مصادق مرتبط بجلسة التطبيق الحالية؛ لا يستخدم Supabase SDK session كمرجع هوية.
- يعالج `BookingPushCoordinator` `onMessage`, `onMessageOpenedApp`, و`getInitialMessage`؛ كل ضغط يمر عبر بوابات الجلسة والمركز ثم يجلب الحدث من الخادم.
- ترسل Edge Function نصًا عامًا ومعرف `event_id` فقط، وتحذف token غير الصالح، وتحدّث حالة outbox.
- يتحقق endpoint الداخلي من سر استدعاء الخادم، ويتحقق من صلاحية FCM sender secret من بيئة Supabase؛ لا يقبل طلبات عامة لإرسال arbitrary event.

- [ ] اختبر التسجيل والتحديث والخروج وتبديل الحساب، رفض الإذن، عدم وجود Google Play Services، foreground/background/terminated، ومنع إشعارين foreground للحدث نفسه.
- [ ] اختبر Edge Function برموز مزيفة: حدث لمستأجر آخر، عضوية منتهية، recipient غير نشط، token مرفوض، إعادة إرسال، وأحداث مكررة.
- [ ] شغّل `deno test supabase/functions/send-booking-push/index.test.ts` و`flutter test test/p10e_booking_push_test.dart`.
- [ ] أضف `firebase_core` و`firebase_messaging` وpermission/channel على Android، وسجل الرموز بعد التحقق من العضوية والصلاحية.
- [ ] انشر Edge Function مع اعتماد FCM في secrets فقط؛ استخدم `pg_net` إن أمكن لتشغيل فوري و`pg_cron` للاسترجاع.
- [ ] شغّل `flutter test test/p10e_booking_push_test.dart test/m141_notifications_test.dart` ثم ابنِ APK تجريبيًا.
- [ ] تحقق على هاتف Android فعلي من الإذن، foreground، الخلفية، إنهاء التطبيق، الضغط، وفشل/إعادة محاولة FCM؛ لا تعتبر قبول FCM دليل قراءة.

### المهمة 7: تدقيق وإطلاق تدريجي

**الملفات:**
- تعديل: `docs/superpowers/specs/2026-12-06-clinic-accounts-booking-alerts-design.md` عند تغيّر أي قرار ثابت.
- تحديث: `supabase/functions/clinic-accounts/README.md` بخطوات الهجرة والنشر.
- إنشاء: `supabase/functions/send-booking-push/README.md` بأسماء الأسرار وخطوات إعداد FCM.

**الواجهات:**
- تشمل حزمة الإصدار التغييرات المتوافقة في التطبيق وهجرات Supabase ودوال Edge Function، وحالة صريحة لكل اعتماد خارجي لم يتوفر.

- [ ] شغّل `flutter test` لمجموعة الاختبارات الكاملة و`dart analyze`، واختبارات `supabase test db` وDeno؛ عالج كل فشل سببه التغيير.
- [ ] شغّل بناء Android release وتحقق من عدم اعتماد البناء على ملف Firebase سري محلي غير موثق.
- [ ] راجع كامل diff مقابل وثيقة التصميم وتأكد من عدم تعديل ملفات خارج المهمة.
- [ ] طبّق الهجرات على بيئة Supabase تطويرية وقارن تعريفات RPC قبل وبعد.
- [ ] اطرح خلف علم ميزة على حساب تجريبي، تحقق من owner/clinic/multi-clinic/cross-tenant ومن تطبيق عيادتين ومركزين.
- [ ] انشر الخدمات المطلوبة فقط بعد نجاح تحقق البيئة التجريبية؛ إذا لم تتوفر بيانات Firebase أو مصدر عامل R2، اترك الصلاحية المعنية مغلقة وسجّل المتطلب المحدد بدل ادعاء اكتمالها.

## الفجوات المعروفة

- مشروع Firebase وبيانات اعتماد إرسال FCM غير موجودة حاليًا. بناء الكود والاختبارات لا يكفي لإثبات وصول إشعار حقيقي قبل إعداد المشروع واختباره على جهاز.
- عامل Cloudflare R2 خارج مستودع Git الحالي. يجب اكتشاف مصدره/حسابه قبل تنفيذ قراءة الأشعة لحساب العيادة؛ يظل `xrays` مغلقًا إلى أن يطبق العامل العزل نفسه.
- لا توجد وحدة مخزون أو كيان مزامنة في النسخة الحالية؛ صلاحيتها لا تكشف بيانات حتى بنائها.
- لا يمكن حذف بيانات محلية من هاتف غير متصل عند تغيير الصلاحيات؛ يحد تصريح الخمس عشرة دقيقة مدة العرض ثم يحجب البيانات حتى تحقق الخادم.
