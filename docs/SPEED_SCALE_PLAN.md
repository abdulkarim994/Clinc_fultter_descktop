# خطة سلامة السرعة والتوسع — `feat/speed-scale`

> **نوع الوثيقة:** فحص وخطة إصلاح فقط — لا تتضمن أي تعديل تنفيذي.
>
> **لقطة الفحص:** `feat/speed-scale` عند `a5645bc5414a516dffccc3b0a39c40ce8d6fbcfe`، مقابل `main` عند `0200b9294030bb4f741a27249317f18beadbe860`.
>
> **أولوية القرار:** سلامة المال ← منع الفقد/الانهيار ← الأداء وقابلية التوسع ← التحسين البصري.

---

## 0. نطاق الفحص والحقائق التي يجب تثبيتها قبل أي تنفيذ

### 0.1 الفرع ونقطة المقارنة

- الفرع المطلوب موجود، وهو **14 التزاماً أمام `main` ولا يتخلف عنه**. الفرق التراكمي: **217 ملفاً، 36,536 إضافة، 1,271 حذفاً** (`git log main..HEAD` و`git diff main...HEAD --stat`).
- التغييرات التراكمية واسعة وليست «تحسين سرعة» فقط: تشمل العزل متعدد العيادات، المزامنة، البحث، نافذة التخزين المحلي، تقارير المال، R2، اختبارات ومهاجرات خادم.
- لم يُنفذ في هذا الفحص أي بناء أو اختبار Runtime؛ بيئة الفحص الحالية لا تحتوي Flutter/Dart SDK. لذلك كل حكم أدناه هو **حكم كود ومخطط**، وأي رقم أداء غير موثق بنتيجة محفوظة يعامل كهدف أو تعليق في الكود، لا كقياس أعيد إثباته الآن.

### 0.2 تعارض التقنية في وصف المهمة

الفرع المحدد ليس مشروع Vue/Capacitor. هو مشروع **Flutter/Dart** صريح:

- اسم المشروع `dental_clinic_flutter` واعتماد Flutter/Riverpod/SQLite موجود في `pubspec.yaml:1-2,30-43`.
- بيانات Flutter تسجل منصتي Android وWindows في `.metadata:1-23`.
- Android يستخدم Flutter Gradle Plugin في `android/app/build.gradle.kts:9-18`.
- Windows ينشئ `flutter::DartProject` في `windows/runner/main.cpp:1-25`.
- لا توجد في الشجرة `package.json` أو `capacitor.config.*` أو ملفات `*.vue`.

بعض التعليقات تقول إن الشيفرة نُقلت من Vue وإن قاعدة البيانات متوافقة مع النسخة القديمة (`lib/data/db/schema_sql.dart:1-10`)، كما أن معرّف Android بقي معرّف تطبيق Capacitor القديم لأغراض الترقية (`android/app/build.gradle.kts:25-30`). لكن **الكود الذي سيُعدّل في هذا الفرع Flutter**؛ لذلك لا يمكن تطبيق «مكوّن Vue بـCSS فقط» داخل هذا الفرع. يعرض §5 مواصفة Flutter القابلة للتنفيذ، ثم مواصفة Vue/CSS **مشروطة** إذا كان مصدر Vue موجوداً في فرع أو مستودع آخر.

### 0.3 تعارض حالة مهاجرات الخادم

لا يمكن اعتبار رسالة الالتزام دليلاً على نشر SQL:

- `0110_search_patients_v2.sql` يقول صراحة «مسودة، لم تُطبق» (`supabase/migrations/0110_search_patients_v2.sql:1-3`).
- `0120` و`0122` للعزل موسومان «مسودة غير مطبقة» (`supabase/migrations/0120_isolation_membership.sql:1-12`، `supabase/migrations/0122_isolation_rls.sql:1-18`).
- `0125` و`0126` و`0127` موسومة «ملف فقط/غير مطبقة» (`supabase/migrations/0125_sync_scale_indexes_v2.sql:1-13`، `supabase/migrations/0126_sync_read_rpcs_v2.sql:1-13`، `supabase/migrations/0127_bootstrap_window.sql:1-7`).
- `0128` و`0130` و`0132` تقول الشيء نفسه (`supabase/migrations/0128_money_month_snapshots.sql:1-8`، `supabase/migrations/0130_bootstrap_registry_scoped.sql:1-12`، `supabase/migrations/0132_money_month_compute.sql:1-6`).

وفي المقابل تزعم رسائل بعض الالتزامات أن أجزاءً منها طُبقت على `Dentaldk`. النتيجة الصحيحة: **حالة النشر الفعلية مجهولة من المستودع وحده**، ويجب جرد `pg_proc` و`pg_indexes` و`supabase_migrations.schema_migrations` في بيئة staging/production قراءةً فقط قبل التنفيذ.

---

## 1. الخلاصة التنفيذية

### الحكم

الفرع يحتوي أساساً تقنياً أفضل بكثير من `main` للتوسع: FTS5 محلي، `pg_trgm` مقترح، keyset في عدة طبقات، قراءات مالية مقصورة، لقطات شهرية، سحب بدفعات مع علامة استئناف، ونافذة محلية. لكنه **غير جاهز بعد لهدف ملايين السجلات مع ضمان «لا يضيع قرش»** للأسباب التالية:

1. المال ما زال مخزناً بصيغة `REAL`/decimal وتوجد كتابات لا تمر عبر `quantize`.
2. توجد عمليات مالية مركبة غير ذرية، أهمها استبدال السجل وحذف السجل المتعاقب.
3. مسار السحب يستطيع تخطي صف تعذر دمجه ثم تقديم المؤشر بعده؛ الصف غير المتغير قد لا يصل مرة أخرى.
4. التقارير الأسرع لا تزال تقرأ صفوف الشهر الخام، وحساب الخادم المعفى من الخام موسوم غير منفذ ومطفأ افتراضياً لأنه استغرق نحو 21 ثانية/شهر حسب تعليق الكود.
5. قائمة المرضى في الواجهة تستخدم prefix متزايداً بـoffset لا cursor حقيقياً، وتبقي الصفحات والكاش بلا إخلاء محدود.
6. SQLite متزامنة على isolate الواجهة، فتظل مليونية البيانات قادرة على تجميد الرسم حتى لو ظهر Skeleton.
7. مسار `?v=thumb` في العميل لا يقابله تنفيذ مصغرة في Worker؛ العامل يعيد الأصل نفسه، كما أن كتابة المصغرات تتجاوز سقف الذاكرة المعلن.

### حالة المحاور

| المحور | الموجود المتحقق | الفجوة عن هدف الملايين | الجاهزية |
|---|---|---|---|
| المرضى | جدول `patient_activity` وفهرس مرتب وkeyset في المستودع (`lib/data/db/patient_activity_sql.dart:73-89`، `lib/data/repositories/patients_repository.dart:986-1031`) | الواجهة لا تمرر cursor، وتجمع كل الصفحات وتبقيها (`lib/features/desktop/screens/records_desktop.dart:220-245,310-324`) | جزئي |
| البحث المحلي | FTS5 prefix + trigram مع triggers (`lib/data/db/schema_sql.dart:505-565`) | مسارات قصيرة/هاتف تمسح، وتطبيع المحلي والخادم غير موحد (`lib/data/repositories/patients_repository.dart:238-315`، `lib/core/search/normalize.dart:23-25`) | جيد كأساس |
| البحث السحابي | RPC بصفوف نحيفة وcursor `(bucket,sort_key,id)` (`supabase/migrations/0110_search_patients_v2.sql:101-223`) | ملفه يقول غير مطبق؛ الدلاء 0–2 قد تجمع عدداً ضخماً قبل `LIMIT`، وتصفية العيادة بعد الصفحة في العميل | جزئي/غير مثبت نشره |
| الأرباح | قراءة شهر/مدى بدل التاريخ كله افتراضياً (`lib/features/finance/money_tables.dart:295-399`) + لقطات قديمة (`lib/features/finance/money_snapshots.dart:1-41`) | الشهر الحديث ما زال صفوفاً خاماً إلى Dart؛ حساب الخادم غير منفذ ومطفأ (`lib/features/finance/money_snapshot_sync.dart:457-472`) | غير كافٍ |
| سلامة المال | حسابات كثيرة تحول إلى قروش، ومعاملات لبعض الحفظ/الأقساط (`lib/core/money.dart:30-61`، `lib/features/records/record_saver.dart:438-450`) | التخزين `REAL`، كتابات double غير مضبوطة، وعمليات مركبة غير ذرية | **غير مقبول قبل الإصلاح** |
| المزامنة | 200 عملية/512KB، op id، HLC، cursor واستئناف (`lib/data/sync/push.dart:26-32,76-115`، `lib/data/sync/pull.dart:1-9,216-297`) | مسح/فرز كل dirty، تخطي صف merge فاشل، RPC v2 غير مثبت نشره | جزئي |
| R2 | ضغط الصورة في isolate ومصغرة محلية (`lib/features/xrays/xray_store.dart:249-311`) | Worker لا يخدم thumb منفصلاً، gallery غير افتراضي، cache غير محدود فعلياً | غير كافٍ |
| الأجهزة الضعيفة | بعض `ListView.builder` و`RepaintBoundary` وعزل ضغط الصور | DB والحسابات على UI isolate؛ الإقلاع قبل `runApp`؛ مؤقتات الخلفية | غير كافٍ |

---

## 2. تاريخ الفرع وتقييم الالتزامات الفعلي

> «الملفات» أدناه تسرد الملفات/المجموعات المحورية الفعلية؛ عدد الملفات هو ناتج `git diff-tree`. لم يُستنتج الغرض من العنوان وحده، بل من patch والكود النهائي.

