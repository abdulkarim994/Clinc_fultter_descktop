# Phase 3 Patients and Visits Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** بطاقات مرضى مجمعة دون تحميل تاريخ أسماء الصفحة إلى Dart، وفتح محلي موحد للملف بأول 20 زيارة دون انتظار التاريخ الخادمي، مع تكافؤ المال والهوية والإجراءات.

**Architecture:** Flutter/Riverpod وSQLite/SQLCipher الحاليون. مستودع قراءة بلا كتابة يعيد بطاقات وملخصات مجمعة وصفحات keyset؛ تبقى التفاصيل والطباعة قراءات صريحة مستقلة. بوابة SQL/الدلالة/الكلفة تسبق أي ربط بالواجهة، ولا ملخصات مخزنة أو تغيير للخادم.

**Tech Stack:** Flutter 3.44.8، Dart 3.12.2، Riverpod، sqlite3/SQLCipher، النقل القائم إلى Supabase؛ دون حزم جديدة.

**Spec:** `docs/superpowers/specs/2026-12-05-phase3-patients-visits-design.md`

## حالة التنفيذ الموثقة — مراجعة الشريحة 8

**المرحلة الثالثة غير مقبولة.** هذه حالة الشجرة العاملة غير المودعة، وليست
محتوى commit تنفيذ جديد. تبقى بوابة الكلفة الأصلية وقيود المال/الهوية كما هي.
نتائج الأوامر وحدود التغطية في `docs/PHASE3_PATIENTS_VISITS_RESULTS_AR.md`،
والمراجعة في `.superpowers/sdd/2026-12-05-phase3-patients-visits/task8-whole-change-review.md`.

| الشريحة | الحالة الحالية، لا قبول ضمني |
|---|---|
| 1 | التكافؤ له اختبارات، لكن المرشح مرفوض: بوابة الكلفة الصارمة فاشلة عند 100/1000/10000 زيارة. |
| 2 | غير منجزة؛ مزودات البطاقات الافتراضية لم تنتقل إلى المرشح. |
| 3 | حل الوجهة/مصنع الشاشة ومداخل الفتح والتهيئة المقصورة للـregistry موجودة؛ حدود server-only والملفات القديمة باقية. |
| 4 | صفحات keyset وسياق الدفعات وقراءة الزيارة الطازجة موجودة؛ هذا ليس وعداً بكلفة SQL ثابتة. |
| 5 | جلسة ونبضات/حراس موجودة؛ ربط حالة التاريخ يحتاج معالجة فقد outcome عند استعادة revision. |
| 6 | قراءات صريحة وإعادة تحقق للزيارة موجودة؛ بعض المسارات تستعمل الملخص المرفوض، وسحب الصلاحية أثناء PDF غير مثبت. |
| 7 | **جزئية فقط:** قائمة sliver بصفحات 20، مع بقاء تحميل تاريخ الملخص وبطاقات المعالجة؛ ليست شاشة bounded-read كاملة. |
| 8 | اكتملت أوامر التحقق والتوثيق بنتائج مثبتة أدناه؛ المراجعة R1–R6 مفتوحة، لا ترقية لقبول المرحلة ولا stage/commit ضمن التفويض الحالي. |

تصحيح مهم للـledger السابق: عبارة «المرشح غير مربوط» صحيحة لبطاقات القائمة
واستبدال ترويسة الملخص، **لا لكل المنتج**؛ `readProfileSummary` قابل للوصول
من آخر زيارة وتفاصيل المعالجة والطباعة، ومن استعادة جلسة التاريخ بعد تغير
المراجعة. هذا انحراف مكتشف لا قرار بالسماح بالمسار الأبطأ. لم تُصلحه الشريحة 8
ولم تُخفّف بوابة الكلفة. لا تُعلّم الشرائح 1–2 أو قبول الشريحة 7/المرحلة منجزة.

الـcheckboxes الأصلية أدناه تحفظ متطلبات RED/GREEN والمراجعة/commit كاملة؛
وجود أجزاء تنفيذية أو نجاح اختبارات لا يكفي لتعليم بند مركب لم تتحقق أجزاؤه.

تحديث 2026-12-06: الشامل **4719 نجاح/73 تخطٍ/0 فشل**، وكل ملفات Phase 3
الـ11 **99/0/0**، وregressions الـ29 **245/1/0**؛ الأوامر الثلاثة exit 0.
التحليل الصارم `--no-pub --fatal-infos --fatal-warnings` خرج 0 بلا مشكلات.
الأوقات والمدة الكاملة في تقرير النتائج و`task8-verification-summary.json`.
شُغّل الشامل مرة واحدة ثم المركزة/regressions/التحليل تسلسلياً، بدلاً من
ترتيب التحليل أولاً في البند الأصلي؛ لا إعادة شاملة. فشل تجميع JSON داخل
سكربت الدليل لا يغيّر نتائج Flutter؛ حُفظ الأصل وأُعيد استخراج البيان من
السجلات المنتهية. عائق الإشعار السابق زال ولا يشترط وصوله لقبول دليل السجل.
تعليم بندي التحقق 2 و3 أدناه يثبت تشغيلهما فقط، لا إغلاق الملاحظات أو الكلفة.

## Global Constraints