| الالتزام | الملفات الفعلية المحورية | ما فعله فعلياً | هل يخدم الملايين؟ |
|---|---|---|---|
| `dbf99df` (35 ملفاً) | `lib/data/search/patient_search_session.dart`، `lib/core/search/normalize.dart`، `lib/data/sync/{range_fetch,money_coverage,account_epoch}.dart`، `lib/data/cloud/{supabase_range_fetch,debts_cloud_transport}.dart`، repositories والشاشات المكتبية | أنشأ جلسة بحث موحد 20 نتيجة مع debounce/token/cursor (`lib/data/search/patient_search_session.dart:3-23,89-125,269-335`)، جلب نطاق keyset (`lib/data/sync/range_fetch.dart:12-21,74-115`)، قراءات مصروفات/مواعيد مقيدة وبوابات خروج حساب | **نعم، جزئي:** أساس صحيح لكن بعض المسارات ما زالت غير موصولة أو محدودة السقف |
| `f37a610` (27 ملفاً) | `lib/features/patients/unified_search_section.dart`، `lib/features/expenses/expense_paged_list.dart`، `lib/features/finance/{money_tables,scoped_money_reads,...}.dart`، `lib/features/labs/labs_scoped.dart` | وصل واجهات البحث والمصروفات والمال/المختبرات إلى القراءات المقيدة؛ قائمة المصروفات keyset `(date,_mod,id)` (`lib/features/expenses/expense_paged_list.dart:1-10,101-139`) | **نعم:** يقلل القراءة الخام؛ لا يحل أرباح DB-only أو ذاكرة المرضى |
| `65c77bd` (31 ملفاً) | `supabase/migrations/0110..0115`، `tool/perf/*`، اختبارات `p1..p9` | أضاف SQL البحث/النطاق/الفهارس، مولد staging وbench، واختبارات تكافؤ | **نعم كخطة وقياس، لا كحالة نشر:** الملفات نفسها تقول غير مطبقة (`supabase/migrations/0110_search_patients_v2.sql:1-3`، `supabase/migrations/0114_scale_indexes.sql:1-6`) |
| `1e8ab04` (28 ملفاً) | `supabase/migrations/0120..0124`، `clinic-accounts` Edge Function، membership/RLS/transport/UI | أضاف نموذج tenant/member وعزل صفوف/عيادات ودوال مزامنة (`supabase/migrations/0120_isolation_membership.sql:39-68,82-149`، `supabase/migrations/0122_isolation_rls.sql:59-106`) | **ليس تحسين سرعة مباشراً**؛ ضروري لصحة SaaS متعدد العيادات، ويزيد تعقيد/كلفة الاستعلامات ويحتاج EXPLAIN |
| `dd054e6` (9 ملفات) | `lib/features/patients/shared_patient_readonly.dart`، `lib/features/staff/staff_clinics.dart`، profile/staff/0120/tests | فرض قراءة فقط للمريض التابع لعيادة أخرى، وربط الموظف بعياداته (`lib/features/patients/shared_patient_readonly.dart:1-39`، `lib/features/staff/staff_clinics.dart:1-54`) | **لا مباشرةً**؛ صحة وعزل، مع أثر ترشيح يجب قياسه |
| `ef26449` (ملف واحد) | `supabase/migrations/0124_isolation_other_functions.sql` | علق سطر `create function` كان خارج تعليق في كتلة توثيق rollback | **لا**؛ إصلاح syntax فقط. دليل نهائي: `supabase/migrations/0124_isolation_other_functions.sql:480-484` |
| `e13f30a` (ملف واحد) | `supabase/worker/dental-xray-worker.js` | نقل نطاق R2 من user إلى tenant، وأضاف فحص membership/cache وحارس `X-Tenant-Id` (`supabase/worker/dental-xray-worker.js:257-301`) | **جزئي:** عزل وأمن؛ cache مصادقة محدود، لكنه لا يضيف thumbnail/virtualization |
| `76994eb` (56 ملفاً) | `lib/data/db/patient_activity_sql.dart`، `lib/data/sync/local_window.dart`، `lib/features/finance/money_snapshots.dart`، `lib/data/sync/window_bootstrap.dart`، data pulses، شاشات المرضى/المال | أكبر دفعة توسع محلية: فهرس نشاط المرضى (`lib/data/db/patient_activity_sql.dart:1-18,73-89`)، نافذة 6 أشهر (`lib/data/sync/local_window.dart:1-20`)، لقطات مالية (`lib/features/finance/money_snapshots.dart:1-41`)، قراءات مقيدة، صفحات UI، تسليم الخيط | **نعم بقوة، لكن عالي المخاطر:** بعض العمل متزامن على UI وبعض البدائل تغيّر تخزين التاريخ محلياً |
| `25b6364` (44 ملفاً) | `supabase/migrations/0125..0127` + rollbacks، `test/perf/scale_bench.dart` واختبارات S1–S6 | أضاف فهارس/RPC v2/bootstrap وصفحات/اختبارات مليونية | **نعم كتصميم**؛ المهاجرات موسومة غير مطبقة، والـbench الجديد غير موصول بحاجز CI (`test/perf/scale_bench.dart:1-6` مقابل workflow الذي يشغل ملفاً آخر في `.github/workflows/scale-benchmark.yml:60-65`) |
| `41ae4cb` (3 ملفات) | `lib/data/sync/local_window.dart`، `supabase/migrations/0125c_sync_scale_indexes_partitions_tx.sql`، اختبار | جعل إخلاء ما قبل 6 أشهر مفعلاً عند غياب المفتاح (`lib/data/sync/local_window.dart:39-46`) وأضاف بناء فهارس partitions داخل معاملة (`supabase/migrations/0125c_sync_scale_indexes_partitions_tx.sql:1-29`) | **نعم للحجم المحلي، لكن خطر:** قرار حذف فعلي default-on قبل إثبات استرجاع كل الأحجام |
| `e031831` (32 ملفاً) | `lib/features/finance/money_snapshot_sync.dart`، `supabase/migrations/0128/0129`، bootstrap/banner، profits، tests | أضاف رفع/تنزيل ملخصات المال وfingerprints (`lib/features/finance/money_snapshot_sync.dart:1-5,20-77`) وتمهيداً مرحلياً | **نعم:** يقلل raw history؛ ليس summary authoritative ولا DB-only للشهر الحديث |
| `476f053` (24 ملفاً) | `supabase/migrations/0130..0132`، `lib/data/sync/fake_money_compute.dart`، scoped registry/precheck/tests | قصر سجل المرضى في bootstrap، أضاف بصمات أسرع وحساب شهر على الخادم مع بوابة تكافؤ | **هدفه صحيح لكن غير جاهز:** `0130` يقول لم يُجرّب (`supabase/migrations/0130_bootstrap_registry_scoped.sql:1-12`)، و`0132` لم يُنفذ على PostgreSQL (`supabase/migrations/0132_money_month_compute.sql:1-6`) |
| `a2a693f` (3 ملفات) | `lib/features/finance/money_snapshot_sync.dart` واختباران | شفاء علامات coverage بالعد الفعلي، chunk fingerprints=6، وأطفأ حساب الخادم افتراضياً بعد 21 ثانية/شهر (`lib/features/finance/money_snapshot_sync.dart:97-125,465-472`) | **نعم للسلامة، لا يحقق هدف الأداء**؛ يعترف بعنق الزجاجة |
| `a5645bc` (3 ملفات) | `lib/data/sync/window_bootstrap.dart`، `lib/features/shell/bootstrap_banner.dart`، اختبار | فصل core عن المواعيد/الديون الخلفية، وحافظ على كتابة cursor بعد الجميع (`lib/data/sync/window_bootstrap.dart:139-208`) | **نعم:** يحسن أول استخدام؛ بقيت كل صفحة merge على UI isolate |

### 2.1 قائمة الملفات الكاملة حسب الالتزام

هذه القائمة من `git diff-tree --name-status -r`، وتكمل عمود الملفات المحورية في الجدول:

<details><summary><code>dbf99df</code> — 35 ملفاً</summary>

```text
M lib/app/providers.dart
A lib/core/finance/cash_payment.dart
A lib/core/search/normalize.dart
A lib/core/utils/week_start.dart
A lib/data/cloud/debts_cloud_fake.dart
A lib/data/cloud/debts_cloud_transport.dart
A lib/data/cloud/supabase_range_fetch.dart
M lib/data/cloud/supabase_transport.dart
M lib/data/db/migrations.dart
M lib/data/repositories/expenses_repository.dart
M lib/data/repositories/patients_repository.dart
A lib/data/search/patient_search_session.dart
A lib/data/sync/account_epoch.dart
M lib/data/sync/context.dart
M lib/data/sync/fake_server.dart
A lib/data/sync/money_coverage.dart
M lib/data/sync/pull.dart
M lib/data/sync/push.dart
A lib/data/sync/range_fetch.dart
M lib/data/sync/space_maintenance.dart
M lib/data/sync/tier_lifecycle.dart
M lib/data/sync/transport.dart
M lib/features/appointments/appointments_logic.dart
A lib/features/appointments/appointments_range.dart
M lib/features/appointments/appointments_tab.dart
M lib/features/archive/month_stats.dart
A lib/features/auth/account_cleaner.dart
M lib/features/auth/onboarding_service.dart
M lib/features/desktop/screens/appointments_desktop.dart
M lib/features/desktop/screens/appointments_week_view.dart
M lib/features/desktop/screens/debts_desktop.dart
M lib/features/desktop/screens/expenses_desktop.dart
M lib/features/desktop/screens/finance_desktop.dart
M lib/features/desktop/screens/labs_desktop.dart
M lib/features/desktop/screens/records_desktop.dart
```
</details>

<details><summary><code>f37a610</code> — 27 ملفاً</summary>

```text
M lib/features/desktop/screens/treasury_desktop.dart
M lib/features/expenses/expense_list_section.dart
A lib/features/expenses/expense_paged_list.dart
M lib/features/expenses/expenses_report.dart
M lib/features/expenses/expenses_screen.dart
M lib/features/finance/analyses_filter.dart
A lib/features/finance/debts_cloud_search.dart
A lib/features/finance/debts_cloud_search_panel.dart
M lib/features/finance/debts_section.dart
M lib/features/finance/finance_screen.dart
A lib/features/finance/money_coverage_banner.dart
A lib/features/finance/money_coverage_registry.dart
M lib/features/finance/money_tables.dart
M lib/features/finance/profits_logic.dart
M lib/features/finance/scoped_money_reads.dart
M lib/features/finance/statement_logic.dart
M lib/features/finance/treasury_logic.dart
M lib/features/finance/treasury_tables.dart
A lib/features/labs/labs_filter_bar.dart
A lib/features/labs/labs_scoped.dart
M lib/features/labs/labs_tab.dart
A lib/features/patients/orphan_groups.dart
M lib/features/patients/patients_tab.dart
A lib/features/patients/unified_search_section.dart
M lib/features/records/home_logic.dart
M lib/features/settings/settings_screen.dart
M lib/features/settings/space_maintenance_card.dart
```
</details>

<details><summary><code>65c77bd</code> — 31 ملفاً</summary>

```text
A supabase/migrations/0110_search_patients_v2.sql
A supabase/migrations/0111_restore_contains_search_and_harden.sql
A supabase/migrations/0112_search_debts.sql
A supabase/migrations/0113_fetch_entity_range.sql
A supabase/migrations/0114_scale_indexes.sql
A supabase/migrations/0115_fetch_entity_month_range.sql
M test/desktop_appointments_week_test.dart
M test/finance/m293_audit_fixes_test.dart
A test/finance/p5_cash_unification_test.dart
A test/finance/p5_home_ledger_cash_test.dart
A test/finance/p5_money_coverage_test.dart
M test/m169_week_rules_test.dart
M test/m171_book_from_record_test.dart
M test/m211_sync_gate_logout_test.dart
M test/m33_ownership_heal_test.dart
M test/m472_p2_space_maintenance_test.dart
M test/m472_tier_lifecycle_test.dart
A test/p1_search_normalize_parity_test.dart
A test/p1_unified_search_session_test.dart
A test/p2_logout_safety_test.dart
A test/p4_debts_cloud_search_test.dart
A test/p4_orphan_debt_cards_test.dart
A test/p6_appointments_week_test.dart
A test/p7_local_window_eviction_test.dart
A test/p8_expenses_paging_test.dart
A test/p8_labs_scoped_test.dart
A test/p9_scale_indexes_migrations_test.dart
A tool/perf/bench_queries.sql
A tool/perf/optional_0114b_patients_nname_c.sql
A tool/perf/optional_0116_patients_name_trgm_user.sql
A tool/perf/seed_synthetic.sql
```
</details>

<details><summary><code>1e8ab04</code> — 28 ملفاً</summary>