- المرجع المرحلي `docs/REPAIR_ROADMAP_2026_12_AR.md`، المرحلة 3؛ البحث وصفحاته وخوارزمية المطابقة للمرحلة 4.
- صفحة القائمة **20 اسماً**، لا 20 بطاقة؛ أول دفعة ملف **20 صف عرض** ثم 20 عند طلب المزيد، وsentinel واحد لا يُعرض.
- لا `take(20)` بعد تحميل التاريخ، ولا تاريخ نحيف كامل يعاد إلى Dart، ولا نقل ذلك العمل إلى Future بوصفه حلاً.
- لا ملخصات مالية مخزنة، ولا تغيير بروتوكول التاريخ أو سقفه القائم **2000 صف**؛ الملخص محلي لا إثبات اكتمال خادمي.
- أسبقية JSON على الأعمدة، وأنواع القيم، وأول دين مطابق بترتيب المصدر، وترتيب جمع `num` كلها من المرجع؛ لا تقريب أو SUM يغير الناتج الخام.
- الهاتف الخام ثم المسكوك ثم الروابط النوعية مع حارس الدورات؛ الانقسام من كامل النطاق المحلي، لا أول صفحة. لا إلحاق صف بلا هاتف تخميناً بسميّ.
- لا تغيير كتابة المجال/المزامنة/المال/الأرصدة/الهوية أو الحراس الأمنية أو pending edits؛ لا إضعاف اختبار أو skip جديد.
- استثناء عرض مسمى بعد شاهد بوابة 1: بطاقات القائمة تتبع أصل الهوية المؤهل خارج أسماء الصفحة كما في مرجع الملف/البحث الكامل؛ لا تحافظ على فصل `none` الخاطئ في القائمة القديمة. راجع قرار التنفيذ المسمى بالتصميم والـledger. لا تغير بيانات مخزنة أو قوانين الجمع؛ يُوثق فرق توزيع البطاقة ولا يُدّعى تطابقها التام مع القديم في هذا الشاهد.
- كل قراءة وروابطها مقيدة بالحساب والمحذوف والعضوية؛ تغيير DB/الحساب/العيادة أو التخلص يمنع نشر نتيجة متأخرة.
- احتفظ بعرض المكتب المتداخل داخل `DetailHost`، والتدقيق وautoPrint وسلوك الرجوع؛ لا تحويل اللوحة إلى صفحة تلقائياً.
- لا push/merge/deploy أو SQL إنتاجي. commits محلية محددة الملفات فقط؛ لا `git add .` أو reset/checkout لاستعادة عمل الغير.
- الملفات المحمية: `windows/flutter/generated_plugin_registrant.cc` و`.h` و`generated_plugins.cmake`؛ بصماتها الأصلية في قسم التحقق أدناه.
- فشل LF/CRLF التاريخي في `test/r2_and_sql_0133_guard_test.dart:145–147` لا يُخفى ولا يصلح ضمن المرحلة. نتيجة الشامل تُذكر كما هي، لا «أخضر» مع استثناء مسكوت عنه.

## Review Focus

1. نتائج خادمية بلا registry محلي، أو بحث اسمي محدود لا يجد ID: لا ملف متخيل ولا اختيار سميّ؛ اختبار الشريحة 3.
2. JSON غير صالح أو اختلاف نوع JSON عن العمود، وIDs رقمية/نصية: نفس الدلالة المرجعية أو توقف الاستعاضة، لا أصفار صامتة؛ الشريحة 1.
3. نفس ID في سجل وتركيبة، أو انقسام لا يظهر إلا بعد الزيارة 20: لا سقوط/دمج أو تغير الهوية عند المزيد؛ الشريحتان 1 و4.
4. تعديل/مزامنة أثناء تحميل المزيد ثم تبديل العضوية/الحساب: لا لصق مراجعتين أو تسرب نتيجة قديمة؛ الشريحة 5.
5. autoPrint وتفاصيل خدمة أو رقم دفعة يعتمد على صف خارج الصفحة: قراءة صريحة كاملة للنطاق المطلوب، لا تفسير الصفحة على أنها الملف؛ الشريحتان 6 و7.

---

## خريطة الملفات والعقود المشتركة

**Create:**
- `lib/data/repositories/patient_read_models.dart`: DTOs محايدة لا تستورد widgets أو features.
- `lib/data/repositories/patient_read_repository.dart`: مسند النطاق والهوية والتجميع وصفحات الزيارات والتفاصيل المقصورة.
- `lib/data/db/patient_read_functions.dart`: تسجيل دوال SQL الدلالية على المقبض عند الحاجة، مرة لكل اتصال، بلا cache صفوف تاريخ أو استعلام داخل callback.
- `lib/core/patients/patient_read_fold.dart`: reducers نقية مشتركة عند الحاجة للاستخراج من المرجع؛ ليست نسخة ثانية من قوانين المال.
- `lib/features/patients/patient_read_adapters.dart`: تحويل البطاقة المجمعة إلى `PatientAgg`/`ClinicPatientRow` الحاليين دون entries.
- `lib/features/patients/patient_profile_session.dart`: جلسة قراءة قابلة للتخلص، مراجعات وصفحات وحالة التاريخ البارد.
- `lib/features/patients/patient_profile_reads.dart`: ربط Riverpod للجلسة والقراءات الصريحة للأقسام والإجراءات.
- `lib/features/patients/patient_profile_target.dart`: وجهة محلولة مستقلة عن طريقة عرضها.
- `lib/features/patients/patient_visits_list.dart`: بناء زيارات كسول، المزيد وإعادة المحاولة.
- `test/support/phase3_patient_fixture.dart`: SQLCipher fixtures وoracle وجاسوس كلفة، ببيانات اصطناعية فقط.
- `test/phase3_*_test.dart` و`test/perf/phase3_patient_read_probe.dart`: الأدلة المحددة بكل شريحة.

**Modify:** `repositories.dart` لإضافة `patientReads` خارج قائمة مستودعات sync، و`patients_logic.dart` فقط لاستخراج reducers/المحول الضروري مع بقاء واجهاته؛ `local_db.dart` فقط إن احتاج تسجيل الدوال دورة حياة مشتركة. `patients_repository.dart` لمرشحي registry. ملفات الفتح والشاشة والقائمة ومداخل المكتب/المالية كما في الشرائح أدناه. لا إعادة هيكلة عامة.

العقود التالية هي حدود بين الشرائح؛ تفاصيل CTE واختيار UDF مسؤولية الشريحة 1 ولا تنتقل للواجهة:

```dart
// patient_read_models.dart (Row = Map<String, Object?> كما في المستودعات)
PatientReadScope({required Object databaseIdentity, required String ownerUid,
  required String patientId, required String name, required String clinic,
  required String identity, required Object revision});
PatientReadTotals; // num: total, grossTotal, debtTotal, debtRemaining, labTotal, labPaid
PatientCardRead;   // name, clinic, identity, phone, totals, visitCount, lastDate,
                  // lastMod, lastActivity, sawActivity, firstClinic?, anyPros,
                  // anyReport, services, allPhones؛ لا entries أو raw rows
PatientTreatmentSummary; // service, isPros, paidTotal, grossTotal, count, colorIdx
PatientProfileSummary;   // totals, analysisTotal, visitCount, visibleVisitCount,
                        // headerPhone, effectiveIdentity, treatments
PatientVisitKey;    // String kind ('r'/'p'), String id؛ equality تشمل الاثنين
PatientVisitCursor; // dateKey, activityKey (num), id, kind, scope revision
PatientVisitPage;   // List<Row> items (مع _kind), cursor?, bool hasMore
PatientVisitContext; // linkedDebt?, paymentDebt?, String installmentLabel
```

حقول DTOs immutable؛ أي collection لا تحمل صفاً لكل زيارة. `services/allPhones` ومجموعات الخدمات قد تنمو بتنوع القيم، فلا وعد بكلفة ثابتة أمام تنوع غير محدود. الإجماليات هنا لا تضيف التحاليل تلقائياً؛ الشاشة تجمع `analysisTotal` في المواضع المرجعية نفسها فقط. مؤشرات القراءة ليست metadata مخزنة ولا تمر للمزامنة.

## سير كل شريحة

RED اختبار فاشل للسلوك المطلوب → GREEN أقل تغيير → regression → مراجعة → commit محلي. فشل compilation عند إضافة واجهة قد يكون RED أولياً، لكنه لا يكفي: بعد وصل الواجهة أثبت فشل assertion السلوكي قبل إصلاحه. لا commit بstub أو اختبار متخطى. في التنفيذ بالعوامل: منفذ جديد ثم مراجع مستقل لكل شريحة، ومعالجة ملاحظاته قبل التالية؛ في التنفيذ المباشر: نفس البوابات الذاتية ثم مراجع مستقل للفرع كله. لا تُعد موافقة المراجع إثبات أداء.

احفظ أوامر وexit codes ونتائج RED/GREEN والكلفة والمراجعات في `.superpowers/sdd/2026-12-05-phase3-patients-visits/` بملفات جولات منفصلة؛ لا تحذف فشلاً أو بيانات دليل سابق، ولا تسجل أسماء أو هواتف مرضى حقيقيين.

### الشريحة 1: بوابة القراءة المجمعة والتكافؤ — دون UI

**Files:** create models/repository/functions/fold/fixture أعلاه؛ modify `lib/data/repositories/repositories.dart` و`lib/features/patients/patients_logic.dart` عند مشاركة reducer؛ tests `test/phase3_patient_read_equivalence_test.dart`، `test/phase3_patient_read_cost_test.dart`، probe المذكور.

**Interfaces:**
- `PatientReadRepository(LocalDb db)`؛ `Repositories.patientReads`.
- `List<PatientCardRead> readCards({required List<String> names, required Set<String> clinics})`؛ clinics الفارغة = لا تقييد إضافي، لا تجاوز للعضوية.
- `PatientProfileSummary readProfileSummary(PatientReadScope scope)`؛ يتحقق من DB/owner والنطاق الحي ولا يعيد صفراً عند خطأ.
- عند استخدام UDF: `void registerPatientReadFunctions(LocalDb db)` مع تسجيل idempotent لكل مقبض؛ مشاركة التحويلات المرجعية لا JSON decode كامل لكل تاريخ داخل callback.

- [ ] **1. RED:** أضف oracle من `buildPatientMap` + `clinicPatients` و`patientForClinic` + التحاليل + `treatmentCards` الحاليين؛ قارن snapshots كل الحقول أعلاه والقيم الخام ونوع `num` والأرقام المعروضة. fixtures منفصلة لأسبقية JSON/null/غائب/صفر/نص/boolean، كسور حساسة لترتيب الجمع، أول دين من عدة ديون، ID رقمي مقابل نصي، Unicode trim، أرشفة، ديون يتيمة، هاتف خام/مسكوك/none، روابط خارج الاسم والعيادة، دورة/self-reference، أب أجنبي أو محذوف، وتساوي IDs بين الجداول. اختبار JSON malformed يقارن سلوك parser الفعلي؛ لا يفترض أن الخطأ يتحول إلى صفر.
  assertions أساسية في `aggregate cards preserve the legacy raw money`، إضافة إلى snapshot الحقول الكامل: `expect(actual.totals.total, expected.total); expect(actual.totals.total.runtimeType, expected.total.runtimeType);`، وفحص غياب raw payload من نموذج القراءة نفسه.
- [ ] **2. Run RED:** `flutter test test/phase3_patient_read_equivalence_test.dart test/phase3_patient_read_cost_test.dart --reporter expanded`؛ احفظ سبب الفشل المحدد لا مجرد رمز خروج.
- [ ] **3. GREEN:** نفذ العقود دون UI. eligibility/identity مشترك للملخص والصفحات المقبلة، الطي بترتيب المصدر المرجعي لا SUM غير مضمون. SQL يحل الروابط والأهلية قبل reducer؛ الحالة التجميعية لا تحتفظ بقوائم التاريخ أو JSON كامل. يسمح بفحص SQLite داخلي لا بإعادة جميع صفوفه إلى Dart أو تحميلها في aggregate. عامل الانقسام الكامل واتحاد الهواتف عبر العيادات منفصلين عن بيانات عرض الصفحة.
- [ ] **4. Verify:** شغّل الاختبارين و`flutter test test/m470_patient_profile_scoped_test.dart test/m438_patient_identity_test.dart test/m181_identity_isolation_test.dart --reporter expanded`؛ المطلوب كل الاختبارات ناجحة بلا تعديل لتوقعات المرجع لإخفاء اختلاف. راجع APIs مكتبة sqlite3 المثبتة وSQLCipher الفعلي عند اختيار UDF.
- [ ] **5. Measure gate:** شغّل `flutter test test/perf/phase3_patient_read_probe.dart --reporter expanded`. قبل/بعد نفس 20 اسماً و100/1000/10000 زيارة، payload تقارير كبير وحساب أجنبي؛ warm-up ثم 10 عينات محفوظة. سجل SQL/EXPLAIN والصفوف/البايتات الخارجة وfull-decode وp50/p95 والزمن والذاكرة المتاحة. مخرج البطاقات/الملخص بلا تاريخ، لا اختلاف مال/هوية، ولا تباطؤ مثبت على نفس fixtures؛ فرق داخل ضوضاء العينات ليس إثبات تحسين. عند اختلاف أو غياب تحسن قابل للإثبات: توقف ولا تصل UI، اعرض الدليل لمراجعة التصميم؛ لا تخفف البوابة.
- [ ] **6. Review/commit:** راجع أسبقية JSON وترتيب المال والروابط والتكلفة ثم stage فقط ملفات الشريحة واختباراتها؛ `git diff --cached --check` ثم `git commit -m "feat: add equivalent aggregate patient reads"`. وثق قرار عبور البوابة بالأرقام.