```text
M lib/app/providers.dart
A lib/data/cloud/clinic_accounts_client.dart
A lib/data/cloud/membership_transport.dart
M lib/data/cloud/r2_client.dart
M lib/data/cloud/supabase_transport.dart
M lib/data/sync/engine.dart
M lib/data/sync/fake_server.dart
M lib/data/sync/push.dart
A lib/features/auth/membership_lock.dart
M lib/features/auth/post_login_gate.dart
M lib/features/finance/debts_section.dart
A lib/features/settings/clinic_accounts_section.dart
M lib/features/settings/settings_screen.dart
A supabase/functions/clinic-accounts/README.md
A supabase/functions/clinic-accounts/index.ts
A supabase/migrations/0120_isolation_membership.sql
A supabase/migrations/0121_isolation_clinic_index.sql
A supabase/migrations/0122_isolation_rls.sql
A supabase/migrations/0123_isolation_sync_functions.sql
A supabase/migrations/0124_isolation_other_functions.sql
A supabase/rollback/0122_previous_policies.sql
A supabase/rollback/0123_0124_previous_definitions.sql
A test/p10_push_rejections_test.dart
A test/p10c_engine_revoked_test.dart
A test/p10c_membership_controller_test.dart
A test/p10c_membership_model_test.dart
A test/p10c_membership_widgets_test.dart
A tests/sql/isolation_staging_test.sql
```
</details>

<details><summary><code>dd054e6</code> — 9 ملفات</summary>

```text
M lib/app/providers.dart
M lib/features/patients/patient_profile_screen.dart
A lib/features/patients/shared_patient_readonly.dart
A lib/features/staff/staff_clinics.dart
M lib/features/staff/staff_users_screen.dart
M supabase/migrations/0120_isolation_membership.sql
A test/p10d_shared_patient_readonly_test.dart
A test/p10d_staff_clinics_test.dart
M tests/sql/isolation_staging_test.sql
```
</details>

<details><summary><code>ef26449</code> و<code>e13f30a</code></summary>

```text
M supabase/migrations/0124_isolation_other_functions.sql  # ef26449
M supabase/worker/dental-xray-worker.js                   # e13f30a
```
</details>

<details><summary><code>76994eb</code> — 56 ملفاً</summary>

```text
A lib/app/data_pulses.dart
M lib/app/data_revision.dart
M lib/app/providers.dart
M lib/data/cloud/supabase_range_fetch.dart
M lib/data/cloud/supabase_transport.dart
M lib/data/db/bootstrap.dart
M lib/data/db/migrations.dart
A lib/data/db/patient_activity_sql.dart
M lib/data/db/schema_sql.dart
M lib/data/repositories/appointments_repository.dart
M lib/data/repositories/patients_repository.dart
M lib/data/search/patient_search_session.dart
M lib/data/sync/context.dart
M lib/data/sync/engine.dart
M lib/data/sync/fake_server.dart
M lib/data/sync/feature_flags.dart
A lib/data/sync/local_window.dart
M lib/data/sync/money_coverage.dart
M lib/data/sync/pull.dart
M lib/data/sync/space_maintenance.dart
M lib/data/sync/transport.dart
A lib/data/sync/window_bootstrap.dart
M lib/features/appointments/appointments_tab.dart
M lib/features/appointments/appointments_table.dart
M lib/features/archive/archive_screen.dart
M lib/features/auth/membership_lock.dart
M lib/features/desktop/screens/appointments_desktop.dart
M lib/features/desktop/screens/appointments_week_view.dart
M lib/features/desktop/screens/debts_desktop.dart
M lib/features/desktop/screens/profits_desktop.dart
M lib/features/desktop/screens/records_desktop.dart
M lib/features/finance/debts_section.dart
M lib/features/finance/money_coverage_banner.dart
A lib/features/finance/money_snapshot_serving.dart
A lib/features/finance/money_snapshots.dart
M lib/features/finance/money_tables.dart
M lib/features/finance/profits_section.dart
M lib/features/finance/profits_tables.dart
M lib/features/finance/scoped_money_reads.dart
M lib/features/finance/statement_section.dart
M lib/features/finance/treasury_tables.dart
M lib/features/labs/labs_logic.dart
M lib/features/labs/labs_scoped.dart
M lib/features/patients/file_code_duplicates.dart
M lib/features/patients/file_code_field.dart
M lib/features/patients/open_patient_profile.dart
M lib/features/patients/patient_identity_guard.dart
M lib/features/patients/patient_merge.dart
M lib/features/patients/patient_merge_ui.dart
A lib/features/patients/patient_scope_rows.dart
M lib/features/patients/patients_logic.dart
M lib/features/patients/patients_tab.dart
M lib/features/patients/profile_actions.dart
M lib/features/settings/clinic_accounts_section.dart
M lib/main.dart
```
</details>

<details><summary><code>25b6364</code> — 44 ملفاً</summary>

```text
A supabase/migrations/0125_sync_scale_indexes_v2.sql
A supabase/migrations/0125b_sync_scale_indexes_partitions.sql
A supabase/migrations/0126_sync_read_rpcs_v2.sql
A supabase/migrations/0127_bootstrap_window.sql
A supabase/rollback/0125_sync_scale_indexes_v2.sql
A supabase/rollback/0126_sync_read_rpcs_v2.sql
A supabase/rollback/0127_bootstrap_window.sql
A test/a1_appts_bounded_reads_test.dart
A test/b1_search_top_parity_test.dart
A test/finance/e2_debts_statement_test.dart
A test/finance/f2_year_serving_test.dart
M test/finance/m311_debts_only_test.dart
M test/finance/m470_finance_scoped_test.dart
A test/finance/money_snapshot_support.dart
A test/finance/money_snapshots_parity_test.dart
M test/finance/p5_cash_unification_test.dart
M test/finance/p5_money_coverage_test.dart
A test/finance/s4_money_snapshots_test.dart
A test/fx1_safety_test.dart
A test/fx2_fixes_test.dart
A test/g3_targeted_pulses_test.dart
M test/m17_sync_projection_test.dart
M test/m18_vue_wire_parity_test.dart
M test/m220_perf_scans_and_feature_cache_test.dart
M test/m230_both_platforms_test.dart
M test/m231_remaining_screens_test.dart
M test/m263_clinic_rows_memo_test.dart
M test/m378_upload_dedup_test.dart
M test/m470_clinic_cards_scoped_test.dart
M test/m472_tier_lifecycle_test.dart
M test/m475_server_search_test.dart
M test/m476_dark_screens_test.dart
M test/m72_wire_traffic_test.dart
M test/p1_search_normalize_parity_test.dart
M test/p4_orphan_debt_cards_test.dart
M test/p8_expenses_paging_test.dart
A test/perf/g3_isolate_probe.dart
M test/perf/m300_hot_scan_ratchet_test.dart
M test/perf/m472_full_scan_file_guard_test.dart
A test/perf/scale_bench.dart
A test/s1_sql_guard_test.dart
A test/s1_transport_v2_test.dart
A test/s5_local_window_test.dart
A test/s6_window_bootstrap_test.dart
```
</details>

<details><summary><code>41ae4cb</code> — 3 ملفات</summary>

```text
M lib/data/sync/local_window.dart
A supabase/migrations/0125c_sync_scale_indexes_partitions_tx.sql
M test/s5_local_window_test.dart
```
</details>

<details><summary><code>e031831</code> — 32 ملفاً</summary>

```text
M lib/app/providers.dart
M lib/data/cloud/supabase_transport.dart
M lib/data/db/schema_sql.dart
M lib/data/sync/engine.dart
M lib/data/sync/fake_server.dart
M lib/data/sync/transport.dart
M lib/data/sync/window_bootstrap.dart
M lib/features/auth/post_login_gate.dart
M lib/features/desktop/desktop_shell.dart
M lib/features/desktop/screens/profits_desktop.dart
M lib/features/finance/money_coverage_banner.dart
M lib/features/finance/money_snapshot_serving.dart
A lib/features/finance/money_snapshot_sync.dart
M lib/features/finance/money_snapshots.dart
M lib/features/finance/profits_section.dart
M lib/features/finance/profits_tables.dart
M lib/features/finance/scoped_money_reads.dart
M lib/features/finance/statement_section.dart
M lib/features/shell/app_shell.dart
A lib/features/shell/bootstrap_banner.dart
A supabase/migrations/0128_money_month_snapshots.sql
A supabase/migrations/0129_money_month_fp_hash.sql
A supabase/rollback/0128_money_month_snapshots.sql
A supabase/rollback/0129_money_month_fp_hash.sql
M test/m220_perf_scans_and_feature_cache_test.dart
M test/m32_account_switch_gate_test.dart
A test/r1_money_snapshot_sql_guard_test.dart
A test/r2_snapshot_sync_test.dart
A test/r3_compare_statement_test.dart
A test/r4_bootstrap_stages_test.dart
A test/s1_upload_safety_test.dart
A test/s2_fp_hash_guard_test.dart
```
</details>

<details><summary><code>476f053</code> — 24 ملفاً</summary>

```text
M lib/data/cloud/supabase_transport.dart
M lib/data/repositories/patients_repository.dart
A lib/data/sync/fake_money_compute.dart
M lib/data/sync/fake_server.dart
M lib/data/sync/local_window.dart
M lib/data/sync/money_coverage.dart
M lib/data/sync/transport.dart
M lib/data/sync/window_bootstrap.dart
M lib/features/finance/money_snapshot_serving.dart
M lib/features/finance/money_snapshot_sync.dart
M lib/features/finance/money_snapshots.dart
A lib/features/patients/server_patient_precheck.dart
A supabase/migrations/0130_bootstrap_registry_scoped.sql
A supabase/migrations/0131_money_fp_speed.sql
A supabase/migrations/0132_money_month_compute.sql
A supabase/rollback/0130_bootstrap_registry_scoped.sql
A supabase/rollback/0131_money_fp_speed.sql
A supabase/rollback/0132_money_month_compute.sql
A test/finance/t4_server_calc_parity_test.dart
M test/r4_bootstrap_stages_test.dart
M test/s6_window_bootstrap_test.dart
A test/t1_upload_ondemand_test.dart
A test/t2_lazy_registry_test.dart
A test/t3_fp_speed_guard_test.dart
```
</details>

<details><summary><code>a2a693f</code> و<code>a5645bc</code></summary>

```text
M lib/features/finance/money_snapshot_sync.dart       # a2a693f
M test/finance/t4_server_calc_parity_test.dart        # a2a693f
M test/t1_upload_ondemand_test.dart                   # a2a693f
M lib/data/sync/window_bootstrap.dart                 # a5645bc
M lib/features/shell/bootstrap_banner.dart            # a5645bc
M test/r4_bootstrap_stages_test.dart                  # a5645bc
```
</details>

### نتيجة التاريخ

الفرع ليس «خطة نظرية» فقط؛ يحتوي تطبيقات محلية كثيرة. لكنه يمزج ثلاث حالات في مجلد migrations: **مسودات، ملفات يزعم commit أنها مطبقة، وبدائل متعددة لنفس الترتيب**. أول عمل تنفيذي يجب أن يكون Manifest نشر محايداً للكود؛ وإلا قد نبني العميل على RPC/index غير موجود.

---

## 3. المشاكل المرتبة حسب الخطورة

## P0 — سلامة المال والبيانات