### الشريحة 2: ربط بطاقات القائمة الافتراضية

**Files:** create `lib/features/patients/patient_read_adapters.dart`؛ modify `lib/features/patients/patients_tab.dart` (`_buildPagePatientMap`, `clinicPageRowsProvider`, `clinicsPageRowsProvider`)؛ test `test/phase3_patient_cards_test.dart`.

**Interfaces:** consumes `readCards`؛ produces `PatientAgg patientCardAgg(PatientCardRead card)` وجسر providers الحاليين مع `entries.isEmpty`. لا يستعمل محول البطاقة كملخص ملف كامل.

- [ ] **1. RED:** `default clinic and multi-clinic cards never fetch page history`: spy حقيقي يقيس returned rows/bytes، 20 اسماً تنقسم لهويات وتظهر بعدة عيادات؛ تطابق الترتيب والمال والشارات والهواتف والأرشفة والاختيار. أثبت أن كل من الهاتف و`RecordsDesktop` يستهلك المصدر الجديد، وأن البحث والفلاتر الاحتياطية باقية على عقودها.
  في `card adapter contains no visit entries`: `expect(patientCardAgg(card).entries, isEmpty);` مع مقارنة باقي حقول البطاقة بالمرجع لا الاكتفاء بغياب entries.
- [ ] **2. Run RED:** `flutter test test/phase3_patient_cards_test.dart --reporter expanded`؛ الفشل قراءة تاريخ/اختلاف بطاقة، لا صرف النظر عن spy.
- [ ] **3. GREEN:** استبدل بناء بطاقات المسار الافتراضي فقط بنتيجة التجميع والمحول؛ احتفظ باختيار أسماء keyset ومراقبات membership/revisions وإعدادات الهوية. لا تعِد `clinicPatients` على صفوف مختلقة أو تقطع عدد البطاقات إلى 20. `patients_tab.dart` يحتوي NUL حقيقية في المفاتيح: حرر المواضع المطلوبة فقط، لا إعادة ترميز/تنظيف شامل.
- [ ] **4. Verify:** `flutter test test/phase3_patient_cards_test.dart test/m470_clinic_cards_scoped_test.dart test/m472_clinic_ordered_names_test.dart test/m323_active_clinics_duplicate_test.dart --reporter expanded`؛ كل الحالات ناجحة، ولا استدعاء `getByBlobNames` لتاريخ أسماء الصفحة في المسار الافتراضي.
- [ ] **5. Review/commit:** الملفات الثلاثة فقط؛ `git diff --cached --check` و`git commit -m "perf: use aggregate reads for default patient cards"` بعد المراجعة.

### الشريحة 3: وجهة فتح واحدة مع بقاء اللوحات المكتبية

**Files:** create `lib/features/patients/patient_profile_target.dart`؛ modify `patient_profile_identity.dart`, `open_patient_profile.dart`, `lib/data/repositories/patients_repository.dart`؛ مداخل `patients_tab.dart`, `patient_profile_screen.dart` (إعادة الفتح بعد rename), `unified_search_section.dart`, `file_code_scan.dart`, `file_code_duplicates.dart`, `lib/features/finance/{debts_section,treasury_tables,analyses_registry,debts_cloud_search_panel}.dart`, `lib/features/records/daily_income_screen.dart`, `lib/features/desktop/screens/{home_desktop,records_desktop}.dart`؛ tests `test/phase3_patient_open_test.dart` و`test/phase3_patient_registry_open_test.dart`.

**Interfaces:**
- `List<Row> PatientsRepository.profileCandidates(String name)`؛ مرشحو التطبيع الكامل بلا حد بحث، مقيدون بالحساب والمحذوف. لا نقل جميع registry إلى Dart؛ SQL/UDF للتطبيع المشترك عند الحاجة.
- `PatientProfileTarget? resolvePatientProfileTarget(Repositories repos, {required String name, String patientId = '', String phone = '', String clinic = '', String identity = '', bool autoPrint = false})`؛ الناتج immutable يحوي name/patientId/clinic/identity/autoPrint المحلولة. لا IO شبكي.
- `Widget patientProfileForTarget(PatientProfileTarget target)`؛ نقطة إنشاء الشاشة المشتركة. `openPatientProfileByName` يحتفظ بمعاملاته ويضيف phone/autoPrint، ويستخدم resolver/factory. المكتب يستخدمهما مع `showDesktopPanel`/الاختيار المضمن لا Navigator خارجي مفروض.
- `String? PatientReadRepository.firstProfileClinic({required String patientId, required String rawAlias})`؛ أولوية debts ثم records ثم prosthetics، aliases ثم ترتيب المصدر كالحالي، وtruthiness مطابقة، `LIMIT` بعد الأهلية.

- [ ] **1. RED:** unique normalized name/raw alias/phone/none وغياب أو حذف ID/genuine ambiguity؛ clicked clinic لها الأولوية. اختبر كل مدخل محصور مع target الصحيح، لوحة مكتب/رجوع وautoPrint، واثبت عدم getAll/تحميل قوائم التاريخ لاكتشاف العيادة. أضف source guard يحصر إنشاء الشاشة داخل factory مع اختبارات widgets لا الاكتفاء بـgrep.
- [ ] **2. RED server-only:** local registry موجود + نقل تاريخ معلق ⇒ target يظهر دون await ولا جلب قبل حل الغموض. registry غائب ⇒ `searchColdPatientsNow(name)` للـregistry فقط، ثم تحقق **ID الخادمي نفسه** حيّاً بالاسم/السياق؛ نجاح البحث لا يكفي. إن كان البحث محدوداً/قصر الاسم/العلم مطفأ/خطأ أو لم يجد ID: لا history fallback ولا ملف مختلق؛ toast قابل لإعادة المحاولة. النتيجة الغامضة أو تبديل الحساب أثناء الانتظار لا يفتح شيئاً. مسارا unified search/debts cloud يختبران منفصلين.
- [ ] **3. Run RED:** `flutter test test/phase3_patient_open_test.dart test/phase3_patient_registry_open_test.dart --reporter expanded`.
- [ ] **4. GREEN:** نفذ resolver والمرشحين وfirst-clinic ثم رحّل المداخل مع بقاء طريقة العرض. انقل إشعال history من المنادي والمدخل إلى hook واحد لكل مثيل ملف بعد أول إطار، يستعمل `fetchPatientHistoryOutcome` ويعرض محدودية المصدر؛ الشريحة 5 تنقل ملكية هذا hook إلى الجلسة ولا تضيف إشعالاً ثانياً. بحث registry عند غيابه فقط عملية تهيئة هوية قبل الفتح وليست جلب تاريخ، ولا تعديل لترتيب نتائج البحث أو بروتوكوله. لا upsert من hit ناقص ولا اتباع ID بديل لأن الاسم تطابق. استخدم السياق/صلاحية العضوية الحالية ثانية بعد await.
- [ ] **5. Verify:** شغّل اختبارات الشريحة و`flutter test test/m379_treasury_open_profile_test.dart test/m438_patient_identity_test.dart test/m234_patients_paths_test.dart --reporter expanded`؛ احصر المداخل مجدداً بنصوص الملفات بما فيها `patients_tab.dart` عبر PowerShell عند NUL. اكتب جدول المدخل/طريقة عرضه/اختباره في الدليل. أثبت بقاء جلب التاريخ مرة واحدة بعد الإطار مع هوية موثوقة، وعدم منع الشبكة المعلقة للفتح.
- [ ] **6. Review/commit:** stage الملفات المسماة التي تغيرت فقط؛ check ثم `git commit -m "refactor: resolve patient targets across profile entry points"`.

### الشريحة 4: صفحات الزيارات المقصورة وسياق الدفعات

**Files:** modify models/repository/functions؛ tests `test/phase3_patient_visit_pages_test.dart` و`test/phase3_patient_visit_context_test.dart`؛ المرجع `lib/features/archive/month_stats.dart`, `lib/features/patients/record_row_logic.dart`, `lib/features/finance/treasury_logic.dart` لا تغيير ترقيمها التاريخي.

**Interfaces:**
- `PatientVisitPage readVisitPage(PatientReadScope scope, {PatientVisitCursor? cursor, int limit = 20})`؛ رفض cursor من نطاق/مراجعة أخرى.
- `Map<PatientVisitKey, PatientVisitContext> readVisitContexts(PatientReadScope scope, List<PatientVisitKey> keys)`؛ ديون الربط الأولى بترتيبها الخام، وخدمة/رتبة دفعة لا تتغير بالصفحة.

- [ ] **1. RED:** لـ0/1/19/20/21/40/41 صفاً: جمع الصفحات يساوي العرض المرجعي مرتباً، uniqueness `(kind,id)`، page ≤20 وsentinel فقط، hasMore صحيح؛ سجل/تركيبة بنفس ID/التاريخ/النشاط كلاهما محفوظ. null/تواريخ غير صالحة/offset timezone وتاريخ محلي/نشاط سالب وغير منتهٍ بمقارِن Dart المرجعي، لا ترتيب النصوص أو UTC البديل. صفوف مستبعدة قبل LIMIT، وانقسام يظهر بعد أول 20 لا يغير النطاق. cursor قديم يرفض لا ينهي النتائج صامتاً.
  assertions لـ`21 visits require exactly two pages`: `expect(first.items.length, 20); expect(first.hasMore, isTrue); expect(second.items.length, 1); expect(second.hasMore, isFalse); expect(allKeys.toSet().length, 21); expect(allKeys, referenceKeys);`.
- [ ] **2. RED contexts:** دفعة #21 ظاهرة في أول صفحة وعشرون دفعة خارجها، installments بلا createdAt/date تحتاج بيانات سجل الدفع المرجعي؛ label يساوي `installmentSeqForRecord` في كل الصفحات. دينان لنفس الأصل، IDs بين جدولين، دين محذوف/أجنبي؛ لا استدعاء تاريخ ملف كامل. قراءة الدين/سجلات دفعاته المقصورة مسموحة، لكن لا تُسجل كتفاصيل ذات كلفة ثابتة إن كان الدين ضخماً.
- [ ] **3. Run RED:** `flutter test test/phase3_patient_visit_pages_test.dart test/phase3_patient_visit_context_test.dart --reporter expanded`.
- [ ] **4. GREEN:** SQL range/identity + visibility ثم order/seek/limit+1. فاصل النوع تنازلي ثابت (`r` قبل `p`) بعد date/activity/id؛ طبّق نفس الترتيب في oracle للتعادل الكامل فقط. فك JSON الكامل للصفوف ≤21 لا التاريخ؛ لا hydration للـsentinel إن أمكن. contexts مستقلة بمفاتيح الصفحة لا report/history lists؛ شارك منطق ترتيب الأقساط المرجعي لا إعادة ترقيم. استعلامات context لا تنشر آباء خارج scope.
- [ ] **5. Verify:** اختبارات الشريحة و`flutter test test/m238_installment_date_order_test.dart test/m103_debt_teeth_visibility_test.dart --reporter expanded`؛ قياس عدد/بايتات الزيارات والتفاصيل منفصلين. إن احتجت فهرساً: أثبت الحاجة بـEXPLAIN واختبر قاعدة جديدة وقاعدة موجودة قبل إضافته محلياً؛ لا migration خادمي.
- [ ] **6. Review/commit:** ملفات الشريحة المحددة فقط؛ check ثم `git commit -m "feat: read stable keyset patient visit pages"`.