### P0-1 — وحدة التخزين المالية ليست أصغر وحدة صحيحة

**الدليل:**

- `records.amount` وحقول الدين و`prosthetics.amount` و`expenses.amount` و`employees.base_salary` كلها `REAL` (`lib/data/db/schema_sql.dart:84-106,183-203,309-340`).
- `core/money.dart` يحسب بالقروش، لكنه يصرح بأن التخزين والإرسال يبقيان decimal للتوافق (`lib/core/money.dart:18-25,33-50`).
- حفظ سجل جديد يمر عبر `quantize` ومعاملة (`lib/features/records/record_saver.dart:438-450`)، لكن هذا ليس حاجز كتابة مركزياً.
- إضافة/تعديل مصروف يقرأ `double.tryParse` ويكتب `amt` مباشرة (`lib/features/expenses/expense_list_section.dart:193-224`).
- سحب راتب يفعل الشيء نفسه (`lib/features/expenses/salaries_section.dart:1048-1085`).
- تعديل إجمالي دين وحصص تركيبة يحسب بـdouble بلا `quantize` (`lib/features/finance/debt_actions.dart:319-365`).
- تعديل مبلغ من ملف المريض يكتب `newAmount` وحصصاً مضروبة مباشرة (`lib/features/patients/profile_actions.dart:30-97`).
- إعادة اشتقاق الدين تجمع الأقساط بـ`fold<double>` وتستعمل عتبة `0.01` (`lib/data/sync/merge/recompute.dart:55-78`).
- بعض إجماليات SQL ما زالت `SUM(REAL)` وتعود `double` (`lib/data/repositories/expenses_repository.dart:62-77,143-169`).

**الأثر:** لا يوجد برهان بنيوي يمنع كسراً دون القرش من دخول المخزن/السلك. تحويل النتائج إلى قروش لاحقاً يخفي الغبار في التقرير، لكنه لا يمنع اختلاف أجهزة/SQL أو rounding عند تعديل دين.

**القرار المطلوب:** اعتماد `BIGINT/INTEGER minor units` كحقيقة مالية جديدة، مع dual-write/versioning للتوافق؛ التفاصيل في §6.

### P0-2 — عمليات مالية مركبة خارج معاملة واحدة

**الدليل:**

- الحفظ الجديد ذرّي فعلاً (`lib/features/records/record_saver.dart:446-450`) والأقساط ذرية (`lib/features/finance/debt_actions.dart:186-192,281-292`).
- لكن `deleteEntryCascade` ينفذ عدة شواهد وتعديلات متتابعة بلا `db.transaction` داخل الدالة (`lib/features/patients/profile_actions.dart:110-245`). منادوه ينادونه مباشرة بلا غلاف، مثل `lib/features/patients/patient_profile_screen.dart:5106-5127` و`lib/features/records/daily_income_screen.dart:935-954`.
- وضع تعديل السجل ينشئ البديل داخل معاملة `saveNewRecord` ثم يحذف الأصل خارجها؛ التعليق يقبل صراحة احتمال نسخة مكررة (`lib/features/records/add_record_screen.dart:1278-1303`). النسخة المكررة قد تضاعف تقريراً مالياً حتى حذفها يدوياً.
- `editDebt` مغلف، لكن المبالغ داخله غير مضبوطة كما في P0-1 (`lib/features/finance/debt_actions.dart:319-381`).

**الإصلاح المقترح:** غلاف `FinancialUnitOfWork` واحد لكل فعل مستخدم، ولف «إنشاء البديل + حذف القديم + audit» في المعاملة الخارجية نفسها؛ المعاملات المتداخلة مدعومة بـSAVEPOINT (`lib/data/db/local_db.dart:123-161`). لا حدث audit ناجح قبل COMMIT.

### P0-3 — صف فاشل في pull يمكن أن يُتخطى دائماً

**الدليل:**

- `mergePage` يحاول معاملة الصفحة؛ عند فشلها يعيد الدمج صفاً صفاً، يسجل الصف الفاشل ثم يكمل (`lib/data/sync/pull.dart:108-155`).
- بعد ذلك `pullOnce` لا يعرف أي صف فشل؛ يقدم موضع الصفحة إلى **آخر صف مستلم** ويحفظ resume (`lib/data/sync/pull.dart:277-297`)، ثم قد يقدم cursor إلى `safe` (`lib/data/sync/pull.dart:300-326`).

**الأثر:** صف خادم لم يتغير بعد ذلك لن يعود في نافذة pull التالية، رغم أن التعليق يقول إنه سيعاد بعد الإصلاح. لصف مالي، هذا نقص محلي دائم وتباين في التقارير.

**الإصلاح المقترح:** لا تقدم page cursor إذا فشل أي صف. بدلاً من ذلك: خزّن payload الفاشل في `sync_dead_letter` ذرّياً، وأعده قبل الصفحة التالية، أو اجعل RPC يقبل exclude مع التزام dead-letter محلي. معيار القبول: صفر cursor advance عبر صف غير durable محلياً.

### P0-4 — التقارير لا تزال تقرأ raw rows، ومسار DB-only غير جاهز

**الدليل:**

- الوضع الافتراضي يحصر الشهر/المدى بدل كل التاريخ (`lib/features/finance/money_tables.dart:317-399`)؛ إذن وصف «كل السجلات دائماً» لم يعد صحيحاً للفرع الافتراضي.
- لكنه لا يجمع في DB: `ProfitsSection` يستلم قوائم records/prosthetics/debts ويحسب في Dart (`lib/features/finance/profits_section.dart:200-247`).
- السنوي يخدم القديم من snapshots، لكن إن كانت ناقصة يعود إلى مدى السنتين الخام (`lib/features/finance/profits_section.dart:165-198`).
- خدمة اللقطات تبني شهرين تزامنياً في `Timer.zero` على isolate الواجهة (`lib/features/finance/money_snapshot_serving.dart:59-108`).
- SQL `compute_money_month` نفسه يقول إنه لم يُنفذ على PostgreSQL (`supabase/migrations/0132_money_month_compute.sql:1-6`)، والاختبار يصرح أنه يختبر Fake لا نص SQL (`test/finance/t4_server_calc_parity_test.dart:1-5`).
- الميزة مطفأة افتراضياً بسبب ~21 ثانية/شهر (`lib/features/finance/money_snapshot_sync.dart:465-472`).

**الإصلاح المقترح:** summary authoritative بالقروش، يتحدث من dirty-month queue، والواجهة لا تستلم raw rows إطلاقاً. انظر §5.3 و§6.4.

### P0-5 — لا توجد مصالحة مالية شاملة محلي↔سحابي

**الموجود:** اختبارات اللقطات تقارن حقولاً شهرية بالقروش (`test/finance/money_snapshots_parity_test.dart:36-75`) وبوابة حساب الخادم تقارن حتى ثلاثة أشهر مؤهلة (`lib/features/finance/money_snapshot_sync.dart:604-721`).

**الفجوات:**

- اختبار السنوي يسمح صراحة بفارق قرش في `yearTotals` الكلاسيكي (`test/finance/money_snapshots_parity_test.dart:127-142`). هذا يخالف معيار المهمة النهائي حتى لو كان موثقاً.
- الاختبار الخادمي لا ينفذ SQL الحقيقي (`test/finance/t4_server_calc_parity_test.dart:1-5`).
- fingerprint الحالي يثبت count/max txid وروابط دين، لا مساواة مجموع كل posting بالقروش مع summary لكل عيادة/طريقة دفع.
- لا job دوري ينتج ledger reconciliation report ولا سجل فروق قابل للإصلاح.

**الإصلاح المقترح:** جدول نتائج `money_reconciliation_runs`، وبصمة مكونة من `(count,sum_minor,xor/hash ids+amounts,max_txid)` لكل tenant/month/source، ومقارنة local raw ↔ local summary ↔ server raw ↔ server summary. أي فرق يجعل summary غير صالح ولا يختفي خلف fallback.

### P0-6 — مسار صفحة المرضى يمكن أن يبني هوية/ديناً ناقصاً

مسار الصفحة يجلب صفوف الأسماء مباشرة، بينما `scopedRowsForNames` يوثق ضرورة إغلاق روابط `debtId/recordId/prostheticId/analysisOf` حتى الثبات (`lib/features/patients/scoped_list_rows.dart:12-24,127-215`). مسار الصفحة الافتراضي لا يستخدم الإغلاق. هذا قد ينتج بطاقة هوية منقسمة أو شارة دين خاطئة. المال لا يُكتب هنا، لكن عرض «المتبقي/الدين» يمكن أن يكون كاذباً؛ لذلك يصنف P0-عرض مالي.

---

## P1 — فقد/انهيار/اكتمال بيانات

### P1-1 — قائمة المرضى ليست keyset في الواجهة

- keyset الصحيح موجود في `_activityNames` على `(act DESC,name ASC)` (`lib/data/repositories/patients_repository.dart:986-1031`).
- واجهة المكتب تزيد `_pageOffset` وتراقب كل offsets من صفر إليه (`lib/features/desktop/screens/records_desktop.dart:220-245,310-324`). التطبيق الفعلي للصفحة يطلب prefix أكبر ثم يتجاوز ما قبله؛ كلفة التمرير التراكمية تتجه إلى O(pages²).
- مزودات الصفحة/البحث family ليست كلها `autoDispose`، وتبقى الصفحات المراقبة مجمعة؛ لا LRU أو حد بايتات.

### P1-2 — نبضة أول مزامنة قد تضيع

بعد نجاح `runWindowBootstrap` يجمع المحرك `merged += fb`، ثم يستبدله بـ`merged = pl.merged` بعد pull العادي (`lib/data/sync/engine.dart:323-353`). الإشعار لا ينطلق إلا إذا كانت القيمة النهائية >0 (`lib/data/sync/engine.dart:431-450`). إذا دمج bootstrap بيانات وpull صفراً، يمكن أن تبقى مزودات الشاشة على قيمة قديمة حتى نبضة لاحقة.

### P1-3 — cursor المرضى العام لا يعالج `last_visit IS NULL`

`patients.last_visit` nullable (`lib/data/db/schema_sql.dart:20-35`). `BaseRepository.getPage` لا يضيف predicate إذا كانت `cursor.value == null` (`lib/data/repositories/base_repository.dart:988-999`)؛ لذلك صفحة تنتهي بقيمة null لا تتقدم. المسار الحالي للعيادات لا يستعمله، لكن أي توصيل مباشر لـ`getPatientsPage` سيكرر الصفحة.

### P1-4 — جلب الأشهر القديم ذو سقف لا يمكن استئنافه

`fetchEntityMonth` يعيد حتى 5000 بلا cursor ويبتلع الخطأ إلى قائمة فارغة (`lib/data/cloud/supabase_transport.dart:267-285`). `restoreAllEvicted` يرفض تعليم الشهر مكتملًا إذا بلغ السقف، وهذا آمن من الكذب لكنه يعني أن شهر >5000 صف **لن يكتمل أبداً** عبر هذا العقد (`lib/data/sync/space_maintenance.dart:483-519`). يجب توحيد كل الجلب التاريخي على RPC v2 keyset مع `has_more/next`.

### P1-5 — حالة نشر SQL مجهولة