### الشريحة 5: جلسة الملف والمراجعات وحالة المصدر

**Files:** create `patient_profile_session.dart`, `patient_profile_reads.dart`؛ tests `test/phase3_patient_profile_session_test.dart`؛ modify الشاشة لوصل lifecycle فقط لا استبدال العرض حتى 7.

**Interfaces:**
- `PatientProfileSession` يستقبل `PatientReadRepository` وscope و`Future<PatientHistoryOutcome> Function() fetchHistory`؛ `Future<void> loadInitial()`, `Future<void> loadMore()`, `void replaceScope(PatientReadScope scope)`, `void startHistoryAfterFirstFrame()`, `void dispose()`؛ getters summary/page items/hasMore/loading/error/historyOutcome. الجلسة listenable محلية لا singleton.
- لحقن التأخير/الفشل دون جعل SQLite وهمياً async، اقبل loaders اختياريين: `Future<PatientProfileSummary> Function(PatientReadScope) readSummary` و`Future<PatientVisitPage> Function(PatientReadScope, PatientVisitCursor?) readPage`؛ الافتراضي wrappers للقراءات المتزامنة الحالية، والاختبارات Completers. Future ليست تحسين الكلفة؛ SQL المقصور من 1/4 هو التحسين.
- المفتاح من repos/DB owner + registry ID + clinic + effectiveIdentity + patient/finance/appt revisions القائمة + عضوية/إعدادات الهوية؛ لا cursor يعبر المفتاح. queue rev يبقى مراقباً لقسم الدور كما حالياً.

- [ ] **1. RED:** duplicate-more ⇒ طلب واحد؛ فشل المزيد يبقي rows وhasMore ويتيح retry؛ فشل الملخص حالة خطأ لا 0/0. تعديل/حذف/إضافة ومزامنة بعد الصفحة 1 تبطل cursor وتعيد حتى عدد الدفعات المطلوب (لا التاريخ كله) من snapshot جديد. stale page/summary/history بعد account/DB/clinic/identity/membership change أو dispose تُهمل؛ نفس ID بحسابين لا cache مشترك.
- [ ] **2. RED history:** معلّق بلا نهاية لا يمنع initial؛ history يبدأ مرة واحدة بعد الإطار لا قبل حل target. اختبر outcomes offline/disabled/inFlight/error/capped/completed دون تحويل completed إلى اكتمال أرشيف مثبت؛ projection يستدعي القراءة من revision جديد. لا طلب مزدوج من مداخل 3. لا توهم حالة inFlight عابرة بأنها نتيجة المكتمل؛ المزامنة/إعادة المحاولة تبقي حد المعرفة واضحاً.
- [ ] **3. Run RED:** `flutter test test/phase3_patient_profile_session_test.dart --reporter expanded` باستخدام Completers/nondelayed fakes لا sleeps.
- [ ] **4. GREEN:** generation fence لكل async continuation، مزامنة loadMore، release للقوائم عند dispose، وإعادة قراءة bounded بعد تغير revision. انقل hook التاريخ من الشريحة 3 إلى الجلسة واحذف نسخته السابقة في التغيير نفسه. لا ترحيل/كتابة داخل session؛ تستعمل `fetchPatientHistoryOutcome` والنقل/السقف والحراس القائمين بلا تعديلها.
- [ ] **5. Verify:** اختبار الشريحة مع اختبارات الفتح والصفحات؛ المطلوب أول local state مستقل عن future التاريخ ولا late notification بعد dispose. إبقاء مراجعات الأقسام الحالية لا حذفها بدعوى الأداء.
- [ ] **6. Review/commit:** check ثم `git commit -m "feat: isolate profile read sessions and history status"`.

### الشريحة 6: تفاصيل الخدمات والأقسام والإجراءات والطباعة عند الطلب

**Files:** modify `patient_profile_reads.dart`, repository/models عند احتياج تفاصيل؛ `patient_profile_screen.dart` لمستهلكي الإجراءات؛ tests `test/phase3_patient_profile_actions_test.dart`, `test/phase3_patient_profile_print_test.dart`.

**Interfaces:**
- `List<TreatmentCardRec> readTreatmentDetails(PatientReadScope scope, PatientTreatmentSummary group)` في طبقة feature reads، لا يستورد مستودع data نوع feature؛ repository يعيد DTO/Rows محايدة للتفاصيل. أرقام ملخص الخدمة تعاد من الشريحة 1 لا قائمة records مخفية.
- `MoneyTables readProfileActionTables(Repositories repos, PatientReadScope scope)` في feature reads، تحميل صريح عند إجراء يستلزم كامل النطاق؛ لا ينادى من build/initState/header أو لحساب معلومات بطاقة.
- `MoneyTables readProfilePrintTables(Repositories repos, PatientReadScope scope)` يقرأ نطاق الطباعة المحلي الكامل؛ الطباعة تظل على واجهاتها الحالية بعد بيان محدودية المصدر.
- `Row? PatientReadRepository.readVisit(PatientReadScope scope, PatientVisitKey key)`؛ إعادة قراءة الصف الحي المؤهل قبل تعديل/حذف، لا الاعتماد على نسخة صفحة قديمة.