العميل يملك fallback v2→legacy (`lib/data/cloud/supabase_transport.dart:224-227`)، لكن bootstrap/search/summary لا يمكن اعتبارها متاحة دون جرد الخادم. لا يجوز تفعيل إخلاء محلي أو تخطي full history اعتماداً على دالة «قد تكون موجودة».

### P1-6 — الإخلاء المحلي default-on قبل إثبات الاسترجاع المليوني

`localWindow` غائب يعني تشغيل (`lib/data/sync/local_window.dart:39-46`). الإخلاء نفسه حذر وذرّي على مستوى الشهر (`lib/data/sync/local_window.dart:502-587`)، لكنه:

- يمسح جدول الديون كله لبناء مجموعة الحماية لكل شهر (`lib/data/sync/local_window.dart:356-390`).
- يملك fallback `data LIKE '%id%'` لكل صف محتمل (`lib/data/sync/local_window.dart:489-499`).
- يعتمد على قنوات استرجاع ذات حالات نشر/سقوف غير محسومة.

حتى إغلاق هذه الفجوات، يجب أن يكون rollout الإخلاء server-controlled cohort لا default عالمي.

### P1-7 — R2 لا يقدم مصغرة حقيقية

- العميل يطلب `?v=thumb` (`lib/data/cloud/r2_client.dart:229-245`).
- Worker يتجاهل query ويعيد نفس object (`supabase/worker/dental-xray-worker.js:304-316`).
- المسترجع يحفظ ما عاد كـthumb (`lib/features/xrays/xray_pipeline.dart:439-454`). على جهاز جديد قد تُخزن/تفك الصورة الكاملة كمصغرة.
- `writeThumbBytes` يكتب في map مباشرة ويتجاوز cap=120 (`lib/features/xrays/xray_store.dart:378-403`).

---

## P2 — البطء واستهلاك الموارد

### P2-1 — SQLite والحسابات على UI isolate

`LocalDb.query/execute` متزامنان (`lib/data/db/local_db.dart:198-215`). صفحة المرضى والأرباح تبني بياناتها داخل providers/build. يوجد probe يثبت إمكان فتح SQLCipher من isolate ثان مع WAL (`test/perf/g3_isolate_probe.dart:16-30,49-59`) لكنه غير موصول إنتاجياً.

### P2-2 — push يجمع كل dirty قبل إرسال 200 فقط

`pushOnce` يمر على كل `syncEntities` ويجمع كل dirty، ثم يفرزها كلها، ثم يقطع إلى 200/512KB (`lib/data/sync/push.dart:199-243`). `getDirtyRows` يعيد List كاملة، وعداد الحالة يعيد المسح نفسه (`lib/data/sync/db_sync.dart:73-95`، `push.dart:386-396`). عند backlog مليون، الذاكرة والفرز ينموان مع المليون لا مع batch.

### P2-3 — البحث المحلي جيد جزئياً لا موحداً

**الموجود:**

- تطبيع همزات/تاء/تشكيل (`lib/core/utils/ar_normalize.dart:17-72`).
- FTS5 unicode prefix وtrigram contains مع triggers (`lib/data/db/schema_sql.dart:505-565`).
- `searchNameHits` يرتب exact→prefix→contains ويطبق `LIMIT` (`lib/data/repositories/patients_repository.dart:238-274`).
- debounce 300ms وإسقاط الردود القديمة موجودان (`lib/data/search/patient_search_session.dart:187-215,269-335`).

**الفجوات:**

- الاستعلام أقل من 3 أحرف يستخدم `instr` على FTS ويستطيع المسح (`lib/data/repositories/patients_repository.dart:242-264`).
- بحث الهاتف المحلي يبني تعابير `replace/instr` غير مفهرسة (`lib/data/repositories/patients_repository.dart:300-315`).
- المطبع المحلي والخادمي مختلفان عمداً في trim/tatweel (`lib/core/search/normalize.dart:23-25`).
- إلغاء HTTP منطقي فقط؛ الطلب الجاري لا يُلغى.
- الحدود المحلية 15/25/40 غير موحدة، والخادم 20.

### P2-4 — الإقلاع قبل أول Frame

`main` ينتظر version، hardware id، support dir، تجهيز/ترحيل DB، ثم cloud overrides قبل `runApp` (`lib/main.dart:80-178`). Skeleton داخل Flutter لا يستطيع الظهور في هذه الفترة.

### P2-5 — الصور والقوائم

ضغط الأشعة معزول جيداً (`lib/features/xrays/xray_store.dart:249-311`)، لكن معرض ملف المريض يبني كل الصور ولا يملك concurrency cap، والمصغرات لا تمرر `cacheWidth/cacheHeight`. يجب أن يكون grid sliver افتراضياً مع semaphore وتحكم بايتات.

### P2-6 — حجم الحزمة غير مقاس

الحزمة الفعلية غير موجودة في اللقطة ولا يوجد budget release حاجب. المشروع يعلن شجرة اعتماد كبيرة، ولا يوجد `minifyEnabled/shrinkResources` صريح في release (`android/app/build.gradle.kts:127-158`). لا يجوز حذف dependency بالبحث النصي فقط؛ يلزم baseline APK ثم قياس tree-shaking وnative symbols.

---

## 4. التصميم الهدف

## 4.1 تحميل المرضى: keyset + virtualization + cache محدود

### حجم الصفحة بحسب الشاشة

اقتراح موحد:

```text
visibleRows = ceil(viewportHeight / rowExtent)
pageSize    = clamp(visibleRows * 2, 20, 60)
prefetchAt  = max(6 rows, 0.75 viewport)
```

- سطح المكتب يملك row extent=88 مثبتاً (`lib/features/desktop/screens/records_desktop.dart:88-92`).
- الهاتف يجب توحيد ارتفاع البطاقة أو استعمال prototype extent؛ لا cursor يعتمد على عدد pixels.
- الصفحة تعيد `limit+1` لمعرفة `hasNext` بلا `COUNT`. العدد الكلي ليس شرطاً للتمرير؛ يعرض فقط إذا كان query count مستقلاً ورخيصاً.

### cursor

عيادة واحدة:

```sql
SELECT name, act
FROM patient_activity pa
WHERE pa.clinic = :clinic
  AND <eligible>
  AND (:after_act IS NULL
       OR pa.act < :after_act
       OR (pa.act = :after_act AND pa.name > :after_name))
ORDER BY pa.act DESC, pa.name ASC
LIMIT :page_plus_one;
```

كل العيادات:

```sql
WITH ranked AS (
  SELECT name, MAX(act) AS act
  FROM patient_activity
  WHERE clinic IN (...)
  GROUP BY name
)
SELECT name, act
FROM ranked
WHERE (:after_act IS NULL
       OR act < :after_act
       OR (act = :after_act AND name > :after_name))
ORDER BY act DESC, name ASC
LIMIT :page_plus_one;
```

تُعاد `(name,act)` معاً؛ ممنوع N+1 عبر `clinicActivityKeyOf` لكل اسم.

### بناء البطاقة

- استبدال القراءات المباشرة بـ`scopedRowsForNames` لإغلاق روابط الهوية.
- إصلاح التطابق إلى `TRIM(json_extract(...name...))` أو عمود canonical name؛ جدول النشاط يخزن الاسم مشذباً (`lib/data/db/patient_activity_sql.dart:34-43`) بينما بعض جلب الصفوف يقارن الخام.
- إزالة التكرار بالـpatient identity/id لا `(normalizedName,clinic)` كي لا يختفي سميّ آخر.

### virtualization والكاش

- `AsyncNotifierProvider.autoDispose.family` واحد لكل feed scope، لا provider لكل offset.
- حد افتراضي **5 صفحات / 100 اسم** حول viewport؛ حد ثانٍ بالبايت للبطاقات المحملة.
- عند الإخلاء يحتفظ cursor/anchor فقط، وتُحمّل الصفحة السابقة بـreverse keyset.
- المكتب يعوض scroll بـ`removedRows × 88`; الهاتف يحفظ `ValueKey(patientId)` ومرساة العنصر.
- تغيير tenant/clinic/sort/filter/revision يرفع `generation`; أي نتيجة أقدم تُسقط.
- الفرز المالي (الإجمالي/الدين) لا يدعي keyset قبل وجود summary/index له؛ إما يعطل التمرير لذلك الفرز أو يبني projection مفهرساً.

## 4.2 البحث: local FTS5 + remote pg_trgm دون مسح شامل

### المحلي

1. إبقاء مسارين واضحين:
   - `patients_fts_v2` بـunicode61 للـexact/prefix/token prefix.
   - `patients_tri_v2` للcontains بطول ≥3.
2. `name_norm_v2` واحد يطوي: أ/إ/آ/ٱ، ة، ى/ئ، ؤ، التشكيل، التطويل، والمسافات وفق عقد محدد واحد.
3. `phone_norm` و`file_code_norm` أعمدة مشتقة/مصانة بمشغلات وفهارس؛ لا `replace(...)` لكل صف وقت البحث.
4. استعلام حرف/حرفين: exact/prefix فقط وبحد 21، لا contains شامل.
5. كل مسار يعيد 21 فقط، والواجهة تعرض 20.

### Supabase

- لا تعدل جسم `norm_name` المرتبط بفهرس قائم؛ أنشئ `norm_name_v2` وفهارس v2 ثم بدّل RPC، لأن الملف نفسه يحذر من فساد الفهرس عند تغيير IMMUTABLE (`supabase/migrations/0110_search_patients_v2.sql:30-36`).
- فصل الدلاء إلى فروع `UNION ALL`:
  1. exact عبر btree `(tenant,norm,id)`.
  2. prefix عبر range بترتيب `C`.
  3. contains/fuzzy عبر GIN `pg_trgm`.
- cursor يبقى `(bucket,sort_key,id)`، مع `clinic_id` parameter اختياري يطبق **قبل LIMIT**.
- بناء فهارس partitions `CONCURRENTLY`؛ لا استخدام `0125c` عند ملايين الصفوف لأنه غير متزامن (`0125c:1-3`).

### الواجهة/الشبكة

- local result فوراً إذا كان query صالحاً وبحد 20.
- remote يبدأ بعد 300ms، لكن Skeleton بعد بدء HTTP +180ms، لا أثناء debounce.
- إضافة cancel handle فعلي إلى transport؛ token الحالي يبقى حارساً ثانياً.
- حد إجمالي ظاهر 20 لكل صفحة، لا 15/25/40 بحسب المسار.

## 4.3 الأرباح الشهرية والسنوية: لا raw rows إلى الواجهة

### النموذج الآمن

بدلاً من تحديث الإجمالي بإضافات/طرحات حساسة لكل مسار كتابة، استخدم:

1. **Canonical postings/minor columns** كمصدر حقيقة.
2. جدول `money_dirty_months(tenant,month,reason,max_revision)`؛ كل تغيير مالي يعلّم الأشهر المتأثرة داخل نفس المعاملة.
3. Worker محلي طويل العمر يعيد حساب الشهر بالكامل في SQL من minor units، ويكتب summary في معاملة واحدة ثم يشطب dirty.
4. خادم يفعل الشيء نفسه أو يحسب RPC سريعاً من typed projection.
5. الواجهة تقرأ summary فقط:
   - monthly: صف `*` + صفوف العيادات.
   - yearly: `SUM` لـ12 summary row.
   - chart: نفس الـ12 row، لا حساب ثالث.