- [ ] **1. RED readers:** الخدمة ذات 1000 سجل تنتج summary دون records؛ استدعاء `readTreatmentDetails` الصريح وحده يعيد تفاصيلها وتطابق `treatmentCards`. اختبر loaders الأقسام والفون/medical key/knownPhone وآخر زيارة مقابل المرجع الكامل دون تمرير الصفحة كأنها التاريخ. اختبار UI بأن النقرة وحدها تجلب التفاصيل، وأن الأقسام غير النشطة لا تقرأ تاريخها، مملوك للشريحة 7؛ لا تطلب نجاح واجهة لم تُرحّل بعد في هذه الشريحة.
- [ ] **2. RED actions:** تعديل/حذف زيارة قديمة وتقاريرها/دينها، أسنان مشغولة خارج الصفحة، quick visit وتحذير التعارض، rename بعد تغيير الهوية، تدقيق وrollback، pending edit متزامن أو حذف أثناء dialog؛ نفس نتائج المسار المرجعي ولا كتابة على سميّ. لا تطعم دالة تتوقع full history بالصفحة أبداً.
- [ ] **3. RED print:** 41 زيارة و20 محملة ⇒ الطباعة تحوي 41 محلية لا 20، autoPrint بعد أول إطار، اختيار طباعة أخرى أثناء طلب قديم لا يغير المريض، حالة cap/error/offline تُظهر قيد المحلي قبل كشف شامل. عدم وجود archive proof لا يتحول إلى «ملف كامل من الخادم» عند completed.
- [ ] **4. Run RED:** `flutter test test/phase3_patient_profile_actions_test.dart test/phase3_patient_profile_print_test.dart --reporter expanded`.
- [ ] **5. GREEN:** افصل `_tcCard`/نافذة التفاصيل عن summary DTO، وانقل القراءات الكاملة اللازمة فعلاً إلى callbacks الأقسام/الأفعال. احتفظ بمعاملات الكتابة والتدقيق وحراس الصلاحيات والفحص الطازج الحالية؛ لا تستبدل فحص freshness بملخص. اجلب مرجع الطباعة من explicit read، واجعل الفشل يمنع كشفاً زائفاً لا يطبع صفراً أو صفحة جزئية.
- [ ] **6. Verify/review/commit:** اختبارات الشريحة و`flutter test test/m103_debt_teeth_visibility_test.dart test/m400_profile_header_test.dart test/m200_windows_printing_test.dart --reporter expanded`؛ راجع call graph لكل `_records/_pros/_debts/entries` في الشاشة، ثم check و`git commit -m "refactor: load profile action and print details on demand"`.

### الشريحة 7: ربط الملخص والزيارات الكسولة بالهاتف والمكتب

**Files:** create `patient_visits_list.dart`؛ modify `patient_profile_screen.dart`, `patient_profile_reads.dart`؛ test `test/phase3_patient_profile_widget_test.dart`.

**Interfaces:** `PatientVisitsList` يستهلك session.items/context/error/hasMore وonMore وitemBuilder الحالي؛ keys `(kind,id)`؛ لا يستقبل full history. summary = ناتج 1، contexts = 4، lifecycle = 5، actions = 6.

- [ ] **1. RED:** في widget harness مريض 100/1000/10000 زيارة: أول فتح ≤20 زيارة +sentinel، ملخص كامل محلي وخدمات بلا records، لا hidden-section history، لا كل widgets. بعد tap المزيد 40 ثم retry آمن؛ header count = visibleVisitCount الكامل مع loaded count منفصل، مفاتيح r/p بنفس ID لا تتصادم. بناء القائمة كسول فعلاً (builder/slivers) لا shrinkWrap يبني الجميع داخل ScrollView غير محدود.
- [ ] **2. RED runtime:** سجل شبكة معلق وscroll/النقر/الرجوع وautoPrint وdesktop `DetailHost`؛ أول إطار محلي يظهر. summary error تعرض «غير متاح» لا أصفار مال، more error لا يمحو الزيارات؛ انقسام late history يعيد scope الصحيح لا يمزج المريضين. زر المزيد معلّم وقابل للكيبورد وغير قابل لطلب مكرر أثناء التحميل.
- [ ] **3. Run RED:** `flutter test test/phase3_patient_profile_widget_test.dart --reporter expanded`.
- [ ] **4. GREEN:** أزل مسار `_recordsRaw/_prosRaw/_debtsRaw/profileAggTables/allEntries` الكامل من build/init/header. احتفظ بالمساعدات القديمة التي تحتاجها اختبارات المرجع أو القراءات الصريحة؛ لا حذف متهور. ضع lazy visit list بحدود scroll صحيحة، زر «تحميل المزيد» وحالة المصدر قرب الملخص فقط؛ لا redesign. لا يسبق summary-first تحميل تفاصيل عامة للتحقق من الهوية؛ الحل من read scope الكامل.
- [ ] **5. Verify:** اختبارات الشريحة و`flutter test test/m262_boot_and_profile_scans_test.dart test/m470_patient_profile_scoped_test.dart test/m151_home_desktop_test.dart --reporter expanded`. إذا حارس بنيوي قديم يفترض اسم helper، بدّل الحارس فقط لاختبار سلوكي أقوى يثبت bounded read والتكافؤ، مع سبب ومراجعة؛ لا تحذف assertion الكلفة لتجاوز الفشل.
- [ ] **6. Review/commit:** check ثم `git commit -m "perf: render patient profiles with bounded visit pages"`.

### الشريحة 8: التحقق الشامل وأدلة القبول المحلي

**Files:** create `docs/PHASE3_PATIENTS_VISITS_RESULTS_AR.md`؛ update هذا plan checkboxes والتصميم بحالة مثبتة فقط؛ الأدلة الجديدة تحت المسار المحدد. لا تعديل نتائج/أدلة المرحلة 2.

**Interfaces:** لا API جديد؛ consumes كل ما سبق ويصدر تقرير القبول والحدود وcommit hashes والأوامر والمراجعات.

- [ ] **1. RED/GREEN cross-slice:** أضف إلى اختبارات الشرائح فشل تكاملي يكشف أي bypass عند حصر المداخل النهائي: نتائج بحث/scan/rename/desktop/finance، pending writes وقت projection، وصلاحية تُسحب أثناء more/print. شاهد فشله ثم أصلح مالكه بأقل تغيير، وأعد حزمة شريحته؛ لا شريحة «اختبارات أخيرة» تكتشف وحدها أصل الدلالة المالية.
- [x] **2. Focused:** PowerShell: `$phase3 = @(Get-ChildItem test -Filter 'phase3_*_test.dart' | ForEach-Object FullName)` ثم `flutter test @phase3 --reporter expanded`؛ بعدها regression المسمى في الشرائح، واختبارات m472 scoped/thin الحالية المحصورة من filesystem. احفظ العدد/التخطي/المدة/exit code لكل أمر.
- [x] **3. Analysis/full:** `flutter analyze --fatal-infos --fatal-warnings` ثم `flutter test --reporter expanded` في جولتين مسجلتين؛ المطلوب تحليل نظيف ولا فشل جديد. تحقق من الفشل التاريخي فعلياً وموقعه لا تنسب أي فشل جديد إليه. لا استعمال نتائج 428/4618 التاريخية كأرقام المرحلة 3، ولا ادعاء أن الحزمة كلها خضراء إن بقي الحارس التاريخي.
- [ ] **4. Cost/runtime:** أعد probe الشريحة 1 ونفس widgets fixtures مع الجديد؛ حفظ before/after rows/bytes/full-decode/SQL p50/p95 وأول عرض والذاكرة الممكنة. Flutter task ليست browser task؛ اختبارات widget/SQLCipher أولاً. قياس Profile/Release على Windows/Android فعليين إن توفرا بإذن؛ إن لم يتوفرا اكتب «لم يُقَس على جهاز فعلي» ولا نسب سرعة إنتاج. دوّن كلفة SQL الداخلية والتفاصيل المقصورة ذات النطاق الكبير منفصلة، لا تقصر القياس على widget count.
- [ ] **5. Whole-change review:** مراجع مستقل يقرأ التصميم والخطة وdiff منذ `cfa7675` والأدلة ومخرجات الاختبارات؛ verify المال/الهوية/الأمان/المداخل/التكلفة والتكامل، أصلح الملاحظات وأعد المتأثر. لا يبدأ عامل أو نشر قبل اعتماد أسلوب التنفيذ. لا claims قبول إنتاجي أو اكتمال archive.
- [ ] **6. Document/commit:** تقرير دقيق لما تغير وما لم يتغير، كلفة ونتائج فعلية، حدود server-only registry والـ2000، handoff/مخاطر/نقاط إعادة النظر. `git diff --check`، stage المستندات المحددة فقط، `git commit -m "docs: record local phase three verification and limits"`، ثم status وبصمات Windows وindex فارغ. لا push.

## حماية مساحة العمل والتحقق قبل كل commit

قبل التنفيذ احتفظ بـ`git status --short` و`git diff --name-only` وبصمات الملفات، وتأكد أن worktree الحالي هو نفسه المعزول لا تنشئ واحداً جديداً أو تنقل العمل دون حاجة. لا تمسح `.superpowers` أو بيانات التجربة السابقة.

```powershell
git diff --cached --check
git diff --cached --name-only
git diff --cached -i -G'password|secret|api_key|token' --name-only
Get-FileHash -Algorithm SHA256 windows/flutter/generated_plugin_registrant.cc, windows/flutter/generated_plugin_registrant.h, windows/flutter/generated_plugins.cmake
```

مخرج فحص السرية أسماء فقط للمراجعة وليس إثباتاً آلياً؛ راجع staged diff نفسه. يجب ألا يوجد Windows ضمن staged. البصمات:

- cc: `CB00B3312C42D912F2AE20D6222715AC6120DEABBD896BE14EFE281405240373`.
- h: `DBC11635D7B1BA1887ADF40DF5B83D634E9C3AB0BEE34510C71528BB4D73602A`.
- cmake: `EAC535070A0B4082E27CAC9A77673B8067453235942BB01F49C7BF67954C6E6A`.

أي تغير جديد في المحمي يوقف العمل للفحص، لا استعادة قسرية ولا إضافته للcommit.

## نتيجة المراجعة الذاتية للخطة

- تغطية التصميم: §§4.1–4.3 ← 1/2/4؛ §5 ← 3/5؛ §6 ← 4/6/7؛ §7 ← 5/6؛ §8 ← كل شريحة ثم 8؛ §9 ← بوابة 1 والمراجعات وحدود Git. لا مطلب متروك إلى «لاحقاً» بلا مالك.
- العقود: DTOs محايدة؛ `PatientAgg/TreatmentCardRec/MoneyTables` تبقى في feature adapters/reads؛ scope/revision واحد للملخص والصفحات، ولا installment يعتمد على items وحدها.
- تفاصيل التنفيذ المتروكة عمداً: CTE/UDF/fold extraction والفهارس المثبتة؛ لا تغيير للقيود أو المال بوصفه تفصيلاً.
- تفصيل الفتح الخادمي يزيل افتراضاً غير صحيح: غياب registry قد يحتاج انتظار بحث **registry فقط**؛ ضمان الفتح دون شبكة خاص بملف له هوية محلية موثوقة، لا فتح ملف غير موجود. إذا استلزم المنتج fallback إلى history أو API exact-registry جديد فتوقف لقرار منفصل؛ لا توسع الخادم تلقائياً.
- الحالة عند كتابة الخطة: كانت مكتوبة ومراجعة ذاتياً فقط ولم تكن اختبارات/تحليل/كلفة المرحلة 3 قد شُغلت. هذه ملاحظة تاريخية؛ حالة التنفيذ الجزئي/المحجوب الحالية في أعلى المستند وتقرير النتائج، ولا تُعد البنود غير المعلّمة إنكاراً لوجود التنفيذ الجزئي.