6. summary يحمل `source_count`, `source_sum_minor`, `source_hash`, `built_through_txid`, `calc_version`, `stale`.
7. إذا كان stale: لا يعرض الرقم كنهائي؛ يعرض القيمة السابقة بعلامة «جارٍ التحديث» أو placeholder حتى refresh.

هذا يعيد استخدام فكرة `money_snapshots` الحالية، لكنه يحولها من cache قديم فقط إلى read model موثق ومصالح.

## 4.4 سلامة المال

### وحدة واحدة

- العملة الافتراضية تحتاج قراراً؛ إن كانت LYD دائماً وبمنزلتين: `minor_per_unit=100`.
- كل amount/rate split يدخل `MoneyMinor(int)`؛ النسبة تمثل basis points أو rational integer، لا `double pct`.
- JSON القديم يبقى decimal خلال فترة التوافق، مع `*_minor` و`money_schema_version:2`.

### الذرية

- كل فعل domain له transaction واحدة: visit+debt+installment+audit، edit replace، cascade delete، forgive، cancel installment، expense+audit.
- لا network داخل transaction.
- outbox rows تكتب داخل transaction نفسها، ثم push يقرأ outbox.

### idempotency

- `op_id = tenant:entity:id:hlc` موجود (`lib/data/sync/push.dart:76-115`) و`applied_ops` scoped tenant (`supabase/migrations/0123_isolation_sync_functions.sql:591-625`).
- المطلوب إضافة `business_event_id` ثابت للأحداث المالية، لا الاعتماد على row id وحده، مع unique constraint محلي/سحابي.
- retry لن ينشئ posting ثانياً؛ edit/cancel ينشئ reversal مرتبطاً بالأصل، لا تعديل history بلا أثر.

### التعارض

- الدمج الحقلي/HLC موجود (`lib/data/sync/merge/field_merge.dart:158-183`) وقائمة أقساط الدين تدمج بالمعرف مع tombstones (`lib/data/sync/merge/descriptors.dart:136-152`).
- الحقول المالية مختومة ضمن `_fmeta` (`lib/data/sync/merge/row_fmeta.dart:38-53`).
- لكن صفوف legacy بلا `_fmeta` تسلك row-LWW (`lib/data/sync/merge/row_fmeta.dart:29-33`). قبل اعتبارها آمنة، يلزم backfill/version أو تحويل المال إلى immutable postings حيث لا يدمج amount نفسه.

### المصالحة

لكل tenant/month/currency:

```text
raw_postings_sum_minor
= summary.revenue_minor
raw_expense_sum_minor
= summary.expense_minor
debt.total_minor
= debt.paid_minor + debt.remaining_minor
doctor_minor + clinic_minor + lab_minor
= collected_prosthetic_minor
annual_minor
= Σ monthly_minor exactly
```

أي فرق ≠0 قرش يفشل الاختبار والنشر، لا «≤1 قرش».

## 4.5 المزامنة عند الملايين

### نقاط جيدة يجب الحفاظ عليها

- single-flight/backoff/timeout (`lib/data/sync/engine.dart:1-14,32-43`).
- push batch count+bytes (`lib/data/sync/push.dart:26-32,225-243`).
- ack مشروط بـHLC وعدم مسح dirty عند `applied:false` (`lib/data/sync/push.dart:286-323`).
- pull keyset وsafe watermark وعلامة resume durable (`lib/data/sync/pull.dart:1-9,216-297`).

### التغييرات المطلوبة

1. outbox مفهرس `(_dirty,_mod,id)` أو جدول `sync_outbox`; SQL يجلب أول 201 فقط. ممنوع تحميل كل dirty للعد/الفرز.
2. `COUNT(*)` مفهرس للحالة، وجدول quarantine/dead-letter صفّي؛ لا JSON map قد يكبر بلا حد.
3. merge worker على isolate DB ثان؛ page size adaptive 100–500 للأجهزة الضعيفة.
4. dead-letter durable قبل cursor كما في P0-3.
5. كل historical RPC يعيد `{rows,has_more,next,snapshot}`؛ لا API limit-only.
6. bootstrap manifest يخزن phase+cursor+high_water بعد كل صفحة، لا loop في ذاكرة جلسة فقط.
7. قياس lag بالصفوف/txid والوقت، مع تحذير إذا لا يتقدم cursor خلال N دورات.
8. الإخلاء المحلي لا يعمل إلا إذا `restore_capability_version >= required` ومصالحة الشهر خضراء.

## 4.6 R2 والصور

- رفع objectين حتميين: `key/full.jpg` و`key/thumb.jpg` (أو `key` و`key.thumb`).
- Worker يخدم thumb فعلياً، يضع `Content-Length`, `ETag`, `Cache-Control private, immutable`، ويدعم conditional GET.
- thumbnail 256–320px، WebP/JPEG مناسب، لا تنزيل الأصل لبلاطة.
- semaphore=4، cancellation عند خروج العنصر من viewport، retry exponential.
- `SliverGrid`/`GridView.builder` في ملف المريض بدلاً من `Wrap` كامل.
- LRU بحدين: compressed ≤16MiB، decoded ≤32MiB؛ كل write تمر عبر دالة cap واحدة.
- `cacheWidth/cacheHeight = logical × DPR`.
- العارض يحتفظ بالصورة الحالية والمجاورتين، ولا يعيد قراءة SQLCipher مع كل slider frame.

---

## 5. حالات التحميل وSkeleton

## 5.1 جدول الشاشات

| الشاشة | تحتاج Skeleton؟ | السبب المتحقق | الشكل المقترح |
|---|---|---|---|
| قائمة المرضى — أول صفحة | نعم **بعد** جعل القراءة async/off-main | لا loading state حالياً؛ الحساب متزامن | 6–8 صفوف بنفس ارتفاع البطاقة، avatar + سطرين + مبلغ |
| قائمة المرضى — الصفحة التالية | نعم | الدائرة الحالية مرتبطة بـ`hasMore` لا I/O فعلي | 2–3 صفوف ذيل ثابتة؛ لا استبدال الصفوف القديمة |
| اقتراحات البحث | نعم للخادم فقط | session تميز loading/results/error (`lib/data/search/patient_search_session.dart:169-183`) | 3 صفوف قصيرة تحت الحقل بعد بدء الطلب |
| الاقتراحات المحلية | لا | متزامنة وفورية | اعرض النتائج مباشرة |
| الأرباح الشهرية | نعم بعد تحويلها summary async | الحساب الحالي داخل build/raw month | بطاقات الأرقام + صفوف الجدول بأبعاد نهائية |
| الأرباح السنوية | نعم | summary/network قد يكون pending | مؤشرات + 12 صفاً + مساحة chart ثابتة؛ لا رسم pending كصفر |
| صور R2 في ملف المريض | نعم | حالياً spinner لكل بلاطة | مربع بنفس aspect ratio؛ fade للصورة عند decode |
| أول فتح بعد الدخول | لا تستبدل progress الحقيقي؛ نعم Boot shell ثابت | `BootSpinner` يعطي مرحلة/نسبة حقيقية؛ قبل `runApp` لا UI | shell ثابت ثم progress الحقيقي؛ native splash قبل Flutter |
| حفظ/حذف/رفع | **لا** | إجراء سريع يحتاج progress سياقي ومنع تكرار | إبقاء المحتوى وزر disabled/progress صغير |
| بيانات SQLite الجاهزة <180ms | **لا** | منع الوميض | المحتوى مباشرة |

## 5.2 مواصفة Flutter الفعلية

```dart
enum SkeletonLayout {
  patientsInitial,
  patientsAppend,
  serverSuggestions,
  profitsMonthly,
  profitsYearly,
  r2Image,
  appBoot,
}

DentshineSkeleton(
  layout: SkeletonLayout.patientsInitial,
  loading: true,
  delay: const Duration(milliseconds: 180),
  maxAnimatedItems: 8,
  constraints: fixedConstraints,
  child: realContent,
)
```

قواعد التنفيذ:

- لا حزمة shimmer.
- `FadeTransition`/`SlideTransition` فقط؛ لا blur/shadow/gradient متحرك ولا تغيير حجم.
- Controller واحد للمجموعة داخل `RepaintBoundary`، والصفوف بعد الثامن ثابتة.
- `MediaQuery.disableAnimationsOf`/`accessibleNavigationOf` ⇒ لون ثابت.
- `TickerMode(false)` ووقف controller في `paused/inactive/hidden/detached`.
- أبعاد نهائية ثابتة؛ الاستبدال داخل `Stack` ثابت، لا `AnimatedSize`.
- ألوان من `ColorScheme` ودعم `AlignmentDirectional`/RTL.
- تأخير 180ms يبدأ عند I/O الحقيقي؛ ليس عند debounce.

## 5.3 مواصفة Vue/CSS المشروطة

هذه ليست قابلة للإضافة إلى الفرع الحالي، لكنها تلبي العقد إذا زُوّد مصدر Vue الصحيح.

**Props:** `variant`, `count`, `width`, `height`, `radius`, `animated`, `delayMs=180`, `ariaLabel`; ويقص `count` المتحرك CSS إلى 8 عبر `:nth-child(-n+8)`.

```css
.sk {
  --sk-base: #e8ebef;
  --sk-hi: rgba(255,255,255,.48);
  position: relative;
  overflow: hidden;
  inline-size: var(--sk-w);
  block-size: var(--sk-h);
  border-radius: var(--sk-r, 10px);
  background: var(--sk-base);
  opacity: 0;
  animation: sk-reveal 1ms linear 180ms both;
}

.sk::after {
  content: "";
  position: absolute;
  inset: 0;
  background: linear-gradient(90deg, transparent, var(--sk-hi), transparent);
  transform: translate3d(-110%, 0, 0);
  opacity: .55;
}

.sk-list > .sk:nth-child(-n + 8)::after {
  animation: sk-sweep 1.35s ease-in-out 180ms infinite;
}

.sk-list > .sk:nth-child(n + 9)::after { content: none; }

[dir="rtl"] .sk::after { transform: translate3d(110%, 0, 0); }
[dir="rtl"] .sk-list > .sk:nth-child(-n + 8)::after {
  animation-name: sk-sweep-rtl;
}

@keyframes sk-reveal { to { opacity: 1; } }
@keyframes sk-sweep {
  0%   { transform: translate3d(-110%,0,0); opacity: .30; }
  55%  { opacity: .60; }
  100% { transform: translate3d(110%,0,0); opacity: .30; }
}
@keyframes sk-sweep-rtl {
  0%   { transform: translate3d(110%,0,0); opacity: .30; }
  55%  { opacity: .60; }
  100% { transform: translate3d(-110%,0,0); opacity: .30; }
}

@media (prefers-color-scheme: dark) {
  .sk { --sk-base: #252a31; --sk-hi: rgba(255,255,255,.10); }
}
@media (prefers-reduced-motion: reduce) {
  .sk, .sk::after { animation: none !important; opacity: 1; }
  .sk::after { content: none; }
}
.app-hidden .sk::after { animation-play-state: paused !important; }
```

ملاحظتان إلزاميتان:

1. `animation-delay:180ms` يضمن أن إزالة العنصر قبل المهلة تمنع الوميض بلا Timer JavaScript.
2. CSS وحده لا يستطيع اختيار `document.hidden`. الضمان الصريح للإيقاف يحتاج class `.app-hidden` من lifecycle event واحد (ليس timer)، أو قبول throttling الخاص بالـWebView. هذا سؤال قرار لا يجوز إخفاؤه.

**معيار Skeleton:** CPU إضافي ≤5% من نواة واحدة على الجهاز الضعيف، ≤8 عناصر متحركة، صفر frame >50ms بسبب الحركة، وفرق layout قبل/بعد =0 logical px.

---

## 6. مهاجرات قاعدة البيانات المقترحة والتوافق

> الصياغات التالية تصميم مقترح وليست أوامر مطبقة.

## 6.1 SQLite — الإصدار A: أعمدة minor مزدوجة

```sql
ALTER TABLE records ADD COLUMN amount_minor INTEGER;
ALTER TABLE expenses ADD COLUMN amount_minor INTEGER;
ALTER TABLE employees ADD COLUMN base_salary_minor INTEGER;
ALTER TABLE debts ADD COLUMN total_minor INTEGER;
ALTER TABLE debts ADD COLUMN paid_minor INTEGER;
ALTER TABLE debts ADD COLUMN remaining_minor INTEGER;
ALTER TABLE prosthetics ADD COLUMN total_minor INTEGER;
ALTER TABLE prosthetics ADD COLUMN lab_minor INTEGER;
ALTER TABLE prosthetics ADD COLUMN doctor_minor INTEGER;
ALTER TABLE prosthetics ADD COLUMN clinic_minor INTEGER;
```

- التطبيق ينفذ ADD فقط بعد `PRAGMA table_info` لأن SQLite لا يملك `ADD COLUMN IF NOT EXISTS` في كل النسخ المستهدفة.
- backfill دفعات 2,000 صف مع checkpoint في `migration_progress`:

```sql
UPDATE records
SET amount_minor = CAST(ROUND(COALESCE(amount,0) * 100) AS INTEGER)
WHERE rowid > :after AND rowid <= :end AND amount_minor IS NULL;
```

- حقول JSON للتركيبات/الديون تُقرأ بحارس `json_valid`.
- بعد dual-write، trigger verification يرفض في debug/staging أي اختلاف بين decimal وminor؛ production يسجل ويعزل الصف ولا يصححه صامتاً.

**التوافق:** العميل القديم يقرأ decimal كما كان. العميل الجديد يقرأ minor إن وجد وإلا يحول legacy. لا DROP قبل وصول adoption إلى 100% + مدة retention متفق عليها.

**التراجع:** feature flag يعود للقراءة decimal؛ الأعمدة الإضافية تبقى ولا تُحذف داخل SQLite.

## 6.2 SQLite — فهارس المرضى والصفحات

```sql
CREATE INDEX IF NOT EXISTS idx_patients_live_visit_id
ON patients(COALESCE(last_visit,'' ) DESC, id DESC)
WHERE _deleted = 0;

CREATE INDEX IF NOT EXISTS idx_sync_dirty_records
ON records(_dirty, _mod, id);
-- نظائر لكل sync entity.
```

cursor يستعمل `COALESCE(last_visit,'')` حرفياً كي يطابق الفهرس ويعالج null.

## 6.3 SQLite — search v2

إنشاء جداول جديدة لا تعديل القديمة in-place:

```sql
CREATE VIRTUAL TABLE patients_fts_v2 USING fts5(
  pid UNINDEXED, norm, tokenize='unicode61 remove_diacritics 2'
);
CREATE VIRTUAL TABLE patients_tri_v2 USING fts5(
  pid UNINDEXED, norm, tokenize='trigram'
);
```

- triggers v2 متوازية.
- backfill chunks مع progress.
- parity count/hash قبل تبديل القراءة.
- rollback عبر flag إلى v1؛ إسقاط v2 لاحقاً فقط.

## 6.4 SQLite — summary وdirty months

```sql
CREATE TABLE money_dirty_months (
  owner_uid TEXT NOT NULL,
  month TEXT NOT NULL,
  reason TEXT,
  max_revision INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY(owner_uid, month)
) WITHOUT ROWID;

CREATE TABLE money_month_summary_v2 (
  owner_uid TEXT NOT NULL,
  clinic_key TEXT NOT NULL,
  month TEXT NOT NULL,
  currency TEXT NOT NULL,
  calc_version INTEGER NOT NULL,
  fields_minor TEXT NOT NULL,
  source_count INTEGER NOT NULL,
  source_sum_minor INTEGER NOT NULL,
  source_hash TEXT NOT NULL,
  built_through_revision INTEGER NOT NULL,
  stale INTEGER NOT NULL DEFAULT 1,
  PRIMARY KEY(owner_uid, clinic_key, month, currency)
) WITHOUT ROWID;
```

triggers لا تحسب المال؛ تعلّم الشهر فقط. Worker يعيد الحساب ويكتب summary+hash ثم يشطب dirty في transaction.

## 6.5 PostgreSQL — money v2

الخيار المفضل: entity/versioned payload + typed projection:

```sql
CREATE TABLE public.money_postings_v2 (
  tenant_id uuid NOT NULL,
  event_id text NOT NULL,
  source_entity text NOT NULL,
  source_id text NOT NULL,
  month text NOT NULL,
  clinic_id text NOT NULL DEFAULT '',
  currency text NOT NULL,
  kind text NOT NULL,
  amount_minor bigint NOT NULL,
  reversed_event_id text,
  txid bigint NOT NULL,
  PRIMARY KEY (tenant_id, event_id),
  UNIQUE (tenant_id, source_entity, source_id, kind)
) PARTITION BY HASH (tenant_id);
```

- projection تُحدث داخل transaction `apply_changes` أو job idempotent مبني على txid.
- summary RPC تجمع BIGINT فقط.
- `CHECK` لنطاق bigint/عملة، وunique business event.
- القديم بلا minor يشتق على الخادم مؤقتاً ويسجل `legacy_derived=true`.

**التراجع:** لا توقف sync_rows القديم؛ query flag يرجع إلى snapshot v1. لا تحذف postings بعد rollback كي تبقى قابلة للمراجعة.

## 6.6 PostgreSQL — search/indexes

```sql
CREATE FUNCTION public.norm_name_v2(text) RETURNS text ... IMMUTABLE;

CREATE INDEX CONCURRENTLY ...
ON <each sync_rows partition>
(user_id, (public.norm_name_v2(payload->>'name') COLLATE "C"), id)
WHERE entity='patients' AND NOT _deleted;

CREATE INDEX CONCURRENTLY ... USING gin
(public.norm_name_v2(payload->>'name') extensions.gin_trgm_ops)
WHERE entity='patients' AND NOT _deleted;
```

على الجدول المقسم: build concurrently لكل partition ثم attach؛ rollback بتبديل RPC إلى v1 قبل drop indexes.

## 6.7 سجل المهاجرات والتوافق

إضافة manifest واضح:

| migration | status | staging hash | production hash | applied_at | rollback tested |
|---|---|---|---|---|---|

لا تكفي تعليقات «مسودة/مطبقة». التطبيق عند الإقلاع يقرأ capability RPC، لا يستنتج من missing-function بعد بدء حذف محلي.

---

## 7. مراحل التنفيذ والمخاطر والتراجع

| المرحلة | الملفات المتأثرة المتوقعة | التغيير | المخاطر | خطة التراجع |
|---|---|---|---|---|
| 0 — Baseline/manifest | `supabase/migrations/*`, `tool/perf/*`, docs/CI | جرد live schema، حفظ EXPLAIN وAPK/CPU/memory baseline، ربط commit→migration | اكتشاف drift يتطلب تأجيل rollout | لا تغيير إنتاجي |
| 1 — حاجز سلامة المال | `core/money.dart`, repositories, record/debt/profile/expense actions, schema/migrations | minor units dual-write، معاملات شاملة، invariant checks | اختلاف legacy rounding | flag للقراءة القديمة؛ لا drop أعمدة |
| 2 — مزامنة بلا تخطٍ | `push.dart`, `pull.dart`, `db_sync.dart`, engine, RPC v2 | SQL outbox pages، dead-letter، cursor atomic، historical cursor APIs | backlog مؤقت أثناء الترحيل | fallback engine v1 مع منع الإخلاء |
| 3 — summary مالي | `money_*`, `profits_*`, SQLite/Postgres migrations | dirty months + summary v2 + RPC DB-only؛ UI DTO summaries | stale summary أو formula drift | dual-compute shadow 100% ثم flag إلى raw |
| 4 — Feed المرضى | patient activity/repository/providers/screens | keyset فعلي، all-clinic SQL، closure، cache 5 صفحات، async worker | تغير ترتيب/مرساة scroll | flag `patientFeedV2=false` |
| 5 — Search v2 | normalizers, FTS migrations, RPC/search session | canonical norm v2، exact/prefix/trgm branches، clinic before limit، cancel | إعادة بناء فهرس وارتفاع disk | إبقاء v1 والجداول القديمة |
| 6 — Off-main/boot | DB worker، providers، `main.dart`، lifecycle | runApp مبكراً، read worker، adaptive merge pages، وقف background | تعدد اتصالات SQLCipher/ordering | worker flag off؛ اتصال UI القديم |
| 7 — R2 | worker/client/store/gallery | thumb object، lazy grid، semaphore، byte LRU | تكلفة تخزين إضافية/صور legacy | full fallback مع cache cap |
| 8 — Skeleton/UI | widget واحد وشاشات النطاق فقط | delay 180ms، fixed layout، reduced motion/RTL/dark | إخفاء latency أو flicker | flag visual فقط؛ progress القديم |
| 9 — rollout | feature flags/telemetry/CI | 1%→10%→50%→100% مع canary clinics | اختلاف بيانات ميداني | إطفاء server-side لكل مرحلة مستقلة |

قاعدة rollout: لا تنتقل مرحلة إلى التالية إذا فشل reconciliation بقرش واحد أو توقف cursor أو زاد p95 خارج الميزانية.

---

## 8. معايير قبول مرحلية دون توليد قواعد مليونية

### dataset القياسي السريع

- لا تُولّد اختبارات مليون/10 ملايين صف في CI أو staging؛ أُلغيت لأنها استهلكت الوقت والموارد ولم تُكمل بصورة موثوقة.
- اختبارات الوحدة والتكافؤ: 100–2,000 صف عدائي وحتمي.
- قياس SQLite/SQLCipher السريع: 10,000 صف افتراضياً، وسقف يدوي 25,000، مع أشهر كثيفة وقيم null وتشابه أسماء.
- اختبار PostgreSQL: fixture صغير، وخطط generic بـ`EXPLAIN`/HypoPG عند الحاجة، من دون تحميل ملايين الصفوف أو `EXPLAIN ANALYZE` طويل.
- قابلية التوسع تُحرس بنيوياً أيضاً: عدد الصفوف المحمّلة في الذاكرة ≤ حجم الصفحة، عدم وجود OFFSET/SCAN غير مقصود، واستمرار cursor بعد الانقطاع.

### SLA

| المقياس | القبول |
|---|---|
| فتح قائمة المرضى محلياً | p95 ≤150ms، p99 ≤250ms، main-isolate span ≤8ms |
| صفحة مرضى تالية | p95 ≤100ms DB worker، لا زيادة ذاكرة بعد 100 صفحة |
| الذاكرة أثناء 10k عنصر scroll | plateau؛ زيادة PSS ≤20MiB فوق أول 5 صفحات، وبعد الرجوع ≤5MiB من plateau |
| بحث محلي | p95 ≤50ms، أول 20 نتيجة فقط |
| search RPC DB time | exact/prefix p95 ≤50ms؛ contains/fuzzy p95 ≤100ms على fixture السريع، مع خطة مفهرسة لا تنمو بصفحات سابقة |
| UX بحث end-to-end | p95 ≤150ms محلي؛ remote ≤500ms عند RTT 150ms؛ صفر stale responses |
| أرباح شهر | p95 ≤300ms من summary؛ **0 raw financial rows إلى UI** |
| أرباح سنة | p95 ≤300ms (≤12 summary rows + clinics)، وليس 12 full recomputes |
| المطابقة المالية | raw=summary=server بفارق **0 minor units** لكل حقل/شهر/عيادة |
| push backlog | ذاكرة O(batch)، لا تتجاوز 250 row/512KiB؛ cursor/outbox يتقدم بعد restart |
| pull | لا صف متخطى؛ restart عشوائي كل صفحة يصل إلى نفس hash النهائي |
| أول Flutter frame | p95 ≤2.5s لقاعدة قائمة؛ placeholder ثابت ≤300ms |
| أول جهاز جديد | core usable p95 ≤6s عند 10Mbps/150ms؛ الباقي بلا jank |
| الرسم | frames >16.7ms <1%؛ >50ms <0.1%؛ صفر frame >100ms في السيناريوهات الأساسية |
| CPU idle | foreground ≤3% من نواة؛ hidden ≤1% |
| Skeleton | ≤5% من نواة، ≤8 عناصر متحركة، صفر layout shift |
| R2 | ≤4 طلبات متزامنة؛ thumb ≤60KiB p95؛ لا تنزيل full للgrid |
| Android memory | Home PSS ≤220MiB؛ ضغط ≤320MiB؛ نمو بعد 20 دورة ≤10MiB |
| Windows memory | working set ≤350MiB stable، ≤500MiB peak |
| APK arm64 release | baseline أولاً؛ Skeleton +0.10MiB كحد؛ هدف مبدئي ≤65MiB |

`tool/perf/bench_queries.sql` يضع أهدافاً أولية لـfetch/search (`tool/perf/bench_queries.sql:25-30`) لكنه لم يُنفذ حسب رأسه (`tool/perf/bench_queries.sql:1-13`). لا يُشغّل بأحجام مليونية ضمن هذه الخطة؛ تُستخرج منه استعلامات `EXPLAIN` السريعة وحراس استعمال الفهرس فقط.

---

## 9. خطة الاختبار

## 9.1 صحة المال

1. Property tests لكل قيمة بين حدود bigint، نسب basis points، half-cent legacy، أرقام عربية، سالب/refund إن كان مسموحاً.
2. Invariants بعد كل فعل: إنشاء زيارة، أول دفعة، دفعتان متزامنتان، إلغاء، مسامحة، تعديل، حذف، restore.
3. crash injection بعد كل write داخل العملية؛ بعد restart إما كل العملية أو لا شيء.
4. 3 أجهزة: reorder/drop/duplicate/retry للعمليات، ثم hashes متساوية.
5. raw vs summary لكل شهر وعيادة وطريقة دفع، ثم السنة = مجموع 12 شهراً **صفر فرق**.
6. تشغيل SQL الحقيقي `0132` على PostgreSQL staging ومقارنته بـDart على corpus نفسه؛ Fake وحده غير كافٍ.
7. اختبارات migration legacy: decimal-only، minor-only، كلاهما متطابق، كلاهما مختلف (يجب quarantine/fail loudly).

## 9.2 اختبارات أداء سريعة ومحدودة

- لا تشغيل لـ`scale_bench.dart` بأحجام 100k/300k/1M في هذه الخطة؛ الحد الافتراضي 10k والسقف اليدوي 25k.
- لا وصل workflow مليوني جديد؛ workflow الحالي يبقى غير مطلوب لهذه المهمة (`.github/workflows/scale-benchmark.yml:60-65`).
- thresholds machine-readable ويفشل الاختبار السريع عند >10% regression أو تجاوز مهلة قصيرة ثابتة.
- `EXPLAIN QUERY PLAN` SQLite لكل query critical، مع حارس يمنع `OFFSET` و`SCAN` غير المقصود.
- PostgreSQL `EXPLAIN` بخطة generic على fixture صغير؛ `ANALYZE` اختياري فقط على بيئة خفيفة وبمهلة صارمة.
- اختبارات التعقيد تتحقق من عدد الصفوف المقروءة/المحمّلة لا من إنشاء ملايين الصفوف.

## 9.3 المزامنة

- انقطاع بعد كل صفحة وقبل/بعد حفظ resume/cursor.
- صف poison في أول/وسط/آخر الصفحة: cursor لا يتجاوزه قبل dead-letter durable.
- backlog اصطناعي محدود مع عدّاد قراءة: المحرك لا يحمّل أكثر من `batch+1` مهما كان العدد المنطقي المعلن، وrestart يستأنف.
- tombstone/restore/compaction مع جهاز غير متصل 30 يوماً.
- membership revoked أثناء request، account switch أثناء ack، وتغير tenant.

## 9.4 UI والأجهزة

**Android ضعيف:** arm64، API 26–29، Cortex-A53/A55، RAM 2GB، 720p، eMMC.

**Android متوسط:** RAM 4GB، API 30–33.

**Windows ضعيف:** Celeron N4020/4GB/1366×768/x64، scaling 100/125/150%.

السيناريوهات: cold launch، أول login، 100 صفحة مرضى، كتابة بحث سريعة، فتح أرباح شهر/سنة، gallery 500 صورة، background/resume، شبكة 3G/offline، قتل العملية أثناء sync.

## 9.5 Skeleton/accessibility

- نتيجة 0–179ms: Skeleton لا يظهر.
- 180ms+: يظهر دون تحريك layout.
- `prefers-reduced-motion`/disableAnimations: لون ثابت.
- RTL يعكس sweep؛ dark contrast صحيح.
- hidden: صفر ticker/frame بعد 100ms.
- golden tests بأحجام 320×640، 360×800، 393×852، وWindows 1000×640/1366×768.

---

## 10. المراقبة والإطلاق

مقاييس بلا PHI:

- query name + duration + rows returned (لا SQL values/أسماء).
- feed page latency/cache pages/evictions/RSS.
- search bucket/count/latency/cancelled؛ لا query text.
- summary age/stale/reconciliation delta count؛ لا amounts في logs، فقط hash/delta boolean أو minor delta محمي إدارياً.
- sync cursor lag/pages/retries/dead-letter count.
- R2 thumb/full bytes/concurrency/cache hit.
- frame build/raster p95 وCPU/memory.

إيقاف تلقائي للcohort إذا: فرق مالي واحد، dead-letter مالي، cursor بلا تقدم 3 دورات، crash-free sessions تنخفض، أو p95 يتجاوز 20% baseline.

---

## 11. أسئلة مفتوحة تحتاج قرار المالك قبل التنفيذ

1. **أين مصدر Vue/Capacitor المطلوب؟** هل الوصف قديم والهدف الآن Flutter، أم يوجد فرع/مستودع آخر يجب فحصه؟ لا يمكن تنفيذ Vue/CSS على هذا الفرع.
2. هل `Dentaldk` يحمل فعلياً migrations `0110–0132`؟ نحتاج إذناً لجرد read-only وحفظ hashes قبل أي خطة نشر.
3. ما العملة/العملات؟ هل المنزلتان ثابتتان دائماً، أم نحتاج minor exponent حسب العملة؟
4. هل تقريب حصة الطبيب الشهرية إلى **دينار كامل** في `getMonthlyReport` قرار أعمال مقصود (`lib/features/finance/profits_logic.dart:144-152`) أم إرث يجب تحويله إلى قرش؟
5. هل يُسمح بفرض حد أدنى لنسخة العميل، أم يجب دعم Vue/نسخ APK قديمة تكتب decimal بلا minor مدة طويلة؟ وما مدة dual-write؟
6. هل نافذة 6 أشهر المحلية قرار نهائي لكل الأجهزة، أم تريد الاحتفاظ بملايين السجلات محلياً أيضاً؟ الهدفان مختلفان جذرياً في disk/startup.
7. عند فتح تاريخ أقدم offline: هل المطلوب summary فقط، أم كل السجلات الخام والصور؟
8. البحث داخل عيادة: هل الـ20 نتيجة لكل العيادة المختارة أم عبر الحساب كله ثم filter؟ أوصي بالأول.
9. للاستعلام من حرف/حرفين: هل تقبل prefix فقط، أم contains كامل رغم كلفته وضجيجه؟
10. ما threshold التشابه المطلوب (`pg_trgm` حالياً 0.3 في `supabase/migrations/0110_search_patients_v2.sql:166-185`)، وهل fuzzy يدخل دائماً أم فقط إذا قل exact/prefix/contains عن 20؟
11. هل يمكن إنشاء thumb object إضافي في R2 (تكلفة تخزين طفيفة)، أم يجب توليده عبر Cloudflare Image Resizing عند الطلب؟
12. هل تقبل summary stale لحظات مع علامة «جارٍ التحديث»، أم يجب أن يحجب فتح الشاشة حتى rebuild؟
13. هل server-side money compute مسموح بعد تسريعه واختبار SQL الحقيقي، أم تريد أن يبقى العميل وحده مصدر الملخص؟
14. هل أجهزة Android 32-bit ضمن الدعم؟ وصفة arm64-only الحالية تستبعدها (`docs/handover/03-BUILD_APK_AND_WINDOWS_AR.md:37-49`).
15. ما الأجهزة الضعيفة الفعلية لدى العيادات (موديل/Android/RAM) وما أبطأ جهاز Windows؟ الأهداف أعلاه تحتاج اعتماداً أو استبدالاً بهذه الأجهزة.
16. CSS-only يَعجز عن ضمان pause عند `document.hidden` بلا lifecycle class. هل تقبل class event بلا timers، أم نعتمد throttling المتصفح فقط؟
17. هل الإلغاء/المسامحة يجب أن يكونا immutable reversal events لأغراض المحاسبة والتدقيق، أم يسمح بتعديل الصف الأصلي مع audit؟ أوصي بالأحداث العكسية.
18. ما مدة الاحتفاظ بـdead letters وraw financial events وreconciliation reports؟

---

## القرار المقترح

لا تبدأ بالـSkeleton ولا بزيادة الفهارس عشوائياً. ابدأ بالترتيب التالي:

1. تثبيت التقنية وحالة migrations الحية.
2. minor units + المعاملات + pull dead-letter.
3. reconciliation صفر قرش.
4. summary DB-only.
5. keyset feed/search ومخبأ محدود.
6. نقل القراءات الثقيلة خارج UI isolate.
7. R2 thumbnails/lazy grid.
8. Skeleton موحد بعد أن تصبح حالات التحميل حقيقية غير حاجبة.

بهذا يكون التحسين البصري انعكاساً لنظام سريع وصحيح، لا ستاراً فوق main-thread stall أو رقم مالي غير مضمون.
