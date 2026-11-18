# DENTSHINE — خطة التدقيق الهندسي والتوسّع إلى ملايين السجلات (`feat/speed-scale`)

> **وضع التنفيذ**: تدقيق هندسي شامل للقراءة فقط (**READ-ONLY AUDIT — ZERO CODE MODIFICATIONS**)  
> **المستودع والفرع**: `abdulkarim994/Clinc_fultter_descktop` · الفرع `feat/speed-scale` (`97b0e41fe8129d016266d5bcfdea1db4153c02af`)  
> **خادم الإنتاج/التطوير المفحوص (قراءة فقط)**: Supabase `Dentaldk` (`qajgqatflmiiwqznxfha` · `eu-central-1` · PostgreSQL 17.6 · `datcollate = en_US.UTF-8`)  
> **المنصات الموجودة فعلياً في المستودع**: Flutter Android (`android/`) + Flutter Windows Desktop x64 (`windows/`) — لا وجود لـ `linux/` أو `macos/` أو `ios/` أو `web/`.

---

## 1. Executive Summary

يمتلك مشروع **Dentshine** بنية متقدمة مقارنةً بتطبيق عيادات تقليدي، خصوصاً بعد موجات التحسين السابقة (`m225`، `m302`، `m306`، `m472`–`m475`، وسلسلة `feat/speed-scale` التي أضافت `patient_activity`، `money_snapshots` المحلية والسحابية، `bootstrap_window`، `search_patients_v2`، وعزل العيادات). ومع ذلك، يثبت التدقيق المتقاطع لـ **الكود المصدري الفعلي** و**تاريخ Git** و**قاعدة بيانات Supabase الحية** أن النظام **غير جاهز بعد لملايين السجلات (1M–5M+)** ويحمل ثغرات حرجة تهدد سلامة البيانات المالية والمزامنة وذاكرة أجهزة Android المتوسطة والضعيفة.

### أهم 6 اختناقات ومخاطر حرجة مثبتة بالأدلة
1. **سباق تسميم لقطات المال السحابية (`CRITICAL`)**: `uploadMoneySnapshots` (`lib/features/finance/money_snapshot_sync.dart:304-359`) يلتقط الأشهر القذرة قبل نداءات الشبكة و`_yield()`، ثم يحسب `buildMonth` ويرفعه بالبصمة الخادمية القديمة `expectedFp`؛ أي تعديل محلي على صف قائم أثناء نداء الشبكة يبقي `liveCount` ثابتاً ويُرسل بيانات غير مزامنة إلى `money_month_snapshots` تحت البصمة القديمة لتسحبها بقية الأجهزة.
2. **فقدان `doctorEarned` وتعارضات الأقساط متعددة الأجهزة (`CRITICAL`)**: `payDebtInstallment` (`lib/features/finance/debt_actions.dart:210-213`) يراكم `doctorEarned` تراكمياً ولا تعيد `recomputeDebts` (`lib/data/sync/merge/recompute.dart:60-96`) حسابه، بينما يقوم `mergeIntentRow` (`lib/data/repositories/intent_row_merge.dart:91-95`) بدمج قائمة الأقساط ثم دهس الحقول الإجمالية (`paidAmount`, `remaining`, `status`) بقيم ما قبل الدمج.
3. **حذف واستبدال مالي غير ذري عبر جداول متعددة (`CRITICAL`)**: `deleteEntryCascade` (`lib/features/patients/profile_actions.dart:111-271`) ينفذ حذف/تعديل `records` و`debts` و`prosthetics` دون `transaction()`، ويستخدم `removeAt` بدل شاهد القبر `{_deleted: 1}`؛ وكذلك `AddRecordScreen._save` (`lib/features/records/add_record_screen.dart:1288-1295`) يفصل الحفظ عن الحذف خارج معاملة موحدة.
4. **تعطل فهارس `0132` (`compute_money_month` بـ 21 ثانية/شهر) وتعثر البحث الخادمي (`HIGH`)**: إثبات حي عبر `EXPLAIN` على PostgreSQL (`datcollate = en_US.UTF-8`): استخدام `COLLATE "C"` في `0132_money_month_compute.sql` يعطّل كلياً فهرس `0114` (`idx_sync_rows_user_entity_date`) وفهرس `0129` (`idx_sync_rows_records_income_month`)، فيرتد الاستعلام إلى مسح كامل صفوف المستخدم (`cost=12447.77` بدل `247.97`) مع تشغيل `money_month_core` حتى 3 مرات لكل شهر؛ وبالمثل فإن `search_patients_v2` يستخدم `upper(...)` لرقم الملف بينما الفهرس على `lower(...)`، وبلا حد أعلى في `hits`، مع تضخم **1,088 فهرساً** على 64 قسماً لـ `sync_rows` (**834 فهرساً غير مستخدم** وفق Supabase Advisors).
5. **عطب المزامنة الصامت وسلامة R2/الذاكرة (`HIGH`)**:
   - `engine.dart:351` (`merged = pl.merged;`) يدهس عدد صفوف التمهيد فيكبت إشعار الواجهة `_notifyProjection`.
   - `XraysRepository.markUploaded`/`setBytes`/`setName` (`lib/data/repositories/xrays_repository.dart:82-137`) تعدل `_dirty = 1` دون تجديد `_hlc`، فيرفضها الخادم بـ `applied_ops` (`skipped: true`) ويمسح العميل `_dirty = 0` (`push.dart:297-306`) فتضيع التعديلات صامتاً.
   - `runCompaction` (`compaction.dart:73,94`) يقارن `server_seq` بعناصر الشواهد مع `cursor_txid` القادم من `pull_changes_v2` (خلط متسلسلتين مستقلتين).
   - **كل** استعلامات SQLite/SQLCipher والمزامنة تعمل على **خيط الواجهة (Main Isolate)** مع إعادة إنشاء +27 محفزاً في كل إقلاع (`migrations.dart:679-685`).
   - عامل Cloudflare R2 (`supabase/worker/dental-xray-worker.js:304-317`) يتجاهل `?v=thumb` ويعيد الصورة الكاملة (حتى 2000px)، والتطبيق خالٍ تماماً من `ResizeImage`/`cacheWidth`/`cacheHeight` مع وجود `Wrap` غير افتراضي في `xray_section.dart:878-891` وعجز `XrayViewerScreen` عن جلب الصورة الكاملة عند الطلب.
6. **ترقيم وهمي في الواجهة واستنزاف بطارية Android (`HIGH`)**:
   - `clinicPageRowsProvider` و`clinicsPageRowsProvider` (`patients_tab.dart:282-285,391-394`) يمرران `limit: offset + limit` ثم `.skip(offset)` في Dart ($O(N^2)$)، مع إبقاء `patientMapProvider` (3× `getAll()`) مخرجاً حياً عند فشل `buildLandingSearchMap`.
   - غياب تام لإيقاف المؤقتات عند انتقال التطبيق للخلفية (`AppLifecycleState.paused`): `NetworkStatus` يرسل `http.head` كل 5–15 ثانية (`network_status.dart:21-26`)، و`providers.dart:849-850` يفرض سقف خمول 60 ثانية للمزامنة متجاوزاً إعداد المستخدم (30 دقيقة)، مع غياب `isMinifyEnabled`/`isShrinkResources`/`splits.abi` في `android/app/build.gradle.kts`.

---

## 2. حالة الفرع (`feat/speed-scale` والانحراف عن الخادم الحي)

| المؤشر | القيمة المثبتة | المصدر / الدليل |
|---|---|---|
| **الفرع الحالي (`HEAD`)** | `feat/speed-scale` | `git rev-parse --abbrev-ref HEAD` |
| **بصمة `HEAD`** | `97b0e41fe8129d016266d5bcfdea1db4153c02af` | `git rev-parse HEAD` |
| **نقطة التفريع عن `origin/main`** | `0200b9294030bb4f741a27249317f18beadbe860` | `git merge-base origin/main HEAD` |
| **نظافة شجرة العمل** | نظيفة 100% قبل كتابة هذا التقرير | `git status --porcelain` (فارغ) |
| **إجمالي الالتزامات الإضافية** | `15` التزاماً (`ahead=15, behind=0`) | `git rev-list --count origin/main..HEAD` |
| **حجم الفروقات عن `main`** | `218` ملفاً، `+36,560` إضافة، `-1,277` حذف | `git diff origin/main...feat/speed-scale --stat` |
| **انحراف هجرات Supabase (DB Drift)** | • `0130` منشورة في الفرع، **مُرجَعة على الخادم الحي** عبر `rollback_0130_bootstrap_registry_scoped` (`bootstrap_window` تعود لـ `0127` دون تصفية `refs` أو `max_file_seq`).<br>• `0131` **مطبّقة فعلياً في أجسام الدوال وفهرس `*_dm_idx`** على الخادم الحي لكنها **غير مسجلة** في جدول الهجرات (`list_migrations`).<br>• `0132` (`compute_money_month`) مطبّقة في الخادم الحي ولكنها **معطّلة افتراضياً** في العميل (`a2a693f9`). | فحص `supabase_mcp` (`list_migrations`, `pg_proc`, `pg_indexes`) |

---

## 3. Git History

يمتد تاريخ المشروع على مرحلتين واضحتين في الجرد الحالي:
1. **ما قبل التفريع (`origin/main` حتى `0200b929`، أكتوبر 2026)**: سلسلة إصلاحات التوسّع المبكرة (`m225` فهارس التعبير، `m267`–`m293` إزالة التعقيدات التربيعية وتقييد قراءات المال بالشهر، `m300` حارس `getAll`، `m302` فهارس الديون، `m305`/`m306` FTS5 ثلاثي الحروف، `m317` ترقيم المكتب، `m355` نقل معرض الأشعة من `settings` إلى جدول `xrays`، `m380`–`m389` إصلاح عمود `patient_name` ودمج الملفات، `m472`–`m477` قياس 1M صف بـ `28.3 ث` لخريطة المرضى وبناء `scoped_list_rows` + `recent_bootstrap` + `pull_tail`).
2. **فرع `feat/speed-scale` (من `dbf99df` في 2026-10-22 إلى `97b0e41` في 2026-11-11)**: شهد 4 موجات متلاحقة خلال 20 يوماً:
   - موجة **م-أ..م-ط** (`dbf99df`–`65c77bd`): البحث السحابي الموحد `0110`، أمان الخروج، نطاق الأسابيع والمصروفات والمعامل، وفهارس `0114`.
   - موجة **عزل العيادات م10** (`1e8ab04`–`e13f30a`): تقسيم العيادات على Supabase (RLS `can_see_row`/`can_write_row`) وعامل Cloudflare R2.
   - موجة **السرعة على ملايين السجلات S0–S6 + T1–T4 + R1–R4** (`76994eb`–`a5645bc`): نبضات مُجمّعة `PulseCoalescer`، `patient_activity`، لقطات المال `money_snapshots` و`0128`/`0129`/`0131`/`0132`، الإخلاء التلقائي المحلي (`local_window`)، وتمهيد النافذة `0127`/`0130` على مرحلتين، تلاها بلاغات ميدانية (`e031831`, `476f053`, `a2a693f`, `a5645bc`) أدت للتراجع عن `0130` خادمياً وتعطيل `0132` في العميل.
   - التزام CI ويندوز الأخير (`97b0e41`) لإبقاء مخرجات البناء عند فشل توقيع MSIX.

---

## 4. Commit Analysis (الالتزامات الـ 15 الكاملة على `feat/speed-scale`)

| Commit | الملفات | التغيير الفعلي | الهدف | أثر التوسع | المخاطر |
|---|---|---|---|---|---|
| `dbf99df7` | 35 ملفاً في `lib/` (`providers.dart`, `account_cleaner.dart`, `account_epoch.dart`, `patient_search_session.dart`, `debts_cloud_transport.dart`, `supabase_range_fetch.dart`, `range_fetch.dart`, `money_coverage.dart`, `space_maintenance.dart`, `tier_lifecycle.dart`, `appointments_range.dart`, شاشات `desktop/` عدا `treasury`) | تقسيم `[1/3]` لحزمة م-أ..م-ط: بوابة منع الخروج مع تعديلات غير مزامنة وتنظيف شامل للحساب عبر `bumpAccountEpoch`؛ تعطيل `evictCold` القديم بإرجاع `0` واستبداله بـ `evictLocalWindow` اليدوي؛ جلسة بحث مرضى موحدة؛ جلب نطاقي للمواعيد والتغطية المالية؛ حماية الصفوف القذرة في `healOwnershipAtBoot`. | تأمين الخروج وتبديل الحساب، حصر المواعيد بنافذة 3 أسابيع، وبناء بنية النطاق والبحث الموحد. | يقلّص قراءة المواعيد لنافذة 3 أسابيع ويوفر بحثاً وقياسات بنظام keyset. | الالتزام مُثبت في رسالته أنه «لم يُبنَ ولم يُختبر محلياً»؛ ترك ثنائية مساري الإخلاء (`tier_lifecycle` كـ no-op مع `space_maintenance` ولاحقاً `local_window`). |
| `f37a6101` | 27 ملفاً في `lib/` (`treasury_desktop.dart`, `expenses/*`, `finance/*`, `labs/*`, `patients/*`, `settings_screen.dart`, `space_maintenance_card.dart`, `home_logic.dart`) | تقسيم `[2/3]`: ربط `UnifiedSearchServerSection` وإخفاء بطاقات العيادات وقت البحث؛ استبعاد الديون اليتيمة (`orphan_groups.dart`)؛ بحث ديون سحابي؛ لافتة `MoneyCoverageBanner`؛ توحيد `كاش=نقد=نقدي` (`cash_payment.dart`)؛ تحميل المعامل والمصروفات بالصفحات والفترة (`labs_scoped.dart`, `expense_paged_list.dart`). | وصل واجهات الهاتف والمكتب بميزات م1..م8 وإصلاح أرقام المصروفات وتكافؤ النقد. | إزالة المسح الكامل من المصروفات (`ExpensePagedList` بـ keyset) والمعامل، وتقليل بطاقات المرضى الوهمية. | «لم يُبنَ ولم يُختبر محلياً»؛ استُبدل بحثا م474/م475 بـ `PatientSearchSession` المعتمد على `0110`؛ بقاء `settings_screen.dart` و`patients_tab.dart` متضخمين. |
| `65c77bde` | 31 ملفاً (`supabase/migrations/0110..0115`, `test/*`, `tool/perf/*`) | تقسيم `[3/3]`: إضافة هجرات `0110` (`search_patients_v2`), `0111` (بحث contains وتحصين), `0112` (`search_debts`), `0113` (`fetch_entity_range`), `0114` (`scale_indexes`), `0115` (`fetch_entity_month` بالنطاق بدل `LIKE`) + 20+ ملف اختبار وأدوات `tool/perf/`. | توفير دوال SQL وفهارس الخادم والاختبارات وأدوات القياس لحزمة م1..م9. | فهارس تاريخ على `sync_rows`، إزالة `Seq Scan` في `fetch_entity_month`، وترقيم بحث `keyset`. | **غياب ملفات rollback** للهجرات `0110`–`0115` في `supabase/rollback/`؛ ووجود عدم تطابق في `0110` (`upper(file_code)` مقابل فهرس `lower`). |
| `1e8ab04a` | 28 ملفاً (`providers.dart`, `membership_transport.dart`, `clinic_accounts_client.dart`, `r2_client.dart`, `engine.dart`, `membership_lock.dart`, `clinic_accounts_section.dart`, `supabase/functions/clinic-accounts/*`, `0120..0124`, `rollback/0122..0124`, `isolation_staging_test.sql`) | تنفيذ نظام عزل العيادات (م10): جداول `tenant_members`, `member_clinics`, `isolation_config`؛ دوال `my_tenant`, `my_clinics`, `can_see_row`, `can_write_row`؛ سياسات RLS؛ Edge Function `clinic-accounts`؛ `MembershipController` وقفل العضوية، وترويسة `X-Tenant-Id` ومعالجة 403 في `R2Client`. | تمكين المالك من إنشاء حسابات فرعية مقيدة بعيادات مع عزل كامل على مستوى Postgres وR2 والعميل. | `InitPlan` لـ `my_tenant()` يحفظ partition pruning للمالك، لكنه يفرض على الأعضاء استعلامات `can_see_row` مكلفة في كل استعلام `INVOKER`. | احتوى على **خطأ نحوي قاتل في `0124` عند السطر 484** (عولج لاحقاً في `ef264494`)؛ استبدال كامل `payload` في `apply_changes`؛ تشديد عزل العضو تأجل إلى `dd054e6f`. |
| `dd054e6f` | 9 ملفات (`providers.dart`, `patient_profile_screen.dart`, `shared_patient_readonly.dart`, `staff_clinics.dart`, `staff_users_screen.dart`, `0120_isolation_membership.sql`, `p10d_*_test.dart`, `isolation_staging_test.sql`) | قرار المالك م10-د: المريض المشترك من عيادة أخرى للعرض فقط في `can_write_row` و`PatientProfileScreen`؛ ربط الموظف بعياداته (`value.clinics`) وتطبيق تقاطع `filterClinicsForSession`. | منع تعديل/حذف مريض عيادة أخرى عبر عضو عيادة وقصر القوائم على عيادات الموظف. | لا أثر توسعي مباشر؛ تقليص قوائم الاختيار. | «لم يُبنَ ولم يُختبر — يُنتظر CI»؛ موظف محلي بلا `clinics` يختفي كلياً على جهاز حساب العيادة كما يوثّق `staff_clinics.dart:278-279`. |
| `ef264494` | ملف واحد (`0124_isolation_other_functions.sql`) | تعليق سطر `-- create or replace function public.fetch_entity_month(...)` بالسطر 484 بعد خروجه من كتلة التعليق. | إصلاح خطأ نحوي منع تطبيق `0124` على Postgres. | لا أثر توسعي. | يثبت أن `0124` لم يمر على Postgres في الالتزام `1e8ab04a`؛ طُبّق على `Dentaldk` بتاريخ 2026-10-22. |
| `e13f30aa` | ملف واحد (`supabase/worker/dental-xray-worker.js`) | ربط عامل R2 بدالة `rpc/my_membership` بعد التحقق من التوكن لاستخراج `tenantId` (المالك أو المستأجر)، رفض الموقوف بـ `403` وفشل الشبكة بـ `503`، وفحص تطابق `X-Tenant-Id` وعزل المفاتيح بـ `${tenantId}/...`. | دعم حسابات العيادات في تخزين وجلب صور الأشعة تحت نطاق المالك. | يضيف استدعاء RPC `my_membership` عند miss في `authCache` (TTL 60 ث، سقف 500 مدخل). | أي انقطاع مؤقت في Supabase أثناء cache miss يعطل R2 بـ `503` (fail-closed)؛ اعتماد متبادل على وجود `my_membership`. |
| `76994eb1` | 56 ملفاً في `lib/` (`main.dart`, `data_pulses.dart`, `data_revision.dart`, `providers.dart`, `patient_activity_sql.dart`, `schema_sql.dart`, `migrations.dart`, `local_window.dart`, `window_bootstrap.dart`, `money_snapshots.dart`, `feature_flags.dart`, `patients_repository.dart`, إلخ) | الجزء `[1/2]` من S0–S6: نبضات مجمعة `PulseCoalescer` (250ms)؛ جدول `patient_activity` ومحفزاته وبناء مؤجل 2 ثانية للقواعد >5000 صف (`main.dart:200-212`)؛ لقطات المال المحلية `money_snapshots`؛ `LocalWindowEvictor`؛ `runWindowBootstrap` (`fastFirstSync = true`). | نقل تطبيق Dentshine إلى سرعة ثابتة $O(1)$ في قائمة المرضى والأرباح وتقليل السحب الأول. | مكاسب كبرى في القراءة والتجميع، يقابلها تراكم محفزات SQLite على الكتابة. | **مخاطر**: تراكم 27+ محفزاً يُعاد إنشاؤها في كل إقلاع؛ عدم فصل القراءة إلى Isolate؛ علل الترقية في الميدان استوجبت 4 التزامات إصلاح متتابعة (`e031831`–`a5645bc`). |
| `25b6364e` | 44 ملفاً (`0125`, `0125b`, `0126`, `0127`, `rollback/0125..0127`, `test/*`, `scale_bench.dart`) | الجزء `[2/2]` من S0–S6: فهارس الأب `ON ONLY` + `debt_is_open` (`0125`)؛ فهارس الأقسام `CONCURRENTLY` بـ `\gexec` (`0125b`)؛ دوال `*_v2` (`0126`: `fetch_patient_history_v2`, `fetch_entity_range_v2`, `pull_changes_v2`)؛ `bootstrap_window` (`0127`) مع rollbacks و`scale_bench.dart`. | تسريع استعلامات الخادم وفهارسه بدون إغلاق الجداول. | فروع `UNION ALL` + keyset `(txid, server_seq)` لـ `pull_changes_v2` + نافذة 13 مرحلة في `bootstrap_window`. | `0125b` يفشل في أدوات الهجرة المغلّفة بمعاملة بسبب `CONCURRENTLY`؛ `0126` و`0127` تقيّمان `can_see_row` مرتين (`INVOKER` + `v_filter`)؛ `xrays` غائبة من `0127`. |
| `41ae4cbb` | 3 ملفات (`local_window.dart`, `0125c_sync_scale_indexes_partitions_tx.sql`, `s5_local_window_test.dart`) | جعل `localWindowEnabled` **مُفعّلاً افتراضياً** (`local_window.dart:39-46`: أي غياب = `true`، وفقط `false` يعطله)؛ إضافة `0125c` لبناء فهارس الأقسام داخل معاملة وإلحاقها بالأب. | تشغيل التنظيف التلقائي لما قبل 6 أشهر وإتمام نشر فهارس `0125` على الخادم الحي. | يقلّص نمو SQLite المحلي عبر إخلاء `records`/`prosthetics`/`expenses` الأقدم من 6 أشهر. | الإخلاء التلقائي المفعل افتراضياً فاقم أزمة الترقية من 2439 قبل `476f053`/`a2a693f` بسبب فهرس `window.evicted.v1` ومنع رفع اللقطات. |
| `e031831e` | 32 ملفاً (`0128`, `0129`, `rollback/0128..0129`, `money_snapshot_sync.dart`, `money_snapshot_serving.dart`, `window_bootstrap.dart`, `bootstrap_banner.dart`, `statement_section.dart`, إلخ) | إضافة `money_month_snapshots` على الخادم (`0128`) وبصمة MD5 (`0129`)؛ `MoneySnapshotUploader`؛ تقسيم `window_bootstrap` لمرحلتين + `BootstrapBanner`؛ في كشف الحساب: جلب سجل المريض عند تطابق اسم واحد وإلا سقف 12 شهراً. | منع سحب الصفوف الخام للأشهر القديمة عند توفر لقطة الخادم وتفادي تعليق أول فتح. | يوفّر سحب آلاف الصفوف في التقارير السنوية؛ فهرس `incomeDate` جزئي في `0129`. | أخطاء ميدانية فورية: فشل رفع الملخصات وحجب أول فتح بسبب ضخامة المرحلة 2، وعرض `uploadMoneySnapshots` لسباق البصمة. |
| `476f053e` | 24 ملفاً (`0130`, `0131`, `0132`, `rollback/0130..0132`, `fake_money_compute.dart`, `server_patient_precheck.dart`, `money_snapshot_sync.dart`, `window_bootstrap.dart`, إلخ) | قصر `window_bootstrap` على الشهر الحالي (`total=1`)؛ إضافة `0130` (مرضى مشار إليهم + `max_file_seq`)، `0131` (تسريع البصمة + فهرس `*_dm_idx`)، `0132` (`compute_money_month` وتفعيل `serverMoneyCalcEnabled` افتراضياً)؛ إصلاح `clearWindowEvicted` و`snapshotUploadAllowed`؛ إنشاء `server_patient_precheck.dart`. | إصلاح فشل رفع اللقطات في الميدان وتوفير حساب مالي خادمي لأجهزة الترقية/الجديدة. | `0131` سرّع البصمة من ~5ث إلى ~50مث؛ تقليل التمهيد للشهر الحالي. | **3 انحدارات/فجوات خطيرة**: ① `0132` استغرق ~21ث/شهر (`COLLATE "C"` كسر الفهارس + 3 نداءات نواة) فسقط بالـ timeout؛ ② `0130` أُرجع على الخادم الحي؛ ③ `server_patient_precheck.dart` **غير مستدعى في أي ملف `lib/`** (كود ميت/نصف موصول). |
| `a2a693f9` | 3 ملفات (`money_snapshot_sync.dart`, `t4_server_calc_parity_test.dart`, `t1_upload_ondemand_test.dart`) | بلاغ 20:10: **تعطيل `serverMoneyCalcEnabled` افتراضياً** (`money_snapshot_sync.dart:466-473`) بسبب بطء `0132` (21ث/شهر > حد 8ث)؛ تقليص `kFingerprintChunk` من 36 إلى 6 أشهر (`line 103`)؛ إضافة `_healIfCountComplete` (`109-126`) لشفاء الأشهر الموسومة ناقصةً خطأً. | وقف سقوط الاستعلامات بـ timeout على الخادم وإنقاذ أجهزة الترقية من 2439. | زيادة طلبات البصمة إلى 6 أضعاف (6 أشهر لكل دفعة)؛ تعطيل ميزة حساب الخادم T4 كلياً. | تراجع فعلي لميزة T4: الأجهزة الجديدة لا تحصل على أرقام الأشهر القديمة من الخادم ما لم تُرفع من جهاز آخر أو يُصلح `0132` ويُعاد تفعيله. |
| `a5645bc5` | 3 ملفات (`window_bootstrap.dart`, `bootstrap_banner.dart`, `r4_bootstrap_stages_test.dart`) | فصل التمهيد السريع في `window_bootstrap.dart:133-186` إلى: مراحل النواة `[0,1,2,3,4,5,7,8]` -> إطلاق `coreReady = true` -> المواعيد (`6`) والديون المفتوحة وما بلا تاريخ (`9..12`) بالخلفية مع شريط `BootstrapBanner`، ولا يُكتب `cursorKey` إلا عند اكتمال الكل (`207`). | فتح الواجهة فوراً فور وصول الشهر الحالي والإعدادات مع ضمان أمان الديون المفتوحة. | يقلّص زمن الحجب عند أول دخول، مع بقاء الحزمة الكاملة متزامنة في الخلفية. | إغلاق التطبيق أثناء المرحلة الخلفية يعيد كامل التمهيد عند الإقلاع التالي (وبعد فشلين `kFastBootMaxFails=2` يسقط للسحب الكامل)؛ غياب المواعيد والديون القديمة لحظياً عند الفتح المبكر. |
| `97b0e41f` | ملف واحد (`.github/workflows/windows-build.yml`) | إضافة `feat/speed-scale` لمحفز البناء (سطر 21) وإضافة تراجع يبني حزمة MSIX غير موقعة عند فشل التوقيع (أسطر 30–75). | منع ضياع مخرجات بناء ويندوز في CI عند تعثر الشهادة. | لا أثر على أداء التطبيق التنفيذي. | احتمال توزيع حزمة `-UNSIGNED` بالخطأ لا تُثبّت على أجهزة المستخدمين دون شهادة موثوقة. |

---

## 5. Architecture Overview

بفحص الكود الفعلي في `lib/` و`pubspec.yaml` (دون أي افتراض مسبق)، تتكون معمارية Dentshine من الطبقات التالية:

1. **طبقة العرض (`Presentation Layer`)**:
   - **بوابة المنصتين**: يحدد `isDesktopUi(context)` (`lib/core/desktop_ui.dart:20-25`) الواجهة داخل `AppShellScreen.build` (`lib/features/shell/app_shell.dart:447`) باشتراط منصة مكتبية (`windows`/`linux`/`macOS`) **مع** عرض نافذة `>= 1100` (`kDesktopBreakpoint = 1100`).
   - **واجهات مخصصة مقابل مشتركة**: لدى Windows شاشات مكتبية مستقلة (`home_desktop.dart`, `records_desktop.dart`, `appointments_desktop.dart`, `profits_desktop.dart`, `treasury_desktop.dart`, `debts_desktop.dart`, `expenses_desktop.dart`, `labs_desktop.dart`, `additional_desktop.dart`) تُدار داخل `DesktopShell` (`lib/features/desktop/desktop_shell.dart:176-187`)، بينما تشارك المنصتان `PatientProfileScreen`, `SettingsScreen`, `StaffAccountScreen`، ويستضيف `DesktopQueueScreen` شاشة `QueueBoardScreen` (`queue_desktop.dart:55-68`). الكلاس `MobileHost` (`lib/features/desktop/screens/_mobile_host.dart:10-44`) **ميت وغير مستورد في أي مكان**.
2. **إدارة الحالة (`State Management`)**:
   - يعتمد `flutter_riverpod: ^3.3.2` (`pubspec.yaml:39`): ~180+ مزوداً منها `~119 Provider` و`60 StateProvider` (عبر `flutter_riverpod/legacy.dart`) و`4 NotifierProvider` (`membershipProvider`, `syncUiProvider`, `authProvider`, إلخ) و`3 FutureProvider`.
   - **نبضات المراجعة (`Data Pulses`)**: لا توجد Streams من القاعدة؛ بل مراقبة لـ 8 عدادات `StateProvider<int>` (`patientsRevProvider`, `financeRevProvider`, `apptRevProvider`, `queueRevProvider`, `configRevProvider`, `clinicAccessRevProvider`, `xrayVersionProvider`, `expensesRefreshProvider`) مجمّعة زمنياً عبر `PulseCoalescer` (نافذة 250ms / سقف 1s في `lib/app/data_pulses.dart:23-179`) و`bumpDataRevision` (`lib/app/data_revision.dart:28-32`).
   - **حالة محلية كثيفة وتضخم ملفات الواجهة**: يحتوي `lib/features/` على 96 `StatefulWidget`/`ConsumerStatefulWidget` و**638** استدعاء `setState(`، وملفات ضخمة تجمع العرض والمنطق وSQL: `settings_screen.dart` (6,505 سطراً)، `patient_profile_screen.dart` (5,622)، `add_record_screen.dart` (4,700)، `post_login_gate.dart` (4,262).
3. **منطق الأعمال (`Business Logic`)**:
   - توجد 9 ملفات `*_logic.dart` (`home_logic.dart`, `patients_logic.dart`, `treasury_logic.dart`, `profits_logic.dart`, إلخ) بجانب `record_saver.dart` و`money_snapshots.dart`.
   - **تسرب طبقة البيانات للواجهة**: رغم ذلك، **26 ملفاً** داخل `lib/features/` تستدعي `localDbProvider` أو `.db.query`/`.db.execute` مباشرة (منها 20 موضعاً في `settings_screen.dart` و7 في `post_login_gate.dart` و6 في `xray_section.dart`/`idle_lock.dart`/`patient_merge.dart`). كما تطلق `AppShellScreen.build` (`app_shell.dart:417-440`) 6 دوال هجرة/تهيئة عبر `addPostFrameCallback` في كل بناء.
4. **نمط المستودعات ومصادر البيانات (`Repositories & Data Sources`)**:
   - يغلف `Repositories` (`lib/data/repositories/repositories.dart:44-77`) 11 مستودعاً فوق `LocalDb`: 9 ترث `BaseRepository` (`base_repository.dart:58-1011`) و2 مستقلان (`SettingsRepository`, `ConfigRepository`). الكيانات تُمرَّر غالباً كـ `Map<String, Object?>` (`Row`) مع فك JSON حقل `data` عند القراءة (`parseRowDataInPlace`).
   - **SQLite / SQLCipher الفعلي مقابل Drift الميت**: يعمل التطبيق حصراً عبر `sqlite3: ^3.5.0` المربوط بـ `sqlcipher` (`pubspec.yaml:42,293-296`) في `LocalDb` (`lib/data/db/local_db.dart`)؛ بينما حزمة `drift: ^2.34.2` و`AppDatabase` (`lib/data/db/app_database.dart:27-59` — الذي يفتح `NativeDatabase` **بدون** `PRAGMA key`) غير مستعملة إطلاقاً في `lib/` (اختبار واحد فقط `test/db_crud_test.dart`).
   - **Supabase & R2**: مسار المزامنة/RPCs يعمل عبر `package:http` في `SupabaseTransport` (`lib/data/cloud/supabase_transport.dart`)؛ وتعمل `supabase_flutter: ^2.16.0` فقط لـ OAuth (`SupabaseSdkOAuthSignIn`) وRealtime pokes (`SupabaseLicensePokes`). وتُدار الصور عبر `R2Client` (`lib/data/cloud/r2_client.dart`) فوق عامل Cloudflare + خزنة SQLCipher المحلية `EncryptedBlobVault` (`lib/data/db/blob_vault.dart`).
5. **حقن الاعتماديات (`Dependency Injection`)**:
   - يمزج `ProviderScope` (`lib/main.dart:166-178`) مع **~12 متغيراً عاماً قابلاً للتعديل** (`syncFlags`, `kCurrentStaff`, `BrandColors.darkMode`, `kArabicDigits`/`k24Hour`/`kPeriodCutoffHour`, `_accountEpoch`, `dbFactoryResetInProgress`, `coldHistoryInFlight`, `moneyMonthsFetchedHook`, إلخ)، ما يصعّب العزل التفاعلي والاختبار المتوازي.
6. **التوجيه (`Routing`)**:
   - **`go_router: ^17.3.0` (`pubspec.yaml:40`) غير مستورد ولا مستعمل في أي ملف داخل `lib/` أو `test/` (0 استخدام).** التوجيه الفعلي يتم بتبديل `authProvider` (`main.dart:292-297`) وآلة حالات `PostLoginGate` وتغيير `activeTabProvider` / `desktopTabProvider` و`Navigator.push(MaterialPageRoute(...))`.
7. **معالجة الأخطاء (`Error Handling`)**:
   - `runZonedGuarded` + `FlutterError.onError` (`main.dart:89-103`) مع تسجيل محلي محمي بـ PHI Redaction (`error_log.dart:31-116`, سقف `64KB`) ورفع إلى `client_errors` (`error_push.dart`, سقف 20/يوم). **ثغرة**: `PlatformDispatcher.instance.onError` غير مضبوط في أي مكان، مع انتشار `catch (_) {}` في طبقات المزامنة والتغطية.

---

## 6. المشكلات المثبتة (Proven Issues)

> التصنيف: `CRITICAL` (فقدان/تضارب مالي أو بياناتي أو أمني)، `HIGH` (تعطل وظائف أساسية أو فشل مزامنة أو بطء شديد يوقف العمل)، `MEDIUM` (بطء/استهلاك موارد مؤثر)، `LOW` (تحسينات غير حرجة). جميع الإحالات لملفات المشروع وأرقام الأسطر مُتحقَّقة مباشرة.

### [PROV-01] سباق تسميم لقطات المال السحابية (`uploadMoneySnapshots`)
- **ID**: `PROV-01` · **Severity**: `CRITICAL` · **التصنيف**: مشكلة مثبتة
- **File Path**: `lib/features/finance/money_snapshot_sync.dart` · **Line Number**: `303-366`
- **Current Implementation**: تلتقط الدالة `dirty = _dirtyOrQueuedMonths(ctx)` في السطر `304`، ثم تدخل حلقة `for` تجري استعلامي شبكة `await tr.moneyMonthFingerprints(chunk)` (`309`) و`await tr.getMoneySnapshots(same)` (`319`) وعدة `await _yield()` (`326, 348, 350`)، وبعدها تحسب اللقطة المحلية `svc.buildMonth(m, pct)` (`349`) وترفعها عبر `tr.upsertMoneySnapshots(expectedFp: f.fp, ...)` (`358-359`).
- **Root Cause**: تعديل المستخدم لصف قائم في الشهر `m` (تغيير `amount` أو `payment` أو `clinic`) أثناء انتظار الشبكة أو `_yield()` يترك `_localLiveCount(ctx, m) == f.liveCount` متطابقاً ويُبطل اللقطة المحلية (`stale = 1`) ولا يُحدّث `dirty` التي التُقطت عند `304`. فيعيد `svc.buildMonth` حساب الشهر شاملاً التعديل المحلي غير المدفوع، ثم يقبل الخادم اللقطة لأن `f.fp` الخادمي لم يتغير!
- **Impact**: تسميم `public.money_month_snapshots` على الخادم بأرقام محلية غير متزامنة (أو مرفوضة لاحقاً) تحت البصمة القديمة `f.fp`، فتسحبها بقية الأجهزة والأعضاء كأرقام صحيحة موثقة.
- **Proposed Solution**: إعادة فحص `_dirtyOrQueuedMonths(ctx)` و`svc.hasValidSnapshot` **داخل نفس اللحظة المتزامنة** مباشرة قبل `svc.buildMonth` وقبل `upsertMoneySnapshots` (مع قفل حارس ضد أي نبضة `financeRev` وقعت أثناء `_yield()`/`await`)، ورفض الرفع أو إرجاع `skipped` إذا حدثت أي كتابة محلية أو سحب منذ قراءة `f.fp`.
- **Validation Test**: اختبار محاكاة `uploadMoneySnapshots` مع تعديل `records.amount` داخل الشهر `m` أثناء انتظار `getMoneySnapshots`؛ يجب أن يُلغى رفع `m` تلقائياً ولا يُستدعى `upsertMoneySnapshots` بالبصمة `f.fp`.

### [PROV-02] فقدان `doctorEarned` في الديون متعددة الأجهزة ودهس الأرقام المجمعة في `mergeIntentRow`
- **ID**: `PROV-02` · **Severity**: `CRITICAL` · **التصنيف**: مشكلة مثبتة
- **File Path**: `lib/features/finance/debt_actions.dart` (`157-292, 336-337, 399-400`), `lib/data/sync/merge/recompute.dart` (`60-96`), `lib/data/repositories/intent_row_merge.dart` (`79-99`) · **Line Number**: المذكورة
- **Current Implementation**: في `payDebtInstallment` (`debt_actions.dart:210-213`) يُجمع `doctorEarned` تراكمياً (`debt['doctorEarned'] = jsNumOr0(...) + dProfit`) بينما `recomputeDebts` (`recompute.dart:60-96`) لا يعيد اشتقاق `doctorEarned` من الأقساط وسجلات الدفعات. كما يُنفّذ `recomputeDebts(debt)` عند `285` **قبل** `repos.debts.upsertLocal(merged, base: base)` (`286`)؛ وعند الدمج يحفظ `mergeIntentRow` (`intent_row_merge.dart:91-95`) الأقساط بالمعرّف ثم ينسخ القيم العددية (`paidAmount`, `remaining`, `status`, `labPaid`) من `incoming`! وفوق ذلك يغفل `editDebt` (`337`) و`forgiveDebt` (`400`) و`updateRecAmount` (`profile_actions.dart:78,96`) تمرير `base:`.
- **Root Cause**: اعتبار `doctorEarned` عداداً تراكمياً يخضع لـ LWW على مستوى الصف بدل اشتقاقه دفترياً، وتشغيل إعادة الحساب قبل دمج القائمة لا بعده.
- **Impact**: عند تسجيل دفعتَي تركيبات متزامنتين على جهازين أوفلاين، ينجو القسطان في `installments` ويُحسب `paidAmount` للجميع، **لكن نصيب الطبيب `doctorEarned` لإحدى الدفعتين يضيع نهائياً**، وتظهر أرقام `remaining`/`paidAmount` خاطئة مؤقتاً بعد `mergeIntentRow`.
- **Proposed Solution**: تخزين `docAmount` داخل كل عنصر في `installments` (أو اشتقاقه من `records` المرتبطة بـ `debtId`) وجعل `recomputeDebts` يعيد اشتقاق `doctorEarned` بالكامل؛ وتشغيل `recomputeDebts` **بعد** `mergeIntentRow` و**بعد** `mergeFieldMap` عند كل حفظ ودمج؛ وتمرير `base:` في جميع دوال تعديل الديون والسجلات.
- **Validation Test**: اختبار جهازين متزامنين يسجلان دفعتين مختلفتين على نفس دين التركيبات ثم يتزامنان؛ إثبات أن `paidAmount = instA + instB` وأن `doctorEarned = docA + docB` دون أي فقد، وأن `paidAmount + remaining == totalAmount`.

### [PROV-03] عمليات حذف واستبدال مالي غير ذرية عبر جداول متعددة
- **ID**: `PROV-03` · **Severity**: `CRITICAL` · **التصنيف**: مشكلة مثبتة
- **File Path**: `lib/features/patients/profile_actions.dart` (`111-271`), `lib/features/records/add_record_screen.dart` (`1288-1295`), `lib/features/expenses/salaries_section.dart` (`924-929`) · **Line Number**: المذكورة
- **Current Implementation**: `deleteEntryCascade` ينفذ سلسلة `repos.records.delete` + `repos.debts.upsertLocal(debt)` (بدون `base:`) + `repos.debts.delete` + `repos.prosthetics.delete` دون أي `repos.db.transaction(...)`، ويزيل القسط بـ `insts.removeAt(idx)` (`240`) بدل شاهد `{_deleted: 1}` مع مقارنة `date` غير الحتمية (`167,233`). كما أن `AddRecordScreen._save` ينفذ `saveNewRecord` (في معاملة مستقلة) ثم يستدعي `deleteEntryCascade` خارج أي معاملة (`1289-1295`).
- **Root Cause**: غياب حدود المعاملة (`BEGIN IMMEDIATE ... COMMIT`) حول العمليات متعددة الجداول، وإزالة عنصر المصفوفة موضعياً بدل شاهد القبر يمنع اندماج الحذف عبر المزامنة.
- **Impact**: أي استثناء أو إغلاق مفاجئ منتصف التعديل أو الحذف يترك سجل دخل محذوفاً وديناً معدوماً أو يكرر الفاتورة والدين مرتين في الخزينة والأرباح، وإزالة القسط بـ `removeAt` تسبب عودة ظهوره عند الدمج من جهاز آخر.
- **Proposed Solution**: تغليف `deleteEntryCascade` و`AddRecordScreen._save` (وضع التعديل) وحذف الموظف/الرواتب داخل `repos.db.transaction(...)` موحدة (`BEGIN IMMEDIATE`)؛ وتحويل إزالة القسط في `deleteEntryCascade` إلى شاهد `{id, _deleted: 1, _deletedAtSeq}` مع تمرير `base: debt0`.
- **Validation Test**: حقن فشل اصطناعي قبل حذف السجل الأخير في `deleteEntryCascade` و`AddRecordScreen._save`؛ التحقق من تراجع كل الجداول صفراً، والتحقق من عدم عودة قسط محذوف عند الدمج مع جهاز لم يرَ الحذف بعد.

### [PROV-04] فقدان دقة العملات ثلاثية المنازل وبتر المبالغ الكسرية إلى `0` منازل في شاشات التعديل
- **ID**: `PROV-04` · **Severity**: `HIGH` · **التصنيف**: مشكلة مثبتة
- **File Path**: `lib/core/money.dart` (`31`), `lib/features/finance/debts_section.dart` (`1081-1091`), `lib/features/desktop/screens/debts_desktop.dart` (`488-498`), `lib/features/finance/analyses_registry.dart` (`1196`), `lib/features/records/daily_income_screen.dart` (`1230,1425`) · **Line Number**: المذكورة
- **Current Implementation**: العملة الافتراضية للتطبيق هي `'د.ل'` (الدينار الليبي، 3 منازل عشرية = 1000 درهم)، إلا أن `kMinorPerUnit = 100` (`money.dart:31`) و`round2` (`js_compat.dart:81`) و`.toStringAsFixed(2)` في التقارير والطباعة تقص الألف إلى 100. وبالمقابل فإن مربعات تعديل الديون (`debts_section.dart:1083`, `debts_desktop.dart:490`) والتحاليل (`analyses_registry.dart:1196`) تملأ حقل النص بـ `originalTotal.toStringAsFixed(0)` وتقارن `jsNumOr0(totalCtl.text) != originalTotal`.
- **Root Cause**: افتراض أن كل العملات ثنائية المنزلة العشرية في نواة النقود، وفرض `toStringAsFixed(0)` عرضياً في نوافذ التعديل.
- **Impact**: فتح نافذة تعديل دين قيمته `150.50` لتغيير الملاحظات فقط يقرأ النص المقرّب `151` فيعتبر النظام أن المبلغ تغيّر ويحفظه `151`؛ كما أن أي مبلغ بـ 3 منازل عشرية (`12.345 د.ل`) يُقرّب صامتاً إلى منزلتين.
- **Proposed Solution**: استبدال `toStringAsFixed(0)` في حقول الإدخال بتنسيق غير مبتور يحفظ الكسور القائمة (مثال `formatEditableAmount`)؛ وجعل مقياس الوحدات الصغرى `minorPerUnit` معرفاً حسب العملة (`1000` لـ LYD/TND/BHD/KWD/OMR/JOD/IQD و`100` لـ USD/EUR/SAR/EGP) عند موافقة المالك على ترقية بروتوكول المزامنة.
- **Validation Test**: اختبار Widget لنوافذ تعديل الديون والتحاليل بمبلغ `150.50` عند تعديل حقل الملاحظات فقط وإثبات بقاء `totalAmount == 150.50` دون تقريب؛ واختبار وحدات للعملات ثلاثية المنازل.

### [PROV-05] انحراف الحسابات العائمة المتبقية وتضارب تقريب `recomputeProsthetics` وإكراه `doctorPct: 0 -> 50%`
- **ID**: `PROV-05` · **Severity**: `HIGH` · **التصنيف**: مشكلة مثبتة
- **File Path**: `lib/data/sync/merge/recompute.dart` (`37`), `lib/data/rates/rate_snapshot.dart` (`125`), `lib/features/archive/month_stats.dart` (`132-154`), `lib/features/finance/money_snapshots.dart` (`424-433`), `lib/features/finance/analyses_filter.dart` (`86,127`), `lib/features/expenses/expense_list_section.dart` (`31,195`), `lib/features/patients/profile_actions.dart` (`31-98`) · **Line Number**: المذكورة
- **Current Implementation**: ① `recomputeProsthetics` (`recompute.dart:37`) يستخدم `jsRound(...)` (صفر منازل) بينما `record_saver.dart:468` يضبط بمنزلتين (`quantize`)؛ ② `resolveDoctorPct` (`rate_snapshot.dart:125`) يمرر `jsOr(config['doctorPct'], 50)` فيتحول `0` (JS-falsy) إلى `50%`؛ ③ `computeLive` (`money_snapshots.dart:424-433`) يعتبر صفوف `isAnalysis` (التي لا تحمل `_rateSnapshot` عمداً) موجبةً لـ `usesFallback = 1`؛ ④ `month_stats.dart` (`prosDocEarnings`), `home_logic.dart`, `profits_logic.dart`, `treasury_logic.dart` (`prosPay*`), و`expenses_repository.dart` (`SUM(amount)`) تجمع بـ `double`/`REAL`؛ ⑤ `analyses_filter.dart` و`expense_list_section.dart` يقرآن الأرقام بـ `num.tryParse`/`double.tryParse` فيضيع الرقم العربي `'١٥٠٠'` إلى `0`؛ ⑥ `updateRecAmount` (`profile_actions.dart:31-98`) يعدل مبلغ السجل دون تحديث الدين المرتبط به.
- **Root Cause**: بقاء بقايا نقل JavaScript حرفياً (`jsOr`, `jsRound`, `double` fold) وعدم تزامن قواعد التحقق بين الدوال المحلية والخادمية.
- **Impact**: تباين أرقام التركيبات ومرتبات الأطباء قبل المزامنة وبعدها، خطأ فادح عند ضبط نسبة الطبيب 0%، تبطيل متكرر غير مبرر للقطات، وضياع مدخلات الأرقام العربية في المصروفات والتحاليل، وانفصام قيمة الدين عن السجل عند التعديل.
- **Proposed Solution**: توحيد التقريب على الوحدات الصغرى الصحيحة (`toCents`/`quantize`) في `recomputeProsthetics` و`month_stats` و`treasury_logic` و`profits_logic`؛ استبدال `jsOr(config['doctorPct'], 50)` بفحص `config['doctorPct'] != null`؛ استثناء `isAnalysis == 1` من فحص `_hasFrozenPct`؛ استخدام `jsNumOr0` في المصروفات والتحاليل؛ وتحديث الدين المرتبط ذرياً داخل `updateRecAmount` (أو منعه صراحةً إذا كان ديناً مدفوعاً).
- **Validation Test**: تشغيل حزمة مطابقة (`SUM(raw) == SUM(summaries)`) تشمل نسبة `0%`، أرقاماً عربية `'١٢٣٫٥٠'`، تحاليل، ومقارنة قيمة الدين بالسجل بعد `updateRecAmount` و`recomputeProsthetics`.

### [PROV-06] تعطل فهارس `0132` (`compute_money_month`) في PostgreSQL بسبب `COLLATE "C"` (= 21 ثانية/شهر)
- **ID**: `PROV-06` · **Severity**: `HIGH` · **التصنيف**: مشكلة مثبتة
- **File Path**: `supabase/migrations/0132_money_month_compute.sql` · **Line Number**: `217-218, 226-234, 252-253, 305-306, 506-515, 521-531` (إضافةً إلى تحذير `0132:5` و`a2a693f9`)
- **Current Implementation**: تستعمل جميع شروط النطاق في `compute_money_month` و`money_month_core` صيغة `(s.payload ->> 'date') >= p_month COLLATE "C"` و`(s.payload ->> 'incomeDate') >= p_month COLLATE "C"`، بينما فهرسا الخادم `0114` (`idx_sync_rows_user_entity_date`) و`0129` (`idx_sync_rows_records_income_month` على `substr(incomeDate, 1, 7)`) مبنيان على الترتيب الافتراضي للقاعدة (`datcollate = 'en_US.UTF-8'`). كما أن `compute_money_month` يستدعي `money_month_core` حتى **3 مرات متتالية** (`0`, `100`, `v_pct`).
- **Root Cause**: PostgreSQL لا يمكنه مطابقة نطاق مقارنة بـ `COLLATE "C"` على فهرس B-tree مبني بـ `en_US.UTF-8`. وقد **ثبت بـ `EXPLAIN` الحي على `Dentaldk`** أن الاستعلام بـ `COLLATE "C"` يتجاهل `idx_sync_rows_user_entity_date` ويمسح كامل صفوف المستخدم عبر `rim_idx` أو `ldl_idx` (`cost=12447.77` مقابل `cost=247.97` عند استخدام الفهرس الفعلي!).
- **Impact**: استهلاك ~21 ثانية لكل شهر (متجاوزاً مهلة 8 ثوانٍ في Supabase) مما أجبر الفريق على تعطيل ميزة حساب الخادم T4 افتراضياً في `a2a693f9`.
- **Proposed Solution**: ① إنشاء فهارس جزئية بـ `COLLATE "C"` (`idx_sync_rows_user_entity_date_c`, `idx_sync_rows_records_incomedate_c`) عبر `CONCURRENTLY` لكل شريحة؛ ② استبدال شرط `incomeDate` في `0132` بمساواة `substr(s.payload ->> 'incomeDate', 1, 7) = p_month` المطابق لفهرس `0129` أو الفهرس الجديد؛ ③ دمج استدعاءات `money_month_core` الثلاثة في مسح واحد (`single pass`) يحسب `amt_0` و`amt_100` و`amt_pct` دفعة واحدة عند الحاجة.
- **Validation Test**: `EXPLAIN (ANALYZE, BUFFERS)` على قاعدة الاختبار بمليون صف يثبت استخدام `Index Scan` على الشريحة المستهدفة بزمن تنفيذ `< 200ms` للشهر وتطابق قرشي تام مع `t4_server_calc_parity_test.dart`.

### [PROV-07] أخطاء المزامنة الصامتة: طمس عداد التمهيد، خلط `txid`/`server_seq`، غياب `_hlc` في `xrays`، وموت `_fmeta`
- **ID**: `PROV-07` · **Severity**: `HIGH` · **التصنيف**: مشكلة مثبتة
- **File Path**: `lib/data/sync/engine.dart` (`254-256, 351, 502-512`), `lib/data/repositories/xrays_repository.dart` (`82-137, 179-211`), `lib/data/sync/merge/compaction.dart` (`73, 94`), `lib/data/sync/merge/merge_engine.dart` (`383-391`), `lib/data/sync/push.dart` (`370-384`), `supabase/migrations/0130_bootstrap_registry_scoped.sql` (`91-179`) · **Line Number**: المذكورة
- **Current Implementation**:
  1. `engine.dart:351` يكتب `merged = pl.merged;` فتمحو نتيجة `pullOnce` (غالباً `0` بعد `bootstrap_window`) صفوف التمهيد المجموعة وتمنع `_notifyProjection` (`439`).
  2. `_withTimeout` (`254-256`) يستخدم `Future.timeout(20s)` الذي لا يُلغي الطلب (`30s` في `SupabaseTransport`) و`stopEngine` (`504`) يصفر `_running = false` دون انتظار الدورات الطائرة.
  3. `XraysRepository.markUploaded` و`_setDataKey` (`82-137`) تحدث `_dirty = 1` دون تحديث `_hlc`، فيعيد `buildOp` نفس `opId`، ويرفضها الخادم عبر `applied_ops` (`skipped: true`), ويمسح `push.dart:297-306` العلم `_dirty = 0` فتُفقد تسميات الأشعة وحالتها! و`addXray` (`209`) يكتب بـ `upsert` بدل `upsertLocal` (بلا `_dirty = 1` أو `_hlc`).
  4. `compaction.dart:73,94` يستخدم `sync.compaction.horizon` (القادم من `min(device_sync_state.cursor_txid)` في `0123`/`0126`) لمقارنة `_birthSeq <= horizon` المخزَّنة كـ `server_seq`!
  5. `mergeNode` (`merge_engine.dart:383-391`) في `case 'scalar'` (المستخدم لجميع الكيانات عدا `app.config`) يتجاهل `ctx.leafDecision()` كلياً، ما يجعل `_fmeta` المخزنة في كل كتابة صف ميتة عملياً.
  6. `0127`/`0130` `bootstrap_window` لا تجلب كيان `xrays` رغم رفع `cursorKey = high_water`.
  7. `_isTransient` (`push.dart:370-384`) لا يعفي HTTP `429` من عقوبة `maxAttempts = 8`.
- **Root Cause**: تراكم اختلافات بين عقود الخادم والعميل عبر مراحل التطوير دون اختبارات تكامل تتحقق من `opId` و`horizon` و`Future` cancellation.
- **Impact**: عدم تحديث الواجهة بعد أول تمهيد، تضارب الكتابة عند مهلة الشبكة، ضياع تعديلات صور الأشعة، خطر عودة شواهد أو حرمان التقليم بسبب خلط `txid` مع `server_seq`، غياب معرض الأشعة في الأجهزة الجديدة، وحجر الصفوف عند ضغط المعدل `429`.
- **Proposed Solution**: ① استخدام `merged += pl.merged;` في `engine.dart:351`؛ ② تمرير `CancellationToken`/`Completer` أو قفل تسلسلي حقيقي (`_activeChain`) يمنع بدء دورة جديدة قبل انتهاء أو إغلاق السابقة؛ ③ تمرير `markUploaded`/`setBytes`/`setName`/`addXray` عبر تحديث `_hlc` و`upsertLocal`؛ ④ إرجاع `compaction_seq` الحقيقي أو تحويل تخزين `_birthSeq` لتوحيد الوحدة مع الخادم؛ ⑤ تفعيل `ctx.leafDecision()` داخل `mergeNode` لـ `scalar` أو إزالة عبء `_fmeta` لحين تفعيله؛ ⑥ إضافة مرحلة لجلب بيانات `xrays` الوصفية (بدون `thumbnail_data`) في `bootstrap_window`؛ ⑦ إضافة `429` في `_isTransient` ودعم `Retry-After`.
- **Validation Test**: اختبارات تكاملية لـ: (أ) `setName` على صورة متزامنة ثم مزامنة وظهور الاسم على الجهاز الثاني، (ب) تداخل دورتين بعد `TimeoutException`، (ج) مطابقة وحدة أفق التقليم، (د) ظهور `merged > 0` بعد `window_bootstrap`.

### [PROV-08] فشل فهارس `search_patients_v2` في رقم الملف، تضخم `hits`، وأخطاء التطبيع العربي
- **ID**: `PROV-08` · **Severity**: `HIGH` · **التصنيف**: مشكلة مثبتة
- **File Path**: `supabase/migrations/0110_search_patients_v2.sql` (`143-223`), `lib/core/utils/ar_normalize.dart` (`39-99`), `lib/core/search/normalize.dart` (`16-17, 61-73`), `lib/features/appointments/recent_patient_name_field.dart` (`48-58`), `lib/features/finance/debts_cloud_search.dart` (`111`), `lib/features/patients/patients_logic.dart` (`1101-1166`) · **Line Number**: المذكورة
- **Current Implementation**:
  1. `0110_search_patients_v2.sql:162,195,201` يقارن `upper(btrim(coalesce(s.payload->>'file_code','')))` بينما الفهرس على الخادم `idx_sync_rows_pat_file_trgm` مبني على **`lower(...)`** (مُثبت بـ `EXPLAIN` الحي: لم يُستعمل الفهرس). و`hits` (`143-165`) بلا سقف `LIMIT` فتجمع جميع التطابقات + كامل حمولة `payload`؛ وترتيب الدلو 3 (`222`) يعيد فرز `fuzzy` أبجدياً مبدداً ترتيب `similarity DESC`.
  2. التطويل `ـ` (`U+0640`): تحذفه `normalizeSearchName`/`public.norm_name` (`normalize.dart:72`, `0110:57`) وتبقيه `arNorm`/`arNormSql`/`normAr` (`ar_normalize.dart:39-99`). وتوحيد المسافات الداخلية المتكررة غائب في الاثنين معاً.
  3. `RecentPatientNameField` (`recent_patient_name_field.dart:54`) يبحث بـ `raw.contains(query)` دون تطبيع عربي ودون debounce؛ و`AddRecordScreen` / `LabsTab` يبحثان في كل ضغطة حرف دون debounce.
  4. `buildLandingSearchMap` (`patients_logic.dart:1145-1149`) ينفذ حلقة `N+1` (`getByPatientId` لكل مريض) وعند إرجاع `null` ترتد `_ClinicsLandingState` (`patients_tab.dart:759`) إلى `patientMapProvider` (3× `getAll()`).
  5. `DebtsCloudSearchSession._fetch` (`debts_cloud_search.dart:111`) يستخدم `page.length >= pageSize` بدل `pageSize + 1`.
- **Root Cause**: انفصال دوال التطبيع عبر طبقتين وعدم محاذاة تعبير الفهرس في `0110` مع الخادم، مع غياب حد الحماية على `hits`.
- **Impact**: مسح فهرس كامل لملفات المرضى عند البحث برقم الملف أو حرفين على مليون سجل، فقدان التطابق المحلي للأسماء المحتوية على تطويل أو مسافات مضاعفة، وبطء الإدخال على الأجهزة المتوسطة.
- **Proposed Solution**: مواءمة `search_patients_v2` مع فهرس B-tree `text_pattern_ops` على `(user_id, upper(btrim(file_code)))` ووضع `limit` سقفاً لكل دلو، والحفاظ على ترتيب `similarity DESC` في الدلو 3؛ إضافة حذف التطويل وتوحيد المسافات في طبقة الفهرس الموحد عند الترقية؛ تعميم `normalizeSearchName` وdebounce (250–300ms)؛ واستبدال `N+1` بـ `getByPatientIds(Set)` و`limit + 1` في الديون السحابية.
- **Validation Test**: `EXPLAIN (ANALYZE)` على 100k–1M مريض يثبت `Index Scan` لرقم الملف؛ واختبار تطابق أسماء بتطويل `محـمد` ومسافات متعددة بين المحلي والسحابي.

### [PROV-09] خلل تصغير صور R2 (`?v=thumb`)، غياب `ResizeImage`، وتعطل جلب الصورة الكاملة في العارض
- **ID**: `PROV-09` · **Severity**: `HIGH` · **التصنيف**: مشكلة مثبتة
- **File Path**: `supabase/worker/dental-xray-worker.js` (`304-317`), `lib/features/xrays/xray_pipeline.dart` (`187-209, 303-330, 442-453`), `lib/features/xrays/xray_section.dart` (`611, 679, 878-891`), `lib/features/xrays/xray_viewer.dart` (`349, 441-472`), `lib/features/xrays/xray_store.dart` (`388-397, 515-559`), `lib/app/providers.dart` (`763-771`) · **Line Number**: المذكورة
- **Current Implementation**:
  1. العامل `dental-xray-worker.js:304-317` يتجاهل `?v=thumb` ويرجع الكائن الكامل (حتى 2000px / 5 MB) من `XRAY_BUCKET.get(key)`. و`XrayThumbRestorer._restore` (`xray_pipeline.dart:451`) حتى في المسار البديل يسند `thumb = full;` دون تصغير ويخزنها في `.thumb.jpg` وفي `_thumbCache` (`cap = 120`).
  2. صفر استخدام لـ `ResizeImage` أو `cacheWidth`/`cacheHeight` في `lib/`؛ ومعرض المريض (`xray_section.dart:878-891`) مبني بـ `Wrap` غير افتراضي يطلب ويفك تشفير كل الصور مرة واحدة.
  3. `XrayViewerScreen` (`xray_viewer.dart:441-445`, `xray_store.dart:515-516`) يعتمد فقط على القراءة المحلية المتزامنة ولا يطلب النسخة الكاملة من R2 عند الطلب أبداً.
  4. `R2Client.upload` يرسل `Uri.encodeComponent(fileName)` بينما العامل ينقّي بـ `safeSegment` (`[^A-Za-z0-9._-] -> _`)، و`findUploaded` يقارن بالاسم الخام، فتفشل مطابقة الملفات العربية؛ وإعادة التخطيط (`303-330`) تترك `.thumb.jpg` المؤقتة دون نقلها للمفتاح الجديد؛ و`_verify` يعيد تنزيل الصورة كاملة بعد كل رفع.
- **Root Cause**: اعتماد العامل على كائن واحد دون توليد/تخزين مصغرات خادمية فعلية (`thumb/<key>`)، وقصر العارض على القراءة المحلية.
- **Impact**: استنزاف RAM (`12-16 MB` bitmap لكل مصغرة 48×48px)، استهلاك مضاعف لحزمة البيانات عند الرفع والاسترجاع، وعدم قدرة الأجهزة الأخرى على عرض الصورة الأصلية بوضوح في العارض إذا خزّنت مصغرةً فقط أو خلو المعرض من الصور المتأخرة.
- **Proposed Solution**: فصل كائنات R2 إلى `${tenantId}/thumb/...` و`${tenantId}/full/...` (رفع الاثنين في `ingest`/`upload` وخدمة `?v=thumb` فعلياً في العامل)؛ تحويل معرض `xray_section.dart` إلى `SliverGrid`/`GridView.builder`؛ تمرير `ResizeImage` / `cacheWidth` لكل مصغرة بحد أقصى `~2x` من العرض المنطقي؛ إضافة جلب غير متزامن مع مؤشر تحميل داخل `XrayViewerScreen` للنسخة الكاملة؛ وتوحيد `safeSegment` في `findUploaded` ونقل المصغرة عند إعادة التخطيط.
- **Validation Test**: قياس حجم التنزيل على `?v=thumb` (`< 30 KB` بدل `1-5 MB`)، التحقق من `ImageCache` bytes بمقدار البكسلات المصغرة في DevTools Memory، واختبار فتح صورة غير محلية كاملةً في `XrayViewerScreen` ثم فحص تبني اسم ملف عربي بعد انقطاع استجابة الرفع.

### [PROV-10] تشغيل SQLite/SQLCipher المتزامن على Main Isolate، أخطاء الفهارس و`VACUUM` في SQLite، وغياب التحجيم في القوائم والـ `bootstrap`
- **ID**: `PROV-10` · **Severity**: `HIGH` · **التصنيف**: مشكلة مثبتة
- **File Path**: `lib/data/db/bootstrap.dart` (`79-164`), `lib/data/db/blob_vault.dart` (`133-140`), `lib/data/db/schema_sql.dart` (`20-32, 129-130, 528-566`), `lib/data/db/migrations.dart` (`419, 466-467, 679-685`), `lib/data/db/patient_activity_sql.dart` (`151-180`), `lib/data/repositories/base_repository.dart` (`781-908`), `lib/data/repositories/settings_repository.dart` (`80-88`), `lib/data/db/local_db.dart` (`240-247, 298-306`), `lib/features/patients/patients_tab.dart` (`269-428, 759`), `lib/main.dart` (`200-212`) · **Line Number**: المذكورة
- **Current Implementation**:
  1. `localDbProvider` يفتح ويعالج كافة الاستعلامات و`mergePage` و`Timer(2s) -> ensurePatientActivityBuilt` على Main Isolate.
  2. `bootstrap.dart` يغفل `temp_store = MEMORY` و`busy_timeout` و`synchronous`؛ و`blob_vault.dart` يغفل `cipher_compatibility = 4` وبراغما الأداء.
  3. `patients` بـ `id TEXT PRIMARY KEY` دون `WITHOUT ROWID` أو `INTEGER PRIMARY KEY`، بينما `patients_tri` و`patients_fts` يربطان صفوفهما بـ `rowid` — ما يفسد الربط عند أول `VACUUM` (`retention.dart:261`)!
  4. فهرس مكرر لـ `incomeDate` (`migrations.dart:419` و`466`)، فهارس تعبير غير محروسة بـ `json_valid(data)`، إعادة `DROP/CREATE` لـ +27 محفزاً عند كل إقلاع (`migrations.dart:679-685`)، عدم وجود `TRIM()` في `refreshStaleSql` (`patient_activity_sql.dart:154-160`)، 4 استعلامات قراءة لكل `upsertLocal`، كتابة `hlc_state` في القاعدة مع كل `tick()`، وتسميم مخبأ الإعدادات بـ `total_changes()`.
  5. ترقيم `clinicPageRowsProvider` و`clinicsPageRowsProvider` يجلب `offset + limit` ثم `.skip(offset)` مع احتفاظ غير مقيد في ذاكرة `Provider.family`.
  6. `LabsTab` (`labs_tab.dart:121-197`) و`AppointmentsTab` (`appointments_tab.dart:1176-1572`) تستخدمان `ListView(children: [...])` بلا افتراضية (virtualization).
- **Root Cause**: ربط `LocalDb` المتزامن مباشرة بالـ UI وبقاء طبقات الترقيم والتحديث التزايدي غير مكتملة الوصل.
- **Impact**: جفاف/توقف الإطارات (Jank وANR عند مليون سجل)، تباطؤ تصاعدي $O(N^2)$ عند التمرير الطويل في المرضى، تلف محتمل لنتائج البحث المحلي بعد `VACUUM`، وتضخم الذاكرة.
- **Proposed Solution**: نقل `patient_activity`, `mergePage`, والبحث والتجميع الثقيل إلى Worker Isolate بـ WAL + `busy_timeout = 5000` + `temp_store = MEMORY` + `synchronous = NORMAL`؛ تثبيت ربط FTS بـ `pid` بدل `rowid`؛ حراسة الهجرات بـ `PRAGMA user_version`؛ وصل Keyset Cursor حقيقي في `patients_tab` و`records_desktop` مع `autoDispose`/LRU؛ وتحويل `LabsTab`/`AppointmentsTab` لـ `ListView.builder`.
- **Validation Test**: اختبار `VACUUM` متبوع بالبحث عبر `patients_tri`/`patients_fts`؛ واختبار تمرير لـ 100 صفحة متتالية في `clinicPageRowsProvider` للتحقق من ثبات زمن الصفحة $O(1)$.

### [PROV-11] استنزاف بطارية Android، غياب تصغير APK/R8، وتجميد الإطارات في البناء والواجهة
- **ID**: `PROV-11` · **Severity**: `HIGH` · **التصنيف**: مشكلة مثبتة
- **File Path**: `android/app/build.gradle.kts` (`112-159`), `.github/workflows/ci.yml` (`209`), `lib/data/net/network_status.dart` (`21-26, 111-115`), `lib/app/providers.dart` (`849-850`), `lib/features/xrays/xray_pipeline.dart` (`477`), `lib/features/auth/idle_lock.dart` (`178, 332-343`), `lib/features/shell/app_shell.dart` (`417-440, 941-953, 1299-1302`), `lib/features/auth/post_login_gate.dart` (`707`) · **Line Number**: المذكورة
- **Current Implementation**:
  1. `android/app/build.gradle.kts:131-159` يخلو من `isMinifyEnabled = true`, `isShrinkResources = true`, و`splits.abi`، و`ci.yml:209` يختبر `--debug` فقط.
  2. غياب تعليق المؤقتات عند `AppLifecycleState.paused`/`hidden`: `NetworkStatus` يفحص `http.head` كل 5–15 ثانية؛ `providers.dart:849-850` يجبر خمول المزامنة على 60 ثانية؛ `XrayUploadQueue` و`IdleLockScope` يوقظان SQLite كل 30 ثانية؛ و`IdleLockScope._unlock` ينفذ `120,000` دورة PBKDF2-SHA256 على Main Isolate.
  3. `AppShellScreen.build` يسجل 6 `addPostFrameCallback`s في كل بناء؛ `_ClassicSpringTabBar` يرسم `BackdropFilter(sigma: 20)` فوق القوائم المتحركة؛ `_GlassTabBar` ينشئ ويهدم `TextPainter`s داخل `LayoutBuilder`؛ `PostLoginGate._resolveNewAccount` يرفع `configRevProvider` 4 مرات/ثانية كل 250ms؛ و`PulseCountBadge` يحرك `BoxShadow` بلا `RepaintBoundary`.
- **Root Cause**: غياب إدارة دورة الحياة الموحدة للمؤقتات والشبكة، ونقص ضبط R8 وإهمال `RepaintBoundary` في الواجهات المتحركة.
- **Impact**: استنزاف عالٍ للبطارية والشبكة في الهاتف، حجم APK/AAB أكبر من اللازم مع شحن فئات Kotlin/Java غير مستخدمة، وسقوط إطارات في الواجهة الكلاسيكية وشاشات الإقلاع.
- **Proposed Solution**: تفعيل R8 و`shrinkResources` و`abi` splits (مع قواعد ProGuard مجربة ببناء APK فعلي)؛ إيقاف مؤقتات `NetworkStatus` و`SyncEngine` و`XrayUploadQueue` و`IdleLockScope` عند `paused`/`hidden` واستئنافها عند `resumed` مع احترام `syncMin` الحقيقي؛ نقل PBKDF2 لـ `Isolate.run`؛ تقليص `BackdropFilter` sigma:20 في القوائم الساخنة؛ ونقل ترحيلات `AppShellScreen` لـ boot controller لمرة واحدة.
- **Validation Test**: فحص حجم الحزمة عبر `flutter build apk --release --analyze-size`، ومراقبة Android Battery/Network Profiler في الخلفية 5 دقائق (صفر طلبات دورية في حالة `paused`)، وتمرير DevTools Timeline على أندرويد متوسط.

### [PROV-12] أمان الخادم: تكرار فحص RLS، ازدواج `apply_changes`، وتحذيرات `search_path` و`SECURITY DEFINER`
- **ID**: `PROV-12` · **Severity**: `MEDIUM` (مع مخاطر `HIGH` في الأداء والأمان التنظيمي) · **التصنيف**: مشكلة مثبتة
- **File Path**: `supabase/migrations/0123_isolation_sync_functions.sql` (`562-625`), `supabase/migrations/0126_sync_read_rpcs_v2.sql` (`109-170, 255-285`), `supabase/migrations/0127_bootstrap_window.sql` (`72-74`), `supabase/migrations/0130_bootstrap_registry_scoped.sql` (`81-117`), `supabase/migrations/0132_money_month_compute.sql` (`29-188`) + فحص `supabase_mcp` (`get_advisors`) · **Line Number**: المذكورة
- **Current Implementation**: ① دوال القراءة `INVOKER` (`0126`, `0127`, `0130`) تضم `v_filter` (`can_see_row`) داخل الاستعلام بينما سياسة RLS `sync_rows_select` (`0122:61-69`) تستدعي `can_see_row` مرة ثانية لكل صف؛ ② `0130` المرحلة 0 تعيد بناء `refs` عبر مسح الكيانات الأربعة في كل صفحة من صفحات الـ 1000 مريض، وتمسح `patients` لـ `max(file_code)` + `updated_at` غير مفهرس؛ ③ `apply_changes` (`0123`) ينفذ `SELECT * INTO cur` مرتين (562 و599) + `SELECT * INTO fin` (622) + `results || ...` ($O(N^2)$) لكل صف، مع وجود **17 فهرساً** على كل قسم من الـ 64 قسماً لـ `sync_rows` (= **1,088 فهرساً**، منها **834 فهرساً غير مستخدم** وفق `get_advisors`)؛ ④ 15 دالة مالية `app_private.m_*` في `0132` بلا `SET search_path = ''`، و80 دالة `SECURITY DEFINER` في `public` متاحة للتنفيذ لـ `authenticated`.
- **Root Cause**: تراكم فهارس عبر الهجرات دون تنظيف، وبناء دوال الحماية والحساب على عجل تحت ضغط الإطلاق.
- **Impact**: تضاعف زمن الكتابة في `apply_changes` على 64 قسماً، إبطاء تمهيد الحسابات الكبيرة للأعضاء، وتنبيهات أمان في Supabase Advisors.
- **Proposed Solution**: إزالة تكرار `SELECT * INTO cur` واستخدام `RETURNING` وتجميع `jsonb[]` في `apply_changes`؛ إزالة الفحص المزدوج في `0126`/`0127`؛ إضافة جدول عداد `max_file_seq` وفصل مرحلة 0؛ تقليم الفهارس المكررة/غير المستعملة على `sync_rows` بعد المراقبة الميدانية؛ وإضافة `SET search_path = ''` للدوال الـ 15 وتقييد دوال الإدارة عبر سحب `EXECUTE` غير الضروري أو حصرها في schema خاص/Edge Function.
- **Validation Test**: تدقيق `get_advisors(security, performance)` بعد التعديل ومقارنة زمن `apply_changes` لدفعة 200 صف.

---

## 7. المخاطر المحتملة والملاحظات المعمارية وما يحتاج قياساً عملياً

| ID | التصنيف | الخطورة | الملف والأسطر | الوصف والأثر والحل المقترح | التحقق المطلوب |
|---|---|---|---|---|---|
| `RISK-01` | خطر محتمل | `HIGH` | `supabase/migrations/0126_sync_read_rpcs_v2.sql:365-367`, `lib/data/sync/engine.dart:254`, `supabase/migrations/0080:80` | **تباطؤ سحب الأعضاء على مستأجر ضخم وتضارب نافذة التخلي عن الأجهزة**: `pull_changes_v2` يطبق `can_see_row` قبل `LIMIT` للأعضاء (قد يمسح آلاف صفوف المالك للعثور على 500 صف للعضو)؛ ونافذة تخلي الأجهزة `30 days` في `pull_changes_v2` تختلف عن `180 days` في `archive_rows`/`purge_expired`، ما قد يطلق الضغط قبل عودة جهاز غائب شهرين. **الحل**: فهرس جزئي `(user_id, clinic_id, txid, server_seq)` لـ `pull_changes_v2` وتوحيد مهلة الأجهزة إلى `180 days`. | اختبار حساب عضو مع مالك يملك 1M صفّ في عيادتين مختلفتين. |
| `RISK-02` | خطر محتمل | `MEDIUM` | `lib/data/sync/local_window.dart:296-306, 363, 492`, `lib/features/patients/open_patient_profile.dart:56` | **ثغرات الإخلاء المحلي التلقائي (`localWindow=true`)**: `LocalWindowEvictor` يقرأ `debts` دون `ownerClause()` (خطر في تعدد الحسابات على نفس الجهاز قبل التنظيف)، ويفحص `sync_queue` الميتة، ويمسح نصياً بـ `LIKE '%$id%'`؛ كما أن `bootstrap_window` لا يعرّف آلية صريحة لتزامن الدفعات إذا تغيرت صلاحيات العضو منتصف التمهيد. **الحل**: إضافة `ownerClause()` وتصفية بـ `json_extract` المفهرس وإزالة إشارات `sync_queue`. | اختبار تبديل حسابات على نفس ملف القاعدة مع تفعيل `localWindow`. |
| `RISK-03` | خطر محتمل | `MEDIUM` | `lib/features/desktop/screens/appointments_week_view.dart:254-256`, `lib/features/desktop/screens/treasury_desktop.dart:190,227,388`, `lib/main.dart:265-276` | **إعادة بناء دورية وتضخم واجهة المكتب**: مؤقت الدقيقة `_nowTimer` في `WeeklyScheduler` يعيد بناء وحساب تخطيط الأعمدة الـ 7 كل 60 ثانية؛ `DesktopTreasuryScreen` يبني `ListView(children)` غير افتراضية؛ وسحب النافذة عبر عرض `1100px` يهدم كامل `DesktopShell` <-> شجرة الهاتف عبر `MediaQuery`. **الحل**: حصر مؤقت الساعة في خط المؤشر فقط (`CustomPainter`/`ValueListenable`)، واستخدام `ListView.builder` في الخزينة. | مراقبة `Flutter Inspector -> Track Widget Builds` عند تغيير الحجم وعند تغير الدقيقة. |
| `ARCH-01` | تحسين معماري | `MEDIUM` | `pubspec.yaml:40-41`, `lib/data/db/app_database.dart:27-59`, `lib/features/desktop/screens/_mobile_host.dart`, `lib/features/patients/server_patient_precheck.dart` | **حزم ميتة وكود غير موصول**: `go_router`، `drift`/`AppDatabase` (بخطر فتح غير مشفر لعدم وجود `PRAGMA key`)، `MobileHost`، `tier_lifecycle` كـ no-op، و`server_patient_precheck.dart` كلها غير مستعملة في مسار التشغيل وتثقل البناء والصيانة. و`AppShellScreen` تغلف 6 ملفات هجرة و26 واجهة تصل لـ `LocalDb` مباشرة مع 12 متغيراً عاماً (`BrandColors.darkMode`، `kCurrentStaff`, إلخ). **الحل**: إزالة الحزم/الملفات الميتة، توحيد الترحيلات بمدير إقلاع خارج `build()`, وتقليص المتغيرات العامة. | جرد الاعتمادات والـ grep بعد التنظيف + `flutter analyze`. |
| `ARCH-02` | تحسين معماري | `LOW` | `lib/main.dart:89-103`, `supabase/migrations/0126:272` | **ثغرات رصد الأخطاء وكود متقادم**: غياب `PlatformDispatcher.instance.onError` للأخطاء غير المتزامنة خارج Zone؛ ومرجع `fetch_entity_range_v2(p_include_deleted=false)` إلى فهرس `(1)` المسقط من `0125`. **الحل**: تسجيل `PlatformDispatcher.instance.onError` وتنظيف الفرع غير المستخدم أو توفير فهرس جزئي عند الحاجة. | اختبار حقن خطأ async غير ملتقط بالـ Zone. |
| `BENCH-01` | يحتاج قياساً عملياً | `HIGH` | `test/perf/scale_bench.dart`, `test/perf/g3_isolate_probe.dart`, `tool/perf/bench_queries.sql` | **غياب قياسات واقعية على Android (ARM + Flash eMMC) وWindows x64 و5M–10M**: كل الأرقام المقيسة الحالية (`Y0` و`m472`) أجريت على Linux x64 في CI؛ لا توجد قياسات في المستودع لـ: (1) أثر `synchronous=FULL` مقابل `NORMAL` أثناء `mergePage` على eMMC، (2) زمن فتح PBKDF2 على Android ضعيف المواصفات، (3) استهلاك الذاكرة وJank للـ `BackdropFilter` في `PhoneGlassTheme` على GPU فعلي، (4) حجم APK بالضبط عبر `--analyze-size`، (5) اختبارات `bench_queries.sql` و5M سجل على Postgres. | تنفيذ خطة القياس في القسم 21 باستخدام DevTools و`--analyze-size` و`integration_test/`. |

---

## 8. Database Assessment (SQLite & Supabase)

### أ. طبقة SQLite المحلية (`sqlite3` + `sqlcipher`)
- **الحزم الفعلية**: `sqlite3: ^3.5.0` مرتبطة بـ `sqlcipher` عبر خطاف بناء Dart في `pubspec.yaml:293-296` و`sqlite3_flutter_libs: ^0.6.0+eol`. بينما `drift: ^2.34.2` (`AppDatabase`) غير مستخدم إنتاجياً ويفتح `NativeDatabase` دون مفتاح تشفير (`app_database.dart:40-45`).
- **الفروقات الجوهرية بين المنصات (Android vs Windows Desktop)**:
  - يُظهر قياس `docs/Y0_BASELINE_AR.md:89-90,109-116` أن قراءة وفك تشفير صفحات SQLCipher من القرص تستهلك **64–66% من زمن الفتح** (`473.6ms` مقابل `181.9ms` لفك JSON عند 100k).
  - **على Windows x64**: وجود تعليمات العتاد `AES-NI` وقرص NVMe DRAM cache يجعل كلفة فك الصفحة و`fsync` لـ `synchronous = FULL` دون `0.5ms`.
  - **على Android الضعيف/المتوسط**: فك تشفير 4 KiB على ARM مع `temp_store = FILE` و`synchronous = FULL` على ذاكرة eMMC يضاعف زمن الكتابة (تقدير المستودع `~4x`)، وتشغيل الاستعلامات المتزامنة على Main Isolate يتجاوز عتبة `16.6ms`/`8.3ms` فور نمو الصفحات أو تشغيل `mergePage` (`367ms/1k rows` في `m472_first_sync_probe`).
- **نقاط الضعف المثبتة في المخطط والاستعلامات**:
  1. **غياب Foreign Keys**: كل الـ 17 جدولاً في `schema_sql.dart` بلا `REFERENCES` رغم `PRAGMA foreign_keys = ON`.
  2. **خطر فساد FTS عند `VACUUM`**: ربط `patients_tri` و`patients_fts` بـ `patients.rowid` while `patients.id` هو `TEXT PRIMARY KEY` (بلا `INTEGER PRIMARY KEY`).
  3. **تكرار/هشاشة الفهارس**: ازدواج `idx_records_income_date` و`idx_records_jincome`؛ غياب `json_valid(data)` عن `idx_debts_data_date` ومعظم فهارس التعبير؛ غياب فهرس مركب `(employee_id, category, date)` في `expenses`؛ وغياب الفهارس المغطية (`Covering Indexes`) التي تتجنب قراءة عمود `data` المشفّر الضخم.
  4. **ضغط المحفزات وعمليات الإقلاع**: إسقاط وإعادة إنشاء +27 محفزاً (`trg_ms_*`, `pa_*`, `fts`, `tri`) في كل إقلاع (`migrations.dart:679-685`)؛ وكتابة `metadata` (`hlc_state`) عند كل `hlc.tick()`؛ وإعادة فهرسة FTS عند `ON CONFLICT DO UPDATE` حتى لو لم يتغير الاسم؛ وبتر `TRIM()` في `refreshStaleSql` (`patient_activity_sql.dart:154-160`).
  5. **كلفة المستودعات والترقيم**: `upsertLocal` (`base_repository.dart:793-868`) يقرأ الصف 4 مرات؛ `bulkUpsert` (`local_db.dart:240-247`) لا يعيد استخدام Prepared Statements؛ `_settingsStamp` (`settings_repository.dart:80-88`) يستخدم `total_changes()` على كامل الاتصال فتُبطَل ذواكر الإعدادات مع كل كتابة مريض أو سجل؛ و`patients_tab.dart:282-285,391-394` يبطل keyset عبر `limit: offset + limit` ثم `.skip(offset)`.

### ب. قاعدة Supabase / PostgreSQL الحية
- **تضخم الأقسام والفهارس**: جدول `sync_rows` مقسّم `HASH(user_id)` إلى 64 قسماً (`sync_rows_p0..p63`)، ولكل قسم 17 فهرساً (**1,088 فهرساً إجمالياً**)، وقد رصد `get_advisors` **834 فهرساً غير مستخدم**، ما يثقل `INSERT/UPDATE` في `apply_changes`.
- **تعطل الفهارس في `0132`**: إثبات `EXPLAIN` على القسم `p21` (115,159 صفاً):
  - `(payload ->> 'date') >= '2026-10' COLLATE "C"` -> يستخدم `dm_idx` فقط بـ `user_id` و`entity` أو `rim_idx` ويفلتر التاريخ يدوياً، بينما إزالة `COLLATE "C"` (أو بناء فهرس `COLLATE "C"`) تُفعّل `idx_sync_rows_user_entity_date` فوراً!
  - `(payload ->> 'incomeDate') >= '2026-10' COLLATE "C"` -> `Index Scan using sync_rows_p21_ldl_idx` بتكلفة **`12447.77`** (يمسح كل صفوف المستخدم!) مقابل `substr(incomeDate, 1, 7) = '2026-10'` عبر `rim_idx` بتكلفة **`247.97`** (أسرع ×50 حتى عند 115k!).

### ج. مقترحات SQL الدقيقة (للمراجعة — غير منفذة)

#### 1. Keyset Pagination حقيقي في SQLite (`patients_repository.dart` / `patients_tab.dart`)
```sql
-- استبدال limit: offset + limit ثم .skip(offset) في Dart بـ Keyset Cursor حقيقي O(log N + 20)
SELECT pa.name AS nm, pa.act
FROM patient_activity pa
INNER JOIN patients p
  ON TRIM(p.name) = pa.name AND p._deleted = 0
WHERE pa.clinic = ?1
  AND (
    ?2 IS NULL
    OR pa.act < ?2
    OR (pa.act = ?2 AND pa.name > ?3)
  )
GROUP BY pa.name, pa.act
ORDER BY pa.act DESC, pa.name ASC
LIMIT ?4; -- دائماً 20 (أو 21 لمعرفة hasMore)
```

#### 2. فهارس مركبة ومغطية في SQLite (تتجنب لمس `data` المشفّرة)
```sql
-- إزالة الفهرس المكرر واستبدال الفهارس غير المحروسة
DROP INDEX IF EXISTS idx_records_income_date;
DROP INDEX IF EXISTS idx_records_jincome;
CREATE INDEX IF NOT EXISTS idx_records_jincome_live
  ON records(json_extract(data, '$.incomeDate'), date, id)
  WHERE _deleted = 0 AND json_valid(data) AND json_extract(data, '$.incomeDate') IS NOT NULL;

DROP INDEX IF EXISTS idx_debts_data_date;
CREATE INDEX IF NOT EXISTS idx_debts_data_date_live
  ON debts(status, CASE WHEN json_valid(data) THEN json_extract(data, '$.date') END, remaining)
  WHERE _deleted = 0;

-- فهرس مركب للرواتب والمسحوبات
CREATE INDEX IF NOT EXISTS idx_expenses_emp_cat_date_live
  ON expenses(employee_id, category, date, amount)
  WHERE _deleted = 0;

-- فهارس تغطية (Covering Indexes) للقراءات الساخنة دون قراءة عمود data:
CREATE INDEX IF NOT EXISTS idx_debts_open_covering
  ON debts(status, id, remaining, patient_name, clinic_id)
  WHERE _deleted = 0 AND IFNULL(status, '') <> 'paid';

CREATE INDEX IF NOT EXISTS idx_records_live_date_cover
  ON records(date, id, clinic_id, patient_id, patient_name, payment, debtId)
  WHERE _deleted = 0;

CREATE INDEX IF NOT EXISTS idx_expenses_live_date_cover
  ON expenses(date, clinic_id, category, employee_id, amount)
  WHERE _deleted = 0;

CREATE INDEX IF NOT EXISTS idx_pros_live_date_cover
  ON prosthetics(date, id, clinic_id, patient_id, patient_name)
  WHERE _deleted = 0;

CREATE INDEX IF NOT EXISTS idx_patients_live_name_clinic
  ON patients(name, clinic_id, id)
  WHERE _deleted = 0;
```

#### 3. إصلاح فهارس وتجهيزات SQLite وأمان `VACUUM` على FTS
```sql
-- PRAGMAs التشغيل والـ Worker Isolate (في bootstrap.dart وblob_vault.dart):
PRAGMA busy_timeout = 5000;
PRAGMA temp_store = MEMORY;
PRAGMA synchronous = NORMAL; -- مع خيار إبقائها FULL لملفات مالية حرجة عند انقطاع الكهرباء المتكرر
PRAGMA wal_autocheckpoint = 1000;

-- في blob_vault.dart أيضاً:
PRAGMA cipher_compatibility = 4;

-- ربط FTS5 / Trigram بـ pid بدل rowid العائم لتأمين VACUUM ومنع إعادة الفهرسة بلا تغيير:
DROP TRIGGER IF EXISTS patients_tri_au;
CREATE TRIGGER IF NOT EXISTS patients_tri_au
AFTER UPDATE OF name, id ON patients
WHEN NEW.name IS NOT OLD.name OR NEW.id IS NOT OLD.id
BEGIN
  DELETE FROM patients_tri WHERE pid = OLD.id;
  INSERT INTO patients_tri(pid, norm) VALUES (NEW.id, /* arNormSql(new.name) */);
END;

-- الاستعلام عبر pid مع PK جدول patients بدل f.rowid = p.rowid:
SELECT p.*
FROM patients p
WHERE p._deleted = 0
  AND p.id IN (SELECT pid FROM patients_tri WHERE norm MATCH ?1 LIMIT 60);
```

#### 4. فهارس PostgreSQL المتوافقة مع `COLLATE "C"` وتصحيح `0132` و`0110`
```sql
-- 1) فهرسا التواريخ بـ COLLATE "C" الصريح (بنمط 0125/0125b: ON ONLY + CONCURRENTLY لكل شريحة + ATTACH)
CREATE INDEX IF NOT EXISTS idx_sync_rows_user_entity_date_c
  ON ONLY public.sync_rows
  USING btree (user_id, entity, ((payload ->> 'date') COLLATE "C"), id)
  WHERE NOT _deleted AND (payload ->> 'date') IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_sync_rows_records_incomedate_c
  ON ONLY public.sync_rows
  USING btree (user_id, ((payload ->> 'incomeDate') COLLATE "C"), id)
  WHERE entity = 'records' AND NOT _deleted AND (payload ->> 'incomeDate') IS NOT NULL;

-- 2) فهرس B-tree السريع للبحث ببادئة رقم الملف (يطابق upper(btrim(...)) في search_patients_v2)
CREATE INDEX IF NOT EXISTS idx_sync_rows_pat_file_prefix_c
  ON ONLY public.sync_rows
  USING btree (user_id, (upper(btrim(coalesce(payload ->> 'file_code', ''))) COLLATE "C") text_pattern_ops, id)
  WHERE entity = 'patients' AND NOT _deleted;

-- 3) فهرس trigram مقيّد بالمستخدم (بعد تفعيل btree_gin إن استمر التوسع لـ 10M)
-- يستعمل user_id لتجنب مسح GIN لكل المستأجرين عند استعلامات منخفضة الانتقائية:
-- (متوافق مع tool/perf/optional_0116_patients_name_trgm_user.sql)
```

#### 5. Bounded LRU Cache & Incremental Loading
- استبدال `SettingsRepository._settingsStamp` المعتمد على `total_changes()` بعدّاد إصدار محلي `_settingsVersion` يزداد فقط عند كتابة `settings`.
- تغليف مخبآت المزودات (`clinicPageRowsProvider`, `clinicsPageRowsProvider`, `patientProfileCache`) بـ `LinkedHashMap` LRU محدود (`maxPagesPerClinic = 5`, `maxProfiles = 200`, `maxMonths = 24`) بدل الاحتفاظ غير المحدود في `Provider.family`؛ واستخدام `autoDispose` لنوافذ البحث والصفحات غير المعروضة.
- إنشاء Worker Isolate دائم بـ WAL لتنفيذ `ensurePatientActivityBuilt()`، `mergePage()`، `LocalWindowEvictor`، والتجميعات المالية دون تجميد UI Isolate.

---

## 9. Flutter UI Assessment

1. **قائمة المرضى (`patients_tab.dart`, `records_desktop.dart`)**:
   - الترقيم الحالي يعرض 20 بطاقة في البداية ويجلب 20 إضافية قبل نهاية التمرير بـ `600px`، ولكنه يرسل إلى المستودع `limit: offset + limit` ثم `.skip(offset)` في Dart، ما يعني أن الصفحة رقم 50 تعيد فك وترتيب 1,000 صف.
   - مزودات `clinicPageRowsProvider` و`clinicsPageRowsProvider` و`clinicRowsProvider` ليست `autoDispose`، و`AppShellScreen` و`DesktopShell` يدمران حالة التبويب (`_listCtl`, `_pageOffset`) عند الانتقال لأنها تستبدل الشجرة بـ `switch (active)` دون `PageStorageKey` أو `AutomaticKeepAliveClientMixin`.
   - في `_ClinicsLanding`, تستخدم القائمة `ListView(children: [...])` غير افتراضية، وعند غياب نتائج كافية أو استعلام قصير `< 2` حرف في `buildLandingSearchMap` يرجع السطر `patients_tab.dart:759` إلى `patientMapProvider` الذي يقرأ `records` + `prosthetics` + `debts` بالكامل!
2. **القوائم الأخرى**:
   - `ExpensePagedList` (`expense_paged_list.dart:28,197`) هو النموذج الصحيح في المشروع: SQL keyset حقيقي (`ExpenseCursor`) + `ListView.builder` + debounce 300ms + حارس `_loadingMore`.
   - `DesktopDataTable` (`desktop_table.dart`) تستخدم `ListView.builder(itemExtent: rowHeight)` و`RepaintBoundary` و`ValueNotifier` للتأشير (ممتاز)، لكن `_filtered` يعيد الفلترة والفرز داخل `build()`.
   - `LabsTab` (`labs_tab.dart:121-197`) و`AppointmentsTab` (`appointments_tab.dart:1176,1456,1572`) تستخدمان `ListView(children: [...])` غير افتراضية، مع غياب debounce في بحث المعامل (`labs_tab.dart:155,360`).
3. **إعادة البناء والرسم (`Rendering & Rebuilds`)**:
   - `AppShellScreen.build` (`app_shell.dart:404-463`) يراقب `syncUiProvider` و`pendingXrayUploadsProvider` ويعيد جدولة 6 `addPostFrameCallback`s مع كل بناء صدفة.
   - `_ClassicSpringTabBar` (`app_shell.dart:1299-1302`) يرسم `BackdropFilter(sigmaX: 20, sigmaY: 20)` فوق قوائم التمرير في الوضع الفاتح الكلاسيكي (كلفة GPU/Raster ثقيلة في كل إطار تمرير على أندرويد).
   - `_GlassTabBar` (`app_shell.dart:941-953`) ينشئ ويدمر `TextPainter`s داخل `LayoutBuilder` كل بناء.
   - `PulseCountBadge` (`finance_screen.dart:267-341`) يشغل حركة `AnimationController.repeat` مستمرة للظل دون `RepaintBoundary`.
   - `PostLoginGate._resolveNewAccount` (`post_login_gate.dart:707`) يرفع `configRevProvider` كل `250ms` دون التحقق من تغير القيمة، فيسبب 4 عمليات إعادة بناء كاملة للشجرة بالثانية أثناء انتظار التمهيد!
   - 5 استخدامات فقط لـ `RepaintBoundary` في كل `lib/`، مع وجود `shrinkWrap: true` في 12 موضعاً (منها `GridView.count` و`ListView` داخل `patient_profile_screen.dart` و`_ExpandedCards` في `records_desktop.dart`) و`IntrinsicHeight` في `profits_tables.dart:958`.

**استراتيجية تقليل Rebuilds دون تعقيد غير ضروري**:
1. فصل مراقبة `syncUiProvider` و`pendingXrayUploadsProvider` و`bootstrapProgressProvider` في widgets ورقية صغيرة (`Consumer` + `select()`) بدل مراقبتها في `AppShellScreen.build`.
2. نقل الـ 5 مهاجرات (`_maybeMigrate*`) من `AppShellScreen.build` إلى عملية تهيئة واحدة عند تسجيل الدخول/الإقلاع.
3. منع رفع `configRevProvider` في `PostLoginGate` إلا عند وجود صف جديد في القاعدة فعلاً.
4. إحاطة `PulseCountBadge` وعناصر القوائم الثابتة بـ `RepaintBoundary`، وإزالة `BackdropFilter(sigma: 20)` من الشريط الطافي على Android الضعيف أو حصره في سطح غير متحرك، وتحويل `LabsTab` و`AppointmentsTab` و`PatientProfileScreen` لـ `CustomScrollView` + `SliverList`/`SliverGrid` بدل `shrinkWrap: true` و`ListView(children:)`.

---

## 10. Search Assessment (المحلي والسحابي وتطبيع العربية)

### أ. مقارنة التطبيع الحالي والفجوات
| الطبقة والدالة | الملف والأسطر | طي الهمزات/التاء/الياء | إزالة التشكيل | إزالة التطويل `ـ` | توحيد المسافات الداخلية | حفظ الاسم الأصلي |
|---|---|---|---|---|---|---|
| `arNorm` / `arNormSql` (SQLite FTS/Tri) | `ar_normalize.dart:39-73`, `schema_sql.dart:529` | نعم (`أإآٱ->ا`, `ة->ه`, `ىئ->ي`, `ؤ->و`) | نعم | **لا** ❌ | **لا** ❌ | نعم (`patients.name` لا يُمس) |
| `normAr` (Dart `fuzzyMatch`) | `ar_normalize.dart:78-99` | نعم | نعم (بلا `trim`) | **لا** ❌ | **لا** ❌ | نعم |
| `normalizeSearchName` / PG `norm_name` | `normalize.dart:61-73`, `0110:57` | نعم | نعم (`_trimSpaces`) | **نعم** ✅ | **لا** ❌ | نعم (`payload->>'name'`) |
| `RecentPatientNameField` | `recent_patient_name_field.dart:54` | **لا** ❌ | **لا** ❌ | **لا** ❌ | **لا** ❌ | نعم |

### ب. تحليل البحث السحابي والمحلي وحد الـ 20 نتيجة
1. **البحث المحلي**:
   - يستخدم `patients_tri` (`tokenize='trigram'`) للأسماء `>= 3` أحرف، ويرتد إلى `instr(norm, ?)` للـ `1-2` حرف (`patients_repository.dart:245-274`)، بينما مطابقة مسافة التحرير (`fuzzyMatchN`, `appointments_logic.dart:271-327`) تعمل في Dart.
   - **حد الـ 20 غير موحد**: `_ClinicsLanding` يقف عند `15` (`kLandingLimit`)، وبحث `scoped_list_rows.dart:300-352` يعيد `40..80+` بطاقة، و`EntrySuggestIndex` يعيد `8` بلا debounce، و`RecentPatientNameField` يعيد `10` بلا تطبيع ولا debounce.
2. **البحث السحابي (`search_patients_v2` في `0110_search_patients_v2.sql`)**:
   - يدعم `PatientSearchSession` (`patient_search_session.dart:96-97`) مع `debounce = 300ms` ورمز إلغاء منطقي `int _token` وحد `pageSize = 20` (يطلب `21` لمعرفة `hasMore`).
   - **العلل المثبتة في `0110`**:
     - البحث برقم الملف يستعمل `upper(...)` ضد فهرس `lower(...)` (تجاهل الفهرس).
     - CTE `hits` لا يملك سقفاً داخلياً فيجمع آلاف الصفوف لأسماء شائعة (`محمد`، `أحمد`) مع كامل `payload` `jsonb` قبل الترتيب؛ واستعلامات الحرفين (`qlen = 2`) تتجاوز قوة `pg_trgm` ثلاثي الحروف.
     - الترتيب الخارجي `(r.r_bucket, r.nn COLLATE "C", r.h_id COLLATE "C")` يدمر ترتيب الصلة `similarity DESC` في الدلو 3 (`fuzzy`).
     - معالجة `supabase_transport.dart` لا تُلغي طلب الـ HTTP الطائر فعلياً عند كتابة حرف جديد (تكتفي بتجاهل النتيجة عبر `_token`، ما قد يراكم اتصالات شبكة متزامنة في بطء الشبكة).
3. **التصميم الموصى به**:
   - **تطبيع موحد للبحث فقط (دون تغيير الاسم المخزون)**: تحديث `arNormSql`/`arNorm`/`normAr`/`norm_name` (مع إعادة بناء فهارس FTS وtrigram في نافذة ترقية) لإزالة التطويل `ـ` وتوحيد المسافات المتكررة (`regexp_replace(..., '\s+', ' ', 'g')` في Postgres وتكافؤها في Dart)، وتطبيق `normalizeSearchName` داخل `RecentPatientNameField`.
   - **البحث السحابي بـ 20 اقتراحاً كحد أقصى**: استبدال `hits` المنفردة بـ `UNION ALL` بأربع مراحل مفهرسة ومحدودة (exact `LIMIT 20`, prefix `LIMIT 20`, file_code `LIMIT 20` عبر فهرس B-tree `text_pattern_ops`, ثم `fuzzy` `LIMIT 20` مرتبة بـ `similarity DESC` داخل الدلو 3)، مع تمرير `Abort/Cancel` لطلبات HTTP عند تجاوز المهلة أو تغير الاستعلام في `PatientSearchSession` وفرض حد 20 موحد لنتائج الاقتراح.


---

## 11. Financial Integrity Assessment

يمثّل المسار المالي العمود الأشد حساسيةً في Dentshine: فأي خطأ تقريب، أو فقدان تحديث في الأقساط، أو تباين بين SQLite و`money_month_snapshots`، ينعكس مباشرةً على حصص الأطباء ومستحقات المعامل وإقفال الخزينة. وقد كشف التدقيق أن المعمارية المالية الحالية تجمع بين **أفكارٍ صحيحة غير مكتملة التنفيذ** و**سباقات/كسور ذرية مثبتة** (`PROV-01`..`PROV-06`).

### أ. تقييم مسار المال من الحفظ إلى اللقطات والتقارير
1. **سباق تسميم لقطات المال السحابية (`PROV-01`) وبطء `compute_money_month` (`PROV-06`)**:
   - في `uploadMoneySnapshots` (`lib/features/finance/money_snapshot_sync.dart:303-366`), تُلتقط قائمة الأشهر القذرة (`dirty`) مرةً واحدة في البداية قبل سلسلة `await` للشبكة و`_yield()`. أي تعديل محلي لصفٍ قائم أثناء الانتظار لا يغيّر `liveCount` في البصمة، لكنه يغيّر محتوى `buildMonth(m, pct)` الذي يُرفع إلى `money_month_snapshots` تحت البصمة القديمة `expectedFp`.
   - في المقابل، يستدعي `fetchServerCalcMonths` (`money_snapshot_sync.dart:735-778`) لكل شهرٍ على حدة `fp0` ثم `computeMoneyMonth` ثم `fp1` ثم `upsertMoneySnapshots` (دورة شبكة تسلسلية لكل شهر)، وحين تعثّرت دالة الخادم `0132_money_month_compute.sql` بزمن `~21ث/شهر` بسبب `COLLATE "C"` (المُثبت بـ `EXPLAIN` الحي) وتكرار `money_month_core` حتى 3 مرات، عُطّلت ميزة `serverMoneyCalcEnabled` افتراضياً في `a2a693f9` (`money_snapshot_sync.dart:466-473`).
2. **فساد نصيب الطبيب في الديون وتعارضات `mergeIntentRow` (`PROV-02`)**:
   - في `payDebtInstallment` (`lib/features/finance/debt_actions.dart:210-213`), يُحسب `doctorEarned` تراكمياً على صف الدين (`jsNumOr0(debt['doctorEarned']) + dProfit`), لكن `recomputeDebts` (`lib/data/sync/merge/recompute.dart:60-96`) لا يعيد اشتقاقه من الأقساط أو سجلات الدفعات؛ وتُستدعى `recomputeDebts(debt)` عند `285` **قبل** `repos.debts.upsertLocal(merged, base: base)` (`286`).
   - عند الدمج عبر `mergeIntentRow` (`lib/data/repositories/intent_row_merge.dart:91-95`), تُدمج مصفوفة `installments` بالمعرّف ثم تُنسخ القيم الإجمالية (`paidAmount`, `remaining`, `status`, `labPaid`) من `incoming` (ما قبل الدمج) فوق النتيجة، دون استدعاء `recomputeDebts` بعد الدمج. كما تغفل `editDebt` (`debt_actions.dart:337`, وبلا حارس `total < paidAmount` في `319-344`) و`forgiveDebt` (`400`) و`updateRecAmount` (`lib/features/patients/profile_actions.dart:78,96`) تمرير `base:`.
3. **غياب الذرية (`BEGIN` مقابل `BEGIN IMMEDIATE`) ومخاطر الحذف التعاقبي (`PROV-03`)**:
   - تغلّف `LocalDb.transaction` (`lib/data/db/local_db.dart:127-160`) المعاملات الخارجية بـ `BEGIN` المرجأ (`line 131`) لا `BEGIN IMMEDIATE`؛ ورغم عمله على اتصال وحيد الآن، فإن إدخال Worker Isolate بـ WAL يفرض استخدام `BEGIN IMMEDIATE` لمنع أخطاء ترقية القفل (`SQLITE_BUSY`) منتصف المعاملة.
   - الأخطر عملياً أن `deleteEntryCascade` (`lib/features/patients/profile_actions.dart:111-271`) ينفذ عمليات حذف/تحديث عبر `records` و`debts` و`prosthetics` خارج `transaction()`, ويزيل القسط بـ `insts.removeAt(idx)` (`240`) بدل شاهد قبر `{_deleted: 1}` مع تجاهل `base:` (`242`). كما يفصل `AddRecordScreen._save` (`lib/features/records/add_record_screen.dart:1288-1295`) حفظ النسخة المعدلة عن حذف القديمة؛ وكذلك `salaries_section.dart:924-929` و`_deleteRowAnalyses` (`lib/features/records/daily_income_screen.dart:769-810`) غير مغلّفة بمعاملة واحدة؛ و`updateRecAmount` (`profile_actions.dart:31-98`) يعدل قيمة السجل دون مزامنة الدين المرتبط.
4. **دقة العملات وبتر الكسور والانحراف العائم (`PROV-04`, `PROV-05`)**:
   - **العملات ثلاثية المنازل**: العملة الافتراضية `'د.ل'` (`daily_income_screen.dart:1230,1425`) تستخدم 3 منازل (1000 درهم)، بينما يثبّت `lib/core/money.dart:31` معامل `kMinorPerUnit = 100`. وبالتوازي تبتر شاشات تعديل الديون والتحاليل الرقم إلى `0` منازل عبر `originalTotal.toStringAsFixed(0)` (`lib/features/finance/debts_section.dart:1083`, `lib/features/desktop/screens/debts_desktop.dart:490`, `lib/features/finance/analyses_registry.dart:1196`).
   - **انحراف العائم وأخطاء المنطق**: بقاء `jsRound` (`0` منازل) في `recomputeProsthetics` (`recompute.dart:37`) مقابل منزلتين في `record_saver.dart`؛ إكراه `resolveDoctorPct` (`lib/data/rates/rate_snapshot.dart:125`) لقيمة `doctorPct: 0` إلى `50%` عبر `jsOr(config['doctorPct'], 50)`؛ احتساب صفوف التحاليل (`isAnalysis`) خطأً في فحص `_hasFrozenPct` فترفع `usesFallback = 1` (`lib/features/finance/money_snapshots.dart:424-433` و`0132:502-527`)؛ جمع بـ `double`/`REAL` في `month_stats.dart`, `profits_logic.dart`, `treasury_logic.dart`, `home_logic.dart`, `statement_section.dart:933`, و`expenses_repository.dart:159` مع `float8` في `0132`؛ وإسقاط الأرقام العربية الشرقية `'١٥٠٠'` إلى `0` عند استخدام `tryParse` بدل `jsNumOr0` في `analyses_filter.dart:86,127`, `expense_list_section.dart:31,195`, و`salaries_section.dart:47`.
5. **القراءات الخام مقابل الجداول التلخيصية وسجل التدقيق**:
   - ما زالت شاشة الأرباح الشهرية (`lib/features/finance/profits_section.dart:203`, `lib/features/desktop/screens/profits_desktop.dart:228`) والخزينة وكشف الحساب تقرأ الجداول الشهرية الخام؛ والتقرير السنوي يرتد كلياً إلى `rangeMoneyTablesProvider` عند وجود أي شهر غير مجمّع (`profits_section.dart:191-193`).
   - توثّق `money_coverage_banner.dart:26-27` أن الطباعة أثناء نقص التغطية تطبع الأرقام المؤقتة كما هي.
   - سجل التدقيق غير القابل للتعديل (`lib/data/audit/audit_trail.dart`, المدفوع لـ Postgres عبر `0026`) مسجّل في القراءة والحذف (`AuditAction.editRecord`, `deleteRecord`, `unlock`) لكنه غير مربوط في مسارات إنشاء السجلات و`debt_actions.dart`.

### ب. التصميم الموصى به للنزاهة المالية والمطابقة
1. **أعداد صحيحة بالوحدة الصغرى الواعية بالعملة (`Integer Minor Units`)**: توسيع `money.dart` ليدعم `minorScaleForCurrency(currency)` (`1000` للعملات ثلاثية المنازل مثل `'د.ل'`، و`100` للعملات الثنائية)، مع تخزين `amount_minor INTEGER` و`currency_scale` وإبقاء الحقول النصية/العشرية القديمة للتوافق الرجعي (انظر القسم 17).
2. **معاملات ذرية (`BEGIN IMMEDIATE`) وشواهد أقساط**: حصر جميع مسارات `deleteEntryCascade` و`AddRecordScreen._save` و`debt_actions` و`salaries_section` داخل `LocalDb.transaction(immediate: true)`، وتمرير `base:` في كل تحديث، واستبدال `removeAt` بشاهد قبر `{id, _deleted: 1, _deletedAtSeq}`، وتضمين `docAmount` داخل كل عنصر قسط لتعيد `recomputeDebts` حساب `doctorEarned` دائماً بعد الدمج.
3. **الخدمة من الملخصات (`money_snapshots`) + مطابقة حتمية**:
   - تفعيل مسار القراءة التلخيصية في الأرباح الشهرية (مع ارتدادٍ محسوبٍ فقط إذا `stale == 1` ولم يُحدَّث بعد) وإصلاح `0132` (`COLLATE "C"` + مسح أحادي `single-pass`) ليعود `serverMoneyCalcEnabled` سريعاً (`< 200ms`).
   - فرض أداة/اختبار **مطابقة مالية حتمية (Reconciliation Invariant)**: لكل عيادة وشهر ونوع (`clinic`, `month`, `doctorPct`):
     $$\sum \text{Raw Rows (Integer Minor Units)} \equiv \sum \text{Local } money\_snapshots \equiv \sum \text{Cloud } money\_month\_snapshots$$
     مع تسجيل كل عملية إنشاء/تعديل/حذف دين أو سجل في `audit_trail.dart`.

---

## 12. Sync Assessment (المزامنة على الواجهة مقابل الخلفية واستراتيجيات المليون)

تعمل آلية المزامنة حالياً بـ HLC ومفاتيح idempotency (`opId`) عبر `apply_changes` و`pull_changes_v2` و`bootstrap_window`؛ وهي متانة تصميمية مهمة. إلا أن تشغيلها الكامل على **Main Isolate** إضافةً إلى ثغرات تعاقدية محددة (`PROV-07`, `RISK-01`, `RISK-02`) تعرقل صمودها عند مليون إلى 5 ملايين سجل.

### أ. فحص المزامنة الحية ومشكلاتها المثبتة
1. **استحواذ المزامنة والأرشفة على Main Isolate**:
   - تنفذ `mergePage`, `backfillPulledRows`, `ColdArchive` (ضغط وفك `gzip`), `LocalWindowEvictor`, و`RetentionSweeper` (`VACUUM`) كلياً على خيط الواجهة الرئيسي. المكونات الوحيدة المعزولة بـ `compute()` هي `compressXray` و`buildXrayZip`. وقد أثبت `m472_first_sync_probe` زمن دمج `307–367ms` لكل 1,000 صف (ما يعادل ~6 دقائق متصلة من عمل الواجهة عند تمهيد 1M صف لو حُملت كلها).
2. **الأخطاء المثبتة في دورة الدفع والسحب والدمج (`PROV-07`)**:
   - **طمس عداد الدمج (`engine.dart:351`)**: `merged = pl.merged;` بعد التمهيد يمحو عدد الصفوف المدموجة إن سحبت `pullOnce` اللاحقة `0` صفوف، فيتعطل إطلاق `_notifyProjection` (`439`) ولا تُحدَّث الواجهة.
   - **مهلة غير ملغية وإغلاق بلا انتظار (`engine.dart:254-256, 502-512`)**: `Future.timeout(20s)` لا يلغي نداء HTTP ذي مهلة `30s` في `SupabaseTransport`، و`stopEngine()` لا ينتظر انتهاء الدورة الجارية.
   - **فقدان تعديلات `xrays` صامتاً (`xrays_repository.dart:82-137, 209`)**: `markUploaded` و`_setDataKey` (`setBytes`/`setName`) ترفع `_dirty = 1` دون تدوير `_hlc`؛ وعند الدفع يولد `buildOp` نفس `opId`، فيرفض الخادم العملية كـ `skipped: true` في `applied_ops` ويمسح العميل `_dirty = 0` (`push.dart:297-306`) فتضيع التعديلات نهائياً! كما أن `addXray` (`209`) تستدعي `upsert` بدل `upsertLocal` (بلا `_dirty` أو `_hlc`).
   - **خلط الوحدات في `runCompaction` (`lib/data/sync/merge/compaction.dart:72-105`)**: يقارن `compactRowDomain` أفق `horizon` المأخوذ من `min(device_sync_state.cursor_txid)` مع `_birthSeq` المخزنة بوحدة `server_seq`! وبما أن `txid` و`server_seq` متسلسلتان مستقلتان تماماً، إما أن يتعطل تقليم شواهد القبر (تضخم صفوف الديون) أو تُقلَّم شواهد قبل أوانها (خطر عودة قسط محذوف عند مزامنة جهاز متأخر).
   - **موت `_fmeta` على مستوى الصفوف (`merge_engine.dart:383-391`)**: فرع `case 'scalar'` في `mergeNode` يتجاهل `ctx.leafDecision()` تماماً؛ وعليه فإن تخزين `_fmeta` لكل الحقول في كل عملية كتابة (بصرف النظر عن `app.config`) يضاعف حجم JSONB في SQLite وPostgres بلا أي أثر في الدمج!
   - **ثغرة `bootstrap_window` (`0127`/`0130`)**: لا تجلب مرحلة النوافذ جدول `xrays` وتكتب مع ذلك `cursorKey = high_water` (`window_bootstrap.dart:207`)، مما يحجب صور الأشعة الموجودة قبل لحظة التمهيد عن الأجهزة الجديدة.
   - **عقوبة `429` وتعارض نافذة الأجهزة**: غياب HTTP `429` عن `_isTransient` (`push.dart:370-384`) يسقط الصفوف في حجر `maxAttempts = 8`؛ وفارق مهلة الأجهزة النشطة بين `30 days` (`0126_sync_read_rpcs_v2.sql:365-367` في `pull_changes_v2`) و`180 days` (`0080:80`) قد يسمح بتقليم شواهد قبل عودة جهاز متأخر لشهرين.
3. **اختناقات الخادم في `apply_changes` و`pull_changes_v2` (`PROV-12`, `RISK-01`)**:
   - تستعلم `apply_changes` (`0123`) الصف الحالي `SELECT * INTO cur` مرتين + `SELECT * INTO fin` مرةً ثالثة، وتراكم المصفوفة بـ `results || ...` ($O(N^2)$) مع تحديث **17 فهرساً** على القسم (`1,088` فهرساً عبر 64 قسماً).
   - للعضو (`member`), تطبق `pull_changes_v2` (`0126`) فلتر `can_see_row` فوق تيار المالك كاملاً، ما قد يفحص عشرات الآلاف من صفوف المالك قبل العثور على 500 صف للعيادة المعيّنة.

### ب. معمارية المزامنة المقترحة لملايين السجلات
1. **نقل المزامنة والتجميع لـ Worker Isolate دائم**: كما أثبت اختبار الجدوى `test/perf/g3_isolate_probe.dart` (اتصال SQLCipher ثانٍ بالـ `encryptionKey` نفسه تحت `WAL` + `busy_timeout = 5000`), يتولى Worker Isolate عمليات `mergePage` و`backfillPulledRows` و`runCompaction` و`LocalWindowEvictor` و`ensurePatientActivityBuilt()` ويرسل نبضة مجمّعة واحدة للواجهة بعد `COMMIT`.
2. **دفع وسحب محدودا الدفعة مع Checkpoint آمن**:
   - **Push**: حصر الدفعة بـ `<= 200` عملية **أو** `<= 512 KB` حمولة (منع تضخم JSONB عند الصفوف الكبيرة)، وتفعيل تسلسل حقيقي يمنع تداخل دورتين عبر `http.Client.close()` عند الإلغاء، مع استثناء `429` ودعم `Retry-After` + backoff أسي مع jitter.
   - **Pull**: تمرير `after: (lastTxid, lastSeq)` مع قيد لقطة خادمي متوافق مع `pg_snapshot_xmin` لضمان عدم تخطي معاملات طويلة، وحفظ نقطة الاستئناف `PullResume` داخل نفس معاملة SQLite مع الصفوف المدموجة (منع فقدان أي صفحة عند انقطاع الكهرباء).
3. **إصلاح الحقول الميتة والعقود**: استعادة تحديث `_hlc` في `XraysRepository` (بما فيها `addXray` عبر `upsertLocal`)، فصل `server_seq` عن `txid` في `compaction_horizon`، إضافة مرحلة metadata خفيفة لـ `xrays` (دون `thumbnail_data`) في `bootstrap_window`، وبناء فهرس جزئي `(user_id, clinic_id, txid, server_seq)` لتحجيم مسح أعضاء العيادات.

---

## 13. R2 Assessment (صور الأشعة والاستهلاك والذاكرة)

تُخزَّن صور الأشعة (مصفوفة بيانات وصفية في `xrays`، وخزنة مشفرة محلياً في `EncryptedBlobVault`، وكائنات في Cloudflare R2 عبر `dental-xray-worker.js`). الفحص أثبت 5 ثغرات تستهلك الذاكرة وعرض الحزمة (`PROV-09`):

| نقطة الفحص | الوضع الفعلي المثبت | الأثر عند التوسع (آلاف الصور / أندرويد متوسط) |
|---|---|---|
| **توليد وخدمة المصغّرات (`?v=thumb`)** | `dental-xray-worker.js:304-317` يتجاهل `?v=thumb` تماماً ويعيد الصورة الكاملة من `XRAY_BUCKET.get(key)`. وحتى محلياً في `XrayThumbRestorer._restore` (`xray_pipeline.dart:451`) يُكتب `thumb = full;` بلا تصغير! | تنزيل `1–5 MB` لكل مصغرة `52×52px` عند فتح ملف المريض، واستنزاف باقة العيادة وخزنة الهاتف. |
| **استهلاك ذاكرة Flutter وفك التشفير** | صفر استخدام لـ `ResizeImage` أو `cacheWidth` أو `cacheHeight` أو `precacheImage` في `lib/`. و`xray_section.dart:878-891` يعرض الصور داخل **`Wrap`** (بلا virtualization) ويحفظ `_thumbCache` حتى 120 صورة كاملة البكسلات (`2000×1500` RGBA ≈ `12 MB` لكل صورة!). | فك تشفير 20–40 صورة في شاشة المريض الواحدة يقفز بذاكرة GPU/ImageCache بمئات الميجابايت ويسبب OOM على Android 3–4 GB RAM. |
| **عارض الصورة الكاملة (`XrayViewerScreen`)** | `xray_viewer.dart:441-445` و`xray_store.dart:515-516` يقرآن محلياً فقط (`fullImageBytes` -> `vault` -> `thumb` -> `'لا صورة'`) ولا يجلبان النسخة الكاملة من R2 عند الطلب أبداً! | على جهاز جديد أو بعد استعادة مصغرة، يرى الطبيب صورة منخفضة الدقة أو رسالة `'لا صورة'` رغم وجود الأصل على R2. |
| **التحقق بعد الرفع وإعادة التخطيط والأسماء العربية** | `xray_pipeline.dart:187-209` (`_verify`) يعيد تنزيل الصورة كاملة من R2 للتحقق من نجاح الرفع؛ و`R2Client.upload` يرسل `Uri.encodeComponent(fileName)` بينما العامل ينقّي بـ `safeSegment`، وتقارن `findUploaded` بالاسم الخام (`providers.dart:763-771`)؛ وإعادة التخطيط (`303-330`) تترك `.thumb.jpg` المؤقتة. | مضاعفة استهلاك البيانات عند كل رفع (رفع ثم تنزيل كامل)، فشل تبنّي الملفات العربية بعد انقطاع الرفع، وبقاء مصغرات يتيمة. |
| **أمان وموثوقية العامل (`e13f30aa`)** | العامل يستدعي `rpc/my_membership` عند miss لـ `authCache` (60ث / 500 مدخل) ويرفض بـ `503` (fail-closed) عند أي عطب عابر في Supabase. | توقف معرض الصور كلياً أثناء أي بطء/انقطاع عابر في Supabase رغم توفر R2. |

### استراتيجية R2 وفك التشفير المقترحة
1. **فصل الكائنات على R2 (Original vs Thumbnails)**:
   - تنظيم المفاتيح تحت `${tenantId}/full/<uuid>.webp` (أو `.jpg` مضغوطة حتى ~1600–2000px عند الالتقاط) و`${tenantId}/thumb/<uuid>.jpg` (`<= 240px` على المحور الأطول، حجم مستهدف `15–30 KB` عبر `compute()` أثناء `ingest`).
   - تعديل `dental-xray-worker.js` ليعالج `?v=thumb` بقراءة `${tenantId}/thumb/...` أولاً مع تراجعٍ مضبوط (`Fallback`) إلى `${tenantId}/full/...` مصحوباً بترويسة `X-Thumb-Source: fallback` فقط للصور القديمة غير المهجّرة، وتوليد المصغرة للصور القديمة عند أول استرجاع ورفعها أو حفظها مصغرةً محلياً.
   - استبدال `_verify` القائم على إعادة تنزيل كامل الصورة بالتحقق من `ETag` / `x-sha256` المرجَع في استجابة الرفع `PUT` + التحقق المسبق عبر `findUploaded` الموحّد بدالة `safeSegment` نفسها بين Dart والعامل.
2. **عرض افتراضي + فك تشفير بحجم العرض الفعلي (`ResizeImage` / `cacheWidth`)**:
   - استبدال `Wrap` في `xray_section.dart:878-891` بـ `SliverGrid` أو `GridView.builder` (وهذا مطبق جزئياً في `XrayExplorerScreen` ويلزم تعميمه).
   - تغليف كل `MemoryImage(bytes)` لبلاطة الشبكة بـ `ResizeImage(MemoryImage(bytes), width: (logicalSize * dpr).round())` أو تمرير `cacheWidth` في `Image.memory` (بحد أقصى `2x` من العرض المنطقي للبلاطة) لضمان فك تشفير GPU بمقاس `~104×104px` (~`43 KB` RGBA) بدل `12 MB`!
   - تقييد طابور `XrayThumbRestorer` بمضاعف تزامن أقصى `maxConcurrent = 3` (مقابل طلبات متزامنة مفتوحة عند التمرير السريع)، وإلغاء الطلبات التي تغادر نافذة العرض، وإزالة تخزين `thumbnail_data` Base64 من صفوف `xrays` الجديدة بعد رفعها (الاحتفاظ بالمسار المحلي المعمّى داخل `EncryptedBlobVault` وبسقف LRU).
3. **التحميل الكسول الكامل في العارض (`XrayViewerScreen`) وحالات الفشل**:
   - فتح العارض فوراً بالمصغرة المتاحة إن وُجدت (مكبرةً بسلاسة) مع تشغيل جلب غير متزامن للنسخة الكاملة `${tenantId}/full/...` من R2 وحفظها في `EncryptedBlobVault` ثم التبديل البصري إليها مع إعادة محاولة (Exponential Backoff) لحالات الشبكة المفقودة ورسالة/زر إعادة محاولة واضح عند 404/انقطاع الشبكة.

---

## 14. Android Performance (APK & Runtime & Battery & 60/120 FPS)

> **تنبيه الشفافية القياسية (`BENCH-01`)**: لم تُبنَ حزمة Android Release ولم تُشغَّل قياسات على جهاز Android فعلي (ARM / eMMC) في هذه المراجعة (التزاماً بوضع القراءة فقط وعدم تشغيل `pub get`/البناء). ما يلي هو تحليل ثابت مثبت على الكود وإعدادات البناء، مع الإشارة الواضحة إلى الأجزاء التي تتطلب قياساً عملياً بالأدوات المحددة.

1. **حجم حزمة APK / AAB واعتمادات البناء (`android/app/build.gradle.kts:112-159`)**:
   - يحتوي `buildTypes.release` على توقيع فقط، و**يخلو كلياً من `isMinifyEnabled = true` و`isShrinkResources = true` و`splits { abi { ... } }`**. هذا يعني أن ملف APK منفرداً يحمل جميع المعماريات (`arm64-v8a`, `armeabi-v7a`, `x86_64`) مع كامل المكتبات الأصلية (`libsqlcipher`, `camera`, `flutter_blue_plus`, `mobile_scanner`) دون تقليم R8 لرمز Kotlin/Java غير المستخدم (مع اعتماد `aab` للتوزيع عبر المتجر عند الحاجة أو `--split-per-abi` للتوزيع المباشر).
   - خط أنابيب CI (`.github/workflows/ci.yml:209`) يبني Android بوضع `--debug` فقط؛ أي أن أي كسر ناتج عن R8/ProGuard لاحقاً لن يُكتشف آلياً قبل التفعيل والاختبار.
   - تُشحَن `1.18 MB` من الخطوط في `assets/fonts/` (7 ملفات `.ttf` تشمل `Amiri-Regular.ttf` بحجم `431 KB`) ويجب فحص مساهمتها وتقليم الأصول غير اللازمة عبر `--analyze-size`.
2. **Cold Start وWarm Start وMain Isolate**:
   - **Cold Start**: يمر أول إطار عبر: `HardwareId.resolve()` (`MethodChannel`) -> فتح SQLCipher والتحقق (`PRAGMA cipher_version`, `PRAGMA key`, `PRAGMA cipher_compatibility = 4` مع اشتقاق PBKDF2 بـ 256k دورة افتراضياً) -> هجرات `migrations.dart` التي تسقط وتعيد بناء +27 محفزاً في **كل تشغيل** (`679-685`) -> `PostLoginGate` -> `Timer(2s)` يطلق `ensurePatientActivityBuilt()` المتزامنة على Main Isolate (`main.dart:200-212`).
   - **Warm Start / استئناف سريع**: يتضمن `PostLoginGate._resumeConfiguredSessionFromCache()` (`lib/features/auth/post_login_gate.dart:427-460`) مساراً جيداً يتحقق من التخبئة المحلية للترخيص ويدخل الصدفة قبل نداءات الشبكة. لكن على Main Isolate لا تزال أي قراءة مالية أو فحص `patient_activity` (>5000 صف عند الترقية) تجمّد الإطارات.
3. **استنزاف البطارية والشبكة وعمل الخلفية (`PROV-11`)**:
   - **غياب أي `WidgetsBindingObserver` لإيقاف العمل عند انتقال التطبيق للخلفية (`AppLifecycleState.paused`/`hidden`)** باستثناء فحص خمول القفل:
     - `NetworkStatus` (`lib/data/net/network_status.dart:21-26, 111-115`) يطلق `http.head` دورياً كل **5 ثوانٍ** (عند تعذر الشبكة) إلى **15 ثانية** (عند الاتصال) حتى والتطبيق في الخلفية!
     - `providers.dart:849-850` يجبر سقف خمول المزامنة على `activeCapMs = 60 * 1000` (دقيقة واحدة)، متجاهلاً تفضيل المستخدم (30 دقيقة)، ما يوقظ الراديو والقاعدة باستمرار.
     - `XrayUploadQueue` (`xray_pipeline.dart:477`) و`IdleLockScope` (`idle_lock.dart:178`) يفحصان SQLite كل **30 ثانية**.
     - `IdleLockScope._unlock` (`idle_lock.dart:332-345`) ينفذ **`120,000` دورة PBKDF2-SHA256** على خيط الواجهة مباشرةً (تجميد مئات المللي ثانية).
     - قناة Supabase Realtime WebSocket تظل مفتوحة في الخلفية دون إغلاق/إعادة وصل مضبوطة بدورة الحياة.
4. **رسم الإطارات والذاكرة (`60 FPS / 120 FPS` و`Jank`)**:
   - على شاشات `120 Hz` (ميزانية الإطار `8.33ms`) أو `60 Hz` (`16.67ms`), كل استعلام متزامن في SQLCipher يفك تشفير صفحات 4 KiB على ARM مع `synchronous = FULL` و`temp_store = FILE` يضاعف احتمالية اسقاط الإطارات (`Y0` أثبت أن فك التشفير يشكل 64–66% من زمن القراءة على x64؛ على eMMC ARM الأثر أشد ويحتاج قياساً عملياً).
   - رسم `_ClassicSpringTabBar` عبر `BackdropFilter(sigma: 20)` (`app_shell.dart:1299-1302`) و`PhoneGlassTheme` بـ `sigma: 8` (`phone_glass_theme.dart:301`) يفرض تصيير SaveLayer مكلفاً على GPU فوق القوائم المتحركة؛ إلى جانب إعادة بناء `AppShellScreen` بـ 6 `addPostFrameCallback`s وغياب `RepaintBoundary` حول `PulseCountBadge` وغياب `ResizeImage` في `xrays`.
5. **أدوات القياس المعتمدة للمرحلة التالية على أجهزة فعلية**:
   - `flutter build apk --release --split-per-abi --analyze-size` (أو `--target-platform android-arm64`) لتحليل حجم APK وفصل مساهمات الخطوط والمكتبات الأصلية والرمز.
   - `flutter run --profile` + **Flutter DevTools**: *Performance View / Timeline* (كشف تخطي ميزانية `16.6ms`/`8.3ms` وShader/BackdropFilter SaveLayer), *CPU Profiler* (أثر PBKDF2 وتفكيك JSON وSQLite), *Memory View* (تتبع Heap وImageCache bitmap bytes عند التمرير وفتح الأشعة), و*Flutter Inspector* (*Track Widget Builds* لكشف إعادة بناء الشجرة من `AppShellScreen`).
   - **Android Studio Energy / Network Profiler + System Trace (Perfetto)** على `AppLifecycleState.paused` للتحقق من صفر طلبات دورية في الخلفية، و**`integration_test/`** على أجهزة Android حقيقية (منخفض، متوسط، حديث 120Hz).

---

## 15. Desktop Performance (Windows Desktop x64 فقط)

1. **نطاق المنصات المكتبية المثبت في المستودع**:
   - المنصة المكتبية الوحيدة الموجودة فعلياً في الشجرة هي **Windows x64 (`windows/`)**. لا وجود لدلائل `linux/` أو `macos/` في المستودع (ورغم أن `lib/core/desktop_ui.dart` يتحقق برمجياً من `TargetPlatform.windows/linux/macOS` وأن `hardware_id.dart:106-109` يقرأ `/etc/machine-id` كمسار احتياطي، فهما غير مهيأين للبناء في المستودع الحالي). كما تُعرّف `pubspec.yaml` حزمة `msix_config` بمعمارية `x64`.
2. **إقلاع سطح المكتب (`Desktop Startup`) وأداء SQLite**:
   - في `HardwareId._read` (`lib/core/device/hardware_id.dart:93-105`), يستدعي الإقلاع **`Process.run('reg', ['query', ... 'MachineGuid'])`** — ما يولّد عملية فرعية كاملة `reg.exe` على ويندوز عند البدء (يفضل استبداله بقراءة Registry مباشرة عبر Win32 FFI `RegGetValueW`).
   - يستخدم Win32 `windows/runner/` دالة `ForceRedraw()` بعد أول إطار؛ ويستفيد SQLite x64 عادةً من `AES-NI` وقرص NVMe لتقليل كلفة التشفير و`fsync` مقارنةً بـ ARM/eMMC، **إلا أن التشغيل عند 1M–5M صف مع `patientMapProvider` (3× `getAll()`) وإعادة بناء محفزات SQLite في الإقلاع سيظل يستهلك مئات المللي ثوانٍ إلى ثوانٍ على Main Isolate** (تحتاج قياساً عملياً على Windows في المستودع).
3. **تغيير حجم النافذة والشاشات الكبيرة (`Window Resizing` & `Large Screens`)**:
   - يغلّف `main.dart:265-276` الجذر بـ `MediaQuery` ويمرر `isDesktopUi(context)` (`lib/core/desktop_ui.dart:20-25`) عتبة العرض `>= 1100` داخل `AppShellScreen.build` (`lib/features/shell/app_shell.dart:447`). أي سحب لنافذة Windows عبر عرض `1100px` يهدم كامل `DesktopShell` (`DesktopShell` <-> تخطيط الهاتف) مع فقدان حالة التمرير والصفحة؛ وإبقاء أعلام `CS_HREDRAW | CS_VREDRAW` في نافذة Win32 يزيد إعادة الرسم أثناء السحب، إضافةً إلى بناء محتوى عريض يحتاج `ConstrainedBox(maxWidth: ...)` كما في `treasury_desktop.dart:188-189`.
4. **الجداول والتمرير والاختصارات والتكبير (`Tables`, `Scrolling`, `Keyboard`, `Mouse`, `High DPI`)**:
   - **الجداول (`lib/features/desktop/widgets/desktop_table.dart`)**: `DesktopDataTable` مصمم بكفاءة جيدة — لوحان متزامنا التمرير (ثابت ومتحرك)، `ListView.builder` بـ `itemExtent` ثابت، `RepaintBoundary`، و`ValueNotifier` للتأشير (Hover) دون `setState` للصفحة كلها؛ لكن `_filtered` يعيد الفلترة والفرز داخل `build()`، ما يستحق تذكيره (Memoization).
   - **سجلات المرضى المكتبية (`lib/features/desktop/screens/records_desktop.dart:1466`)**: تستخدم `SliverFixedExtentList` بارتفاع صف ثابت (`88.0`) ومهلة جلب مسبق `600px`، لكن `_PatientTile` يطلق `setState` على hover لكل بطاقة، وما يزال يستعمل مسار الترقيم المعيب في `clinicsPageRowsProvider` (`patients_tab.dart`).
   - **مواضع التمرير وإعادة البناء الثقيلة على المكتب (`RISK-03`)**:
     - `WeeklyScheduler` (`lib/features/desktop/screens/appointments_week_view.dart:254-256`) يطلق مؤقت `Timer.periodic(Duration(minutes: 1))` الذي يستدعي `setState(() => _now = DateTime.now())` فيُعاد بناء الأعمدة السبعة كاملة كل دقيقة.
     - `DesktopTreasuryScreen` (`lib/features/desktop/screens/treasury_desktop.dart:190, 227, 388`) يبني قوائم `ListView(children: [...])` غير افتراضية للعيادات والأقسام التفصيلية.
   - **لوحة المفاتيح والفأرة وHigh DPI**: تدعم الجداول والواجهات المكتبية اختصارات `CallbackShortcuts`/`HardwareKeyboard` (`appointments_week_view.dart:252`), Focus traversal، النقر المزدوج، `ContextMenuRegion` (`kSecondaryMouseButton`)؛ ويدعم runner ويندوز `PerMonitorV2` و`WM_DPICHANGED` مع عامل معايرة `kVueFontCalibration = 1.12` (`lib/core/theme/font_calibration.dart:7`). وتحتاج صور الأشعة في العارض المكتبي إلى نفس ضبط `ResizeImage` عند تكبير الصور العالية الدقة على شاشات 4K/High-DPI.

---

## 16. Skeleton System (نظام Skeleton / Shimmer الموحد في Flutter)

يقتصر نظام Skeleton/Shimmer حصرياً على الشاشات الخمس المحددة، وذلك بعد فحص وضع التحميل الفعلي في كل شاشة:

### أ. مصفوفة قرار الشاشات الخمس

| الشاشة | الحالة الحالية | الحاجة إلى Skeleton | الشكل المقترح | سبب القرار |
|---|---|---|---|---|
| **1. قائمة المرضى**<br>(`patients_tab.dart`, `records_desktop.dart`) | القراءة الأولى من SQLite متزامنة (بلا أي مؤشر تحميل مبدئي)؛ أما تذييل الصفحة التالية فيعرض `CircularProgressIndicator` (`20px`/`18px`). عند الترقية لعرض مليون سجل ونقل القراءة لـ Worker Isolate قد يتأخر التبديل بين العيادات. | **شرطي (فقط عند تجاوز > 180ms في Isolate/تغيير عيادة أو لتذييل الصفحة التالية)** — **لا يظهر** إذا وصلت النتيجة من SQLite قبل 180ms. | 5–6 بطاقات مريض مطابقة لارتفاع البطاقة الحقيقية (`88px` مكتباً / بطاقة الهاتف) تحوي سطر عنوان أعرض + سطر فرعي + شارة مبلغ؛ وتحت القائمة بطاقة سطرية واحدة لـ `loadingMore`. | القراءة المفهرسة المحلية `O(log N + 20)` تتنهي غالباً في `< 20–50ms`، فإظهار Skeleton لها يخلق وميضاً بصرياً ضاراً. بوابة الـ 180ms تضمن عدم ظهوره إلا إذا تأخر العامل الخلفي أو الجلب. |
| **2. اقتراحات البحث**<br>(`unified_search_section.dart:228-247`, `debts_cloud_search_panel.dart:310-325`, `recent_patient_name_field.dart`) | بحث السحابة الموحد يعرض `16×16` `CircularProgressIndicator` + نص `'جارٍ البحث في الخادم…'`؛ وبحث الديون السحابي يعرض `LinearProgressIndicator()` فوق قائمة فارغة (`310`)؛ أما الاقتراحات المحلية (`RecentPatientNameField`, `EntrySuggestIndex`) فمتزامنة بلا مؤشر. | **نعم للبحث السحابي بعد 180ms؛ لا نهائياً للاقتراحات المحلية الفورية.** | `AppSkeletonVariant.searchRow` بارتفاع `ListTile` القياسي (بحد أقصى **4–6 صفوف**) داخل بطاقة نتائج البحث السحابي/الديون السحابية بعد مهلة 180ms. | زمن الشبكة لـ Supabase RPC (`search_patients_v2` / `search_debts`) يتراوح عادةً `150–600ms`؛ البديل بـ Skeleton متأخر 180ms يثبت ارتفاع اللوح ويمنع اهتزاز النتائج أسفل حقل البحث. |
| **3. الأرباح الشهرية والسنوية**<br>(`profits_section.dart`, `profits_desktop.dart`, `profits_tables.dart:467-479`, `money_coverage_banner.dart`) | القراءة المحلية متزامنة بلا مؤشر؛ أما الأشهر قيد الجلب من السحابة فتعرض قيمة `'…'` داخل `YearPnlTable(pendingMonths: ...)` مع `MoneyCoverageBanner` (`13×13` spinner + شريط علوي)؛ والقيم تظهر مؤقتةً إن نقصت التغطية. | **نعم لبطاقات KPI وصفوف الأشهر التي تُحسب أو تُجلب من السحابة/Isolate لأكثر من 180ms؛ لا عند جاهزية `money_snapshots` المحلية فوراً.** | شبكة بطاقات KPI ثابتة الارتفاع + صفوف جدول (`6–8` صفوف بحد أقصى داخل `YearPnlTable` أو لوح التفصيل الشهري) تحاكي عرض الأعمدة الرقمية؛ وتبقى `MoneyCoverageBanner` مرئيةً عندما تكون الأرقام غير مكتملة أوفلاين. | اللقطات المحلية تُقرأ بأقل من 20ms فلا تحتاج Skeleton. أما جلب/حساب أشهر السحابة أو إعادة الحساب الثقيل على Isolate فيحمي المستخدم من رؤية أصفار أو قفز تخطيط الجدول (`Layout Shift`) عند اكتمال الجلب. |
| **4. صور ملف المريض القادمة من R2**<br>(`xray_section.dart:706-724`, `xray_explorer_screen.dart:1082-1115`, `xray_viewer.dart:441-445`) | بلاطات الشبكة تعرض حاوية مربعة يتوسطها `CircularProgressIndicator` (`16×16` أو `18×18`) أثناء استرجاع R2؛ و`XrayViewerScreen` لا يطلب النسخة الكاملة ويعرض المصغرة أو `'لا صورة'`. | **نعم بشدة (مع سقف 8 بلاطات متحركة مرئية).** | `AppSkeletonVariant.mediaTile` بمقاس ثابت يطابق البلاطة (`size × size` و`radius` نفسه في `xray_section` و`AspectRatio` في المستكشف)؛ وداخل العارض طبقة تحميل خفيفة فوق المصغرة الممددة أثناء جلب النسخة الكاملة. | صور R2 تأتي دائماً عبر الشبكة (أو فك ضغط غير متزامن)، وظهور 12–20 دواراً دائرياً معاً يشوّه الواجهة بينما بلاطات Skeleton تحفظ أبعاد الشبكة وتمنع قفز التخطيط. عند فشل الصورة تتحول فوراً لأيقونة الخطأ المكسورة. |
| **5. فتح التطبيق لأول مرة بعد تسجيل الدخول**<br>(`post_login_gate.dart:3000-3211`, `boot_spinner.dart:53-100`, `lib/features/shell/bootstrap_banner.dart:14`) | يعرض `BootSpinner` محدَّد النسبة (0%..100%) مع عداد السجلات المدموجة في `PostLoginGate` (`bootPhaseFraction`)، ثم يفتح الواجهة مع شريط `BootstrapBanner` أثناء المرحلة الخلفية للتمهيد. | **لا يُستبدل `BootSpinner` بالـ Skeleton في بوابة المصادقة والتمهيد.** (يُستخدم Skeleton داخلياً فقط في الشاشة الأولى **بعد** `coreReady` إن تأخر استعلام Worker Isolate الأول لأكثر من 180ms). | الإبقاء على `BootSpinner` الرقمي التفاعلي + `BootstrapBanner`؛ وتغليف جسم تبويب المرضى/العيادات ببوابة الـ 180ms عند الانتقال إلى `AppShellScreen` إذا كان الـ Isolate الأول ما زال يفك أو يقسم. | أثناء التمهيد الأول، المستخدم ينتظر تنزيلاً وفحص ترخيص قد يستغرق 2–15 ثانية؛ مؤشر النسبة المئوية + عدد السجلات الحقيقي (لا التخمين) هو المعيار الصحيح للثقة (`boot_spinner.dart:8-15`)، بينما Skeleton يخص تخطيط الشاشة فور انفتاح الصدفة. |

### ب. الهندسة والميكانيكا الإلزامية (دون `Timer` أو `Future.delayed`)
- **آلية التأخير 180ms دون `Timer` أو `Future.delayed`**:
  يعتمد `_AppSkeletonGateState` على `AnimationController(duration: Duration(milliseconds: 180), vsync: this)` يعمل كعدّاد إطارات متزامن مع الشاشة (`Ticker`)!
  - فور `isLoading == true` وحين `hasImmediateData == false`، يبدأ المتحكم `forward(from: 0)` **والواجهة ترسم مساحة شفافة بنفس أبعاد المحتوى النهائي** (`_Phase.delay` -> `0` عمليات رسم للوميض و`0` تغيير في التخطيط `Layout Shift`).
  - إذا وصلت البيانات من SQLite خلال `< 180ms` (أو كانت متاحة محلياً عند الإطلاق)، ينتقل الويدجت لوضع العرض وتلغى عملية الانتظار أو يتحول الويدجت من الشجرة عند `dispose()` دون رسم ومضة واحدة.
  - عند انتهاء الـ 180ms (`AnimationStatus.completed`) ولا يزال التحميل قائماً، يدخل الطور `_Phase.visible`: يشارك كل العناصر الظاهرة (بحد أقصى **8 عناصر متحركة مرئية**) في `Animation<double>` واحد تملكه `AppSkeletonScope` (أو المتحكم الوحيد داخل الشاشة)، ولا يحرّك سوى **`Opacity` عبر `FadeTransition`** (مع دعم اختياري لـ `Transform.translate` على طبقة مسح خفيفة داخل `RepaintBoundary` دون أي تحريك لـ `width`/`height`/`padding`/`margin`).
- **الاستهلاك والأداء والحياة والوصول والسمات**:
  1. **حدود إعادة الرسم وBuild**: غياب `setState` في كل إطار؛ فقط `FadeTransition` يستمع لـ `Animation<double>` ويمرر النبضة مباشرةً إلى `RenderOpacity` داخل `RepaintBoundary`.
  2. **`MediaQuery.disableAnimations` والوصول**: عند `MediaQuery.disableAnimationsOf(context)`، تتوقف الحركة فوراً وتُعرض الأشكال الهندسية بلون ساكن لطيف مع `Semantics(label: 'جارٍ التحميل', excludeSemantics: true)` لمنع قراءة كل مستطيل كعنصر مستقل.
  3. **إيقاف الخلفية عبر `WidgetsBindingObserver`**: في `didChangeAppLifecycleState`, يتوقف `AnimationController.stop()` عند `paused` / `inactive` / `hidden` / `detached`، ويعود للعمل بسلاسة عند `resumed` إن بقي ظاهراً.
  4. **Dark Mode وRTL**: تُقرأ ألوان القاعدة والنبض من `Theme.of(context).brightness == Brightness.dark` (متسقة مع `BrandColors` في `lib/core/theme/app_theme.dart`)، ويُحترم `textDirection ?? Directionality.of(context)` لمحاذاة الأسطر غير متساوية العرض (`widthFactor`) يميناً أو يساراً.
  5. **معالجة الخطأ والإجراءات السريعة**: يوفر `AppSkeletonGate` معامل `hasError` و`errorBuilder` لإنهاء حالة التحميل وعرض زر إعادة المحاولة فوراً؛ و**يُمنع منعاً باتاً** استعمال `AppSkeleton` في الحفظ، التعديل، الحذف، أو الأقفال الفورية.

### ج. كود Dart / Flutter المقترح (للتقرير فقط — غير مُنفَّذ في المشروع)

```dart
import 'dart:math' as math;
import 'package:flutter/material.dart';

/// الحد الأقصى الصارم للعناصر المتحركة الظاهرة لتفادي استهلاك CPU/GPU.
const int kMaxSkeletonAnimatedItems = 8;

/// مهلة التأخير الصامتة (ضمن نطاق 150-200ms) لمنع الوميض عند القراءة المحلية السريعة.
const Duration kSkeletonRevealDelay = Duration(milliseconds: 180);

/// الأشكال المدعومة بما يطابق احتياجات شاشات Dentshine الخمس.
enum AppSkeletonVariant {
  textLine,
  patientCard,
  searchRow,
  kpiCard,
  tableRow,
  mediaTile,
  circle,
  custom,
}

/// مزود حركة واحد مشترك لمجموعة عناصر السكيلتون في نفس الشاشة
/// (متحكم وحيد + RepaintBoundary + إيقاف تلقائي في الخلفية + zero Timer/Future.delayed).
class AppSkeletonScope extends StatefulWidget {
  const AppSkeletonScope({
    super.key,
    required this.child,
    this.animated = true,
    this.period = const Duration(milliseconds: 1150),
  });

  final Widget child;
  final bool animated;
  final Duration period;

  static Animation<double>? maybeOpacityOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<_SkeletonScopeInherited>()
      ?.opacity;

  @override
  State<AppSkeletonScope> createState() => _AppSkeletonScopeState();
}

class _AppSkeletonScopeState extends State<AppSkeletonScope>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _pulseCtl;
  late final Animation<double> _opacity;
  bool _pausedByLifecycle = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pulseCtl = AnimationController(vsync: this, duration: widget.period);
    _opacity = Tween<double>(begin: 0.42, end: 0.92).animate(
      CurvedAnimation(parent: _pulseCtl, curve: Curves.easeInOutSine),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTickerState();
  }

  @override
  void didUpdateWidget(covariant AppSkeletonScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.period != widget.period) {
      _pulseCtl.duration = widget.period;
    }
    _syncTickerState();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final active = state == AppLifecycleState.resumed;
    if (_pausedByLifecycle == !active) return;
    _pausedByLifecycle = !active;
    _syncTickerState();
  }

  void _syncTickerState() {
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final shouldRun =
        widget.animated && !disableAnimations && !_pausedByLifecycle;
    if (shouldRun) {
      if (!_pulseCtl.isAnimating) {
        _pulseCtl.repeat(reverse: true);
      }
    } else if (_pulseCtl.isAnimating) {
      _pulseCtl.stop(canceled: false);
      _pulseCtl.value = 1.0; // لون ساكن واضح عند تعطيل الحركة أو الخلفية
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pulseCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _SkeletonScopeInherited(
      opacity: _opacity,
      child: widget.child,
    );
  }
}

class _SkeletonScopeInherited extends InheritedWidget {
  const _SkeletonScopeInherited({
    required this.opacity,
    required super.child,
  });

  final Animation<double> opacity;

  @override
  bool updateShouldNotify(covariant _SkeletonScopeInherited oldWidget) =>
      oldWidget.opacity != opacity;
}

/// بوابة عرض مؤجلة بـ 180ms بدون Timer أو Future.delayed.
/// تحجز الأبعاد الدقيقة فوراً لمنع أي Layout Shift ولا ترسم السكيلتون
/// إلا إذا تجاوز الانتظار فترة التأخير.
class AppSkeletonGate extends StatefulWidget {
  const AppSkeletonGate({
    super.key,
    required this.isLoading,
    required this.hasData,
    required this.skeletonBuilder,
    required this.contentBuilder,
    this.hasError = false,
    this.errorBuilder,
    this.delay = kSkeletonRevealDelay,
    this.animated = true,
  });

  final bool isLoading;
  final bool hasData;
  final bool hasError;
  final Duration delay;
  final bool animated;
  final WidgetBuilder skeletonBuilder;
  final WidgetBuilder contentBuilder;
  final WidgetBuilder? errorBuilder;

  @override
  State<AppSkeletonGate> createState() => _AppSkeletonGateState();
}

enum _GatePhase { idleOrContent, delayInvisible, visibleSkeleton }

class _AppSkeletonGateState extends State<AppSkeletonGate>
    with SingleTickerProviderStateMixin {
  late final AnimationController _delayCtl;
  _GatePhase _phase = _GatePhase.idleOrContent;

  @override
  void initState() {
    super.initState();
    _delayCtl = AnimationController(vsync: this, duration: widget.delay)
      ..addStatusListener(_onDelayStatus);
    _recomputePhase(initial: true);
  }

  @override
  void didUpdateWidget(covariant AppSkeletonGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.delay != widget.delay) {
      _delayCtl.duration = widget.delay;
    }
    _recomputePhase(initial: false);
  }

  void _onDelayStatus(AnimationStatus status) {
    if (!mounted) return;
    if (status == AnimationStatus.completed &&
        widget.isLoading &&
        !widget.hasData &&
        !widget.hasError) {
      setState(() => _phase = _GatePhase.visibleSkeleton);
    }
  }

  void _recomputePhase({required bool initial}) {
    // بيانات محلية متاحة أو خطأ أو انتهاء التحميل -> إيقاف فوري ولا سكيلتون أبداً.
    if (widget.hasData || widget.hasError || !widget.isLoading) {
      if (_delayCtl.isAnimating) _delayCtl.stop(canceled: true);
      _phase = _GatePhase.idleOrContent;
      return;
    }

    // أثناء التحميل دون بيانات: بدء مهلة 180ms عبر AnimationController (بلا Timer).
    if (_phase == _GatePhase.idleOrContent) {
      if (widget.delay <= Duration.zero) {
        _phase = _GatePhase.visibleSkeleton;
      } else {
        _phase = _GatePhase.delayInvisible;
        _delayCtl.forward(from: 0.0);
      }
    } else if (!initial && _phase == _GatePhase.delayInvisible && !_delayCtl.isAnimating) {
      _delayCtl.forward();
    }
  }

  @override
  void dispose() {
    _delayCtl.removeStatusListener(_onDelayStatus);
    _delayCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hasError && !widget.hasData && widget.errorBuilder != null) {
      return widget.errorBuilder!(context);
    }
    if (widget.hasData || !widget.isLoading) {
      return widget.contentBuilder(context);
    }
    // في أول 180ms نحتفظ بنفس صندوق الأبعاد بشفافية 0 لمنع أي قفز في التخطيط.
    if (_phase == _GatePhase.delayInvisible) {
      return ExcludeSemantics(
        child: IgnorePointer(
          child: Opacity(
            opacity: 0.0,
            child: AppSkeletonScope(
              animated: false,
              child: widget.skeletonBuilder(context),
            ),
          ),
        ),
      );
    }
    return Semantics(
      label: 'جارٍ التحميل',
      liveRegion: false,
      excludeSemantics: true,
      child: AppSkeletonScope(
        animated: widget.animated,
        child: widget.skeletonBuilder(context),
      ),
    );
  }
}

/// المكون الموحد القابل لإعادة الاستخدام للسكيلتون في الشاشات المعتمدة.
class AppSkeleton extends StatelessWidget {
  const AppSkeleton({
    super.key,
    this.variant = AppSkeletonVariant.textLine,
    this.width,
    this.height,
    this.radius = 8.0,
    this.animated = true,
    this.itemCount = 1,
    this.itemSpacing = 8.0,
    this.textDirection,
    this.shape = BoxShape.rectangle,
    this.child,
  }) : assert(itemCount >= 1);

  final AppSkeletonVariant variant;
  final double? width;
  final double? height;
  final double radius;
  final bool animated;
  final int itemCount;
  final double itemSpacing;
  final TextDirection? textDirection;
  final BoxShape shape;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final dir = textDirection ?? Directionality.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final effectiveCount = math.min(itemCount, kMaxSkeletonAnimatedItems);

    final baseColor = isDark
        ? const Color(0xFF1F2B26)
        : const Color(0xFFE3EAE7);
    final highlightColor = isDark
        ? const Color(0xFF2D3F38)
        : const Color(0xFFF1F5F3);

    Widget buildItem(int index) {
      if (variant == AppSkeletonVariant.custom && child != null) {
        return child!;
      }
      return switch (variant) {
        AppSkeletonVariant.textLine => _SkeletonBox(
            width: width ?? (index.isEven ? double.infinity : 180),
            height: height ?? 13,
            radius: radius,
            color: highlightColor,
          ),
        AppSkeletonVariant.circle => _SkeletonBox(
            width: width ?? height ?? 40,
            height: height ?? width ?? 40,
            radius: radius,
            shape: BoxShape.circle,
            color: highlightColor,
          ),
        AppSkeletonVariant.mediaTile => _SkeletonBox(
            width: width ?? 52,
            height: height ?? 52,
            radius: radius,
            shape: shape,
            color: baseColor,
          ),
        AppSkeletonVariant.searchRow => _SearchRowSkeleton(
            height: height ?? 56,
            radius: radius,
            baseColor: baseColor,
            surfaceColor: highlightColor,
          ),
        AppSkeletonVariant.patientCard => _PatientCardSkeleton(
            height: height ?? 88,
            radius: radius,
            baseColor: baseColor,
            surfaceColor: highlightColor,
          ),
        AppSkeletonVariant.kpiCard => _KpiCardSkeleton(
            width: width,
            height: height ?? 92,
            radius: radius,
            baseColor: baseColor,
            surfaceColor: highlightColor,
          ),
        AppSkeletonVariant.tableRow => _TableRowSkeleton(
            height: height ?? 40,
            baseColor: baseColor,
          ),
        AppSkeletonVariant.custom => _SkeletonBox(
            width: width ?? double.infinity,
            height: height ?? 16,
            radius: radius,
            shape: shape,
            color: highlightColor,
          ),
      };
    }

    final sharedOpacity = AppSkeletonScope.maybeOpacityOf(context);
    final Widget body = effectiveCount == 1
        ? buildItem(0)
        : Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < effectiveCount; i++) ...[
                buildItem(i),
                if (i + 1 < effectiveCount) SizedBox(height: itemSpacing),
              ],
            ],
          );

    // حركة Opacity فقط + RepaintBoundary لمنع إعادة بناء الشجرة في كل إطار.
    final Widget painted = (animated && !disableAnimations && sharedOpacity != null)
        ? RepaintBoundary(
            child: FadeTransition(
              opacity: sharedOpacity,
              child: body,
            ),
          )
        : RepaintBoundary(child: body);

    return Directionality(
      textDirection: dir,
      child: painted,
    );
  }
}

class _SkeletonBox extends StatelessWidget {
  const _SkeletonBox({
    this.width,
    required this.height,
    required this.radius,
    required this.color,
    this.shape = BoxShape.rectangle,
  });

  final double? width;
  final double height;
  final double radius;
  final Color color;
  final BoxShape shape;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          shape: shape,
          borderRadius:
              shape == BoxShape.circle ? null : BorderRadius.circular(radius),
        ),
      ),
    );
  }
}

class _PatientCardSkeleton extends StatelessWidget {
  const _PatientCardSkeleton({
    required this.height,
    required this.radius,
    required this.baseColor,
    required this.surfaceColor,
  });

  final double height;
  final double radius;
  final Color baseColor;
  final Color surfaceColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: baseColor.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(radius + 4),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              _SkeletonBox(
                width: 42,
                height: 42,
                radius: 21,
                shape: BoxShape.circle,
                color: surfaceColor,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _SkeletonBox(
                      width: 150,
                      height: 14,
                      radius: 6,
                      color: surfaceColor,
                    ),
                    const SizedBox(height: 8),
                    _SkeletonBox(
                      width: 96,
                      height: 11,
                      radius: 5,
                      color: surfaceColor,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _SkeletonBox(
                width: 64,
                height: 22,
                radius: 10,
                color: surfaceColor,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SearchRowSkeleton extends StatelessWidget {
  const _SearchRowSkeleton({
    required this.height,
    required this.radius,
    required this.baseColor,
    required this.surfaceColor,
  });

  final double height;
  final double radius;
  final Color baseColor;
  final Color surfaceColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            _SkeletonBox(
              width: 32,
              height: 32,
              radius: 16,
              shape: BoxShape.circle,
              color: baseColor,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SkeletonBox(
                    width: 130,
                    height: 13,
                    radius: radius,
                    color: surfaceColor,
                  ),
                  const SizedBox(height: 6),
                  _SkeletonBox(
                    width: 80,
                    height: 10,
                    radius: radius,
                    color: baseColor,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _KpiCardSkeleton extends StatelessWidget {
  const _KpiCardSkeleton({
    this.width,
    required this.height,
    required this.radius,
    required this.baseColor,
    required this.surfaceColor,
  });

  final double? width;
  final double height;
  final double radius;
  final Color baseColor;
  final Color surfaceColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: baseColor.withValues(alpha: 0.6),
          borderRadius: BorderRadius.circular(radius + 4),
        ),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _SkeletonBox(
                width: 84,
                height: 11,
                radius: 5,
                color: surfaceColor,
              ),
              _SkeletonBox(
                width: 120,
                height: 20,
                radius: 7,
                color: surfaceColor,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TableRowSkeleton extends StatelessWidget {
  const _TableRowSkeleton({
    required this.height,
    required this.baseColor,
  });

  final double height;
  final Color baseColor;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            Expanded(flex: 2, child: _SkeletonBox(height: 12, radius: 5, color: baseColor)),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: _SkeletonBox(height: 12, radius: 5, color: baseColor)),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: _SkeletonBox(height: 12, radius: 5, color: baseColor)),
            const SizedBox(width: 10),
            Expanded(flex: 2, child: _SkeletonBox(height: 12, radius: 5, color: baseColor)),
          ],
        ),
      ),
    );
  }
}
```


---

## 17. Migrations (SQLite & Supabase والتوافق الرجعي)

يجب أن تجعل الترحيلات النظام متوافقاً مع **الأجهزة القديمة التي لا تحدّث فوراً** دون أي فقد للبيانات المحلية المشفرة ودون إجبار العيادات على إعادة تنزيل ملايين السجلات، وفق نمط **Expand & Contract** الصارم.

### أ. ترحيل SQLite المحلي (`SQLite Schema Versioning`)
1. **حراسة الهجرات عبر `PRAGMA user_version`**:
   - حالياً يعيد الإقلاع إسقاط وإنشاء +27 محفزاً (`migrations.dart:679-685`) ويفحص جداول كثيرة كل مرة. الانتقال إلى رقم إصدار صريح `PRAGMA user_version` (مثلاً بدءاً من `v100`) يقصر فحوص الإقلاع على مقارنة رقم واحد (< `1ms`) ويحمي الإقلاع البارد.
2. **ترحيل آمن غير مدمّر لـ FTS5 / Trigram (`pid` بدل `rowid`)**:
   - **Expand**: إنشاء جدول ظل `patients_tri_v2(pid TEXT PRIMARY KEY, norm TEXT)` (أو `fts5` بعمود `pid UNINDEXED, norm`) وتعبئته تدريجياً في Worker Isolate بدفعات `1,000` صف عبر keyset أثناء الخمول (`backfill`) دون قفل الواجهة أو فقدان البحث القائم؛ مع تشغيل محفزات مزدوجة (`v1` و`v2`) مؤقتاً.
   - **Switch & Contract**: عند اكتمال التعبئة يُضبط علم ميتا `search.v2.ready = 1` فتتحول القراءة إلى الجدول الآمن ضد `VACUUM`، وتُحذف جداول ومحفزات `rowid` القديمة في إصدار لاحق بعد التأكد.
3. **إصلاح الفهارس وحقن `json_valid(data)`**:
   ```sql
   -- هجرة SQLite مقترحة داخل بوابة user_version (لا تُنفذ الآن):
   DROP INDEX IF EXISTS idx_records_income_date; -- إزالة التكرار مع idx_records_jincome
   CREATE INDEX IF NOT EXISTS idx_records_jincome_live
     ON records(json_extract(data, '$.incomeDate'), date, id)
     WHERE _deleted = 0 AND json_valid(data) AND json_extract(data, '$.incomeDate') IS NOT NULL;

   CREATE INDEX IF NOT EXISTS idx_debts_data_date_live
     ON debts(status, CASE WHEN json_valid(data) THEN json_extract(data, '$.date') END, remaining)
     WHERE _deleted = 0;

   CREATE INDEX IF NOT EXISTS idx_expenses_emp_cat_date_live
     ON expenses(employee_id, category, date, amount)
     WHERE _deleted = 0;
   ```
4. **انتقال وحدات النقود الصغرى دون كسر النسخ القديمة**:
   - في مرحلة **Expand**: إبقاء الحقل العشري التقليدي (`amount`) داخل JSON `data` بالتوازي مع كتابة `amount_minor` (`INTEGER`) و`currency_scale` (`1000` للدينار الليبي أو حسب العملة) و`docAmount` داخل الأقساط؛ بحيث يقرأ العميل القديم `amount` ويقرأ العميل المحدث `amount_minor` بأعلى دقة دون فقد البيانات.

### ب. هجرات Supabase وتوافق إصدارات APK القديمة
1. **إغلاق الانحراف القائم في البيئة الحية (`DB Drift`) أولاً**:
   - مزامنة جدول `supabase_migrations.schema_migrations` مع الواقع الفعلي على `Dentaldk`: توثيق تطبيق `0131` وحسم وضع `0130` المتراجع عنه في قاعدة `Dentaldk` (بإضافة هجرة `0133` نظيفة تُنشئ جدول عداد `max_file_seq` المفهرس وتفصل مرحلة `refs` من التصفح بالصفحات بدلاً من إعادة `0130` المعيبة).
2. **إنشاء الفهارس على الجداول المقسّمة (`64` شريحة) بلا توقف (`Zero-Downtime Indexing`)**:
   ```sql
   -- النمط الإلزامي المتوافق مع 0125/0125b (خارج كتلة BEGIN/COMMIT):
   -- 1) فهرس الأب ON ONLY في ملف هجرة أ
   CREATE INDEX IF NOT EXISTS idx_sync_rows_user_entity_date_c
     ON ONLY public.sync_rows
     USING btree (user_id, entity, ((payload ->> 'date') COLLATE "C"), id)
     WHERE NOT _deleted AND (payload ->> 'date') IS NOT NULL;

   -- 2) بناء الفهارس على الشرائح p0..p63 عبر CONCURRENTLY ثم ALTER INDEX ... ATTACH PARTITION
   -- (دون إغلاق الكتابة في العيادات الحية أثناء الترحيل)
   ```
3. **سياسة `_v2` <-> `_v3` لحماية إصدارات APK الأقدم**:
   - الإبقاء على `pull_changes_v2`, `bootstrap_window`, و`apply_changes` بتوقيعاتها المتوافقة مع العملاء القدامى لفترة انتقالية (`Dual-Compatibility Window`).
   - عند إدخال تحسينات مثل حذف `_fmeta` أو إضافة مرحلة `xrays` في التمهيد أو تحسين `search_patients_v2`: تُضاف معاملات اختيارية بقيم افتراضية (`DEFAULT NULL` / `DEFAULT false`) أو تُنشر دوال `_v3` مع الاحتفاظ بالمسار القديم للمستخدمين المتأخرين في التحديث، **مع عدم تغيير `sync.pull.cursor` أو حذفه حتى لا يجبر التطبيق القديم أو الجديد على إعادة سحب مليون سجل**.
4. **استراتيجية ترحيل Dart وحماية الترقية**:
   - فحص `min_supported_version` عند الحاجة الحرجة فقط (مثل تغيير جذري غير متوافق في الدمج بعد موافقة المالك في القرار رقم 10)، مع أخذ **نسخة احتياطية مشفرة محلية تلقائية** لملف `local.db` قبل أول هجرة كبرى (`Phase 0`).

---

## 18. Phased Implementation Plan (المراحل 0–10)

### تقييم الترتيب المقترح وتعديله بناءً على الأدلة
الترتيب الوارد في الطلب (`0` -> `10`) سليم معمارياً لأن **أولوية حماية البيانات وسلامة المال والمزامنة تسبق تسريع الواجهة**. ومع ذلك تكشف الأدلة الهندسية ثلاث مواءمات دقيقة:
1. في **المرحلة 0**: يلزم إدراج خطوة **"تسوية انحراف Supabase الحي وتوثيق Rollbacks المفقودة (`0110`–`0115`)"** و**"تصحيح استنزاف البطارية الحرج وغياب R8 في Android"** باكراً إن أُريد إطلاق تصحيح ميداني آمن سريع.
2. في **المرحلة 3 (SQLite وSupabase)**: إصلاح فهارس `0132` (`COLLATE "C"`) وإزالة فهارس `sync_rows` الزائدة يجهز البنية الخلفية اللازمة لمضاعفة سرعة **المرحلة 6 (تجميع الأرباح)** وإعادة تفعيل `serverMoneyCalcEnabled`.
3. في **المرحلة 7 و8 و9**: تطبيق `SliverGrid`/`ResizeImage` في الأشعة (المرحلة 7) وتخفيض `BackdropFilter` وفك ارتباط `AppShellScreen` (المرحلة 8) هما شرط مسبق لإنجاح **المرحلة 9 (Skeleton)** دون هبوط عن 60 FPS.

---

#### المرحلة 0: حماية البيانات والنسخ الاحتياطية وتسوية الانحراف
- **المشاكل المستهدفة**: غياب Rollbacks لـ `0110..0115` (`ARCH`/`DB Drift`)، انحراف `0130`/`0131` على `Dentaldk`، خطر تلف SQLite عند ترقية `VACUUM`/الفهارس (`PROV-10`)، غياب `PlatformDispatcher.instance.onError` (`ARCH-02`).
- **الملفات المتأثرة**: `lib/main.dart`، `lib/data/db/bootstrap.dart`، `supabase/rollback/0110..0115_*.sql`، خطة المزامنة التشخيصية.
- **التعديلات المطلوبة**: إنشاء نسخة احتياطية ذرية للقاعدة المشفرة قبل أي ترحيل مستقبلي؛ تسجيل `PlatformDispatcher.instance.onError`؛ إضافة ملفات `supabase/rollback/0110..0115`؛ ومطابقة حالة هجرات `Dentaldk` (`0131` و`0130`) بأمان دون لمس البيانات.
- **المخاطر**: خطأ في مطابقة سجل الهجرات على الخادم قد يعيد تطبيق ملفات قديمة.
- **الاعتماديات**: لا يوجد (نقطة البدء).
- **خطة التراجع**: استعادة ملف SQLite الاحتياطي التلقائي فوراً عند فشل أي خطوة فتح، وإبقاء الخادم دون تعديل بنية البيانات.
- **اختبارات القبول**: نجاح اختبار استعادة نسخة احتياطية مشفرة والتحقق من عداد الصفوف؛ تغطية Rollback 100% لجميع ملفات `0110..0132`.

#### المرحلة 1: سلامة البيانات المالية
- **المشاكل المستهدفة**: `PROV-01`, `PROV-02`, `PROV-03`, `PROV-04`, `PROV-05` (+ ربط `audit_trail.dart`).
- **الملفات المتأثرة**: `lib/core/money.dart`، `lib/data/db/local_db.dart`، `lib/features/finance/money_snapshot_sync.dart`، `lib/features/finance/debt_actions.dart`، `lib/data/sync/merge/recompute.dart`، `lib/data/repositories/intent_row_merge.dart`، `lib/features/patients/profile_actions.dart`، `lib/features/records/add_record_screen.dart`، `lib/features/records/daily_income_screen.dart`، `lib/features/expenses/salaries_section.dart`، `lib/data/rates/rate_snapshot.dart`، `lib/features/finance/money_snapshots.dart`، `lib/features/finance/debts_section.dart`، `lib/features/desktop/screens/debts_desktop.dart`، `lib/features/finance/analyses_registry.dart`، `lib/features/finance/analyses_filter.dart`، `lib/features/expenses/expense_list_section.dart`، `lib/features/archive/month_stats.dart`، `lib/features/finance/profits_logic.dart`، `lib/features/finance/treasury_logic.dart`، `lib/features/records/home_logic.dart`، `lib/data/audit/audit_trail.dart`.
- **التعديلات المطلوبة**: قفل `uploadMoneySnapshots` بإعادة فحص القذارة لحظة الإرسال؛ تخزين `docAmount` داخل الأقساط وإعادة حساب `doctorEarned` في `recomputeDebts` وتشغيلها **بعد** `mergeIntentRow`؛ تغليف `deleteEntryCascade` و`AddRecordScreen._save` و`salaries_section` و`_deleteRowAnalyses` داخل `BEGIN IMMEDIATE`؛ استبدال `removeAt` بشاهد قبر `{_deleted: 1}` وتمرير `base:` في جميع الدوال؛ إصلاح `doctorPct = 0` و`isAnalysis` في `_hasFrozenPct`؛ إلغاء بتر `.toStringAsFixed(0)` في شاشات التعديل؛ دعم العملات ثلاثية المنازل (`1000` للـ `'د.ل'`) وتوحيد الأرقام العربية عبر `jsNumOr0`؛ وتوصيل `audit_trail.dart` في إنشاء السجلات وعمليات الديون.
- **المخاطر**: تغيير حساب القيم الكسرية أو `recomputeProsthetics` قد يكشف فروقات صغيرة مخبأة سابقاً في بيانات قديمة.
- **الاعتماديات**: المرحلة 0.
- **خطة التراجع**: عزل تغييرات `amount_minor` تحت حقل مزدوج يبقي `amount` قابلاً للقراءة، وتوفير مفتاح ميزة لآلية شواهد الأقساط الجديدة.
- **اختبارات القبول**: اجتياز حزمة المطابقة المالية (`SUM(raw) == SUM(summaries)`) بنسبة تفاوت `0` عبر جهازين متعارضين أوفلاين، وحقن فشل منتصف `deleteEntryCascade` مع تراجع تام `100%`.

#### المرحلة 2: إصلاح المزامنة ودورة حياة الخلفية
- **المشاكل المستهدفة**: `PROV-07`, `RISK-01`, `RISK-02`, وجزء الخلفية من `PROV-11`.
- **الملفات المتأثرة**: `lib/data/sync/engine.dart`، `lib/data/sync/push.dart`، `lib/data/sync/pull.dart`، `lib/data/sync/merge/compaction.dart`، `lib/data/sync/merge/merge_engine.dart`، `lib/data/repositories/xrays_repository.dart`، `lib/data/sync/window_bootstrap.dart`، `lib/data/sync/local_window.dart`، `lib/data/net/network_status.dart`، `lib/app/providers.dart`، `supabase/migrations/0126_sync_read_rpcs_v2.sql`، `supabase/migrations/0127_bootstrap_window.sql`.
- **التعديلات المطلوبة**: جمع `merged += pl.merged;` في `engine.dart:351`؛ إلغاء HTTP فعلي مع مهلة منسجمة وقفّل تسلسلي في `stopEngine()`؛ تدوير `_hlc` في `XraysRepository` واستعمال `upsertLocal` في `addXray`؛ توحيد وحدة أفق التقليم (`server_seq` مقابل `txid`) ومهلة `180 days` للأجهزة؛ حسم `_fmeta` (تفعيله الحقيقي أو إزالة وزنه عن الصفوف غير الإعدادية)؛ إضافة `429` و`Retry-After` لـ `push.dart`؛ إضافة مرحلة `xrays` الوصفية في `bootstrap_window` وإصلاح `ownerClause` في `local_window.dart`؛ وربط `NetworkStatus`/`SyncEngine`/`XrayUploadQueue`/`IdleLockScope` بـ `WidgetsBindingObserver` لإيقاف المؤقتات في الخلفية وإلغاء سقف `60s` القسري في `providers.dart:849-850`.
- **المخاطر**: تغيير أفق التقليم أو تفعيل `ctx.leafDecision()` قد يغيّر سلوك دمج الحقول بين أجهزة بإصدارين مختلفين.
- **الاعتماديات**: المرحلة 1 (سلامة الدمج المالي أولاً).
- **خطة التراجع**: الاحتفاظ بأعلام فصل لتقويم `_fmeta` وللتمهيد الخلفي `fastFirstSync`.
- **اختبارات القبول**: بقاء اسم الصورة بعد التعديل والمزامنة؛ توقف `NetworkStatus` و`SyncEngine` تماماً عند `paused` (`0` طلبات خلال 5 دقائق)؛ واستئناف التمهيد بعد انقطاع منتصف المراحل دون فقدان صفوف.

#### المرحلة 3: تحسين SQLite وSupabase والـ Worker Isolate
- **المشاكل المستهدفة**: `PROV-06`, `PROV-10`, `PROV-12`.
- **الملفات المتأثرة**: `lib/data/db/bootstrap.dart`، `lib/data/db/blob_vault.dart`، `lib/data/db/schema_sql.dart`، `lib/data/db/migrations.dart`، `lib/data/db/patient_activity_sql.dart`، `lib/data/repositories/base_repository.dart`، `lib/data/repositories/settings_repository.dart`، `lib/features/auth/idle_lock.dart`، `supabase/migrations/0123`, `0126`, `0132` (+ هجرة جديدة للفهارس).
- **التعديلات المطلوبة**: بناء Worker Isolate دائم بـ WAL لعمليات `ensurePatientActivityBuilt()`, `mergePage()`, `runCompaction()`, و`LocalWindowEvictor`؛ تطبيق `busy_timeout = 5000` و`temp_store = MEMORY` و`cipher_compatibility = 4` في `blob_vault.dart`؛ نقل PBKDF2 في `IdleLockScope._unlock` إلى `Isolate.run`؛ إيقاف إعادة بناء المحفزات عند كل إقلاع عبر `PRAGMA user_version`؛ ترحيل FTS/Trigram لـ `pid` بدل `rowid`؛ إنشاء الفهارس المغطية في SQLite وإصلاح `TRIM()` و`_settingsVersion`؛ وعلى Supabase: بناء فهارس `COLLATE "C"` وفهرس `upper(btrim(file_code))` و`(user_id, clinic_id, txid, server_seq)` بـ `CONCURRENTLY`، إزالة تكرار `can_see_row` و`SELECT INTO cur` في `apply_changes`، تقليم الفهارس الـ 834 الزائدة تدريجياً، وإضافة `SET search_path = ''` لدوال `0132`.
- **المخاطر**: فتح اتصال SQLCipher ثانٍ في Isolate يتطلب إدارة إغلاق نظيفة عند تسجيل الخروج وتبديل الحساب (`account_cleaner`).
- **الاعتماديات**: المرحلة 0 و2.
- **خطة التراجع**: علم تشغيل يرد القراءات الثقيلة مؤقتاً لمسار القراءة القديم عند رصد تعارض WAL في جهاز غير قياسي؛ وrollback فوري لدوال Supabase.
- **اختبارات القبول**: نجاح `VACUUM` دون كسر البحث؛ `EXPLAIN ANALYZE` لـ `0132` يحقق `Index Scan < 200ms`؛ ثبات زمن الإطارات على الواجهة أثناء دمج `10,000` صف في Isolate.

#### المرحلة 4: Pagination الحقيقي والقوائم الافتراضية (`Virtualized Lists`)
- **المشاكل المستهدفة**: القسم المتبقي من `PROV-10` و`PROV-08` (تدهور $O(N^2)$ في قائمة المرضى والعودة إلى `patientMapProvider`)، و`RISK-03`.
- **الملفات المتأثرة**: `lib/features/patients/patients_tab.dart`، `lib/features/desktop/screens/records_desktop.dart`، `lib/data/repositories/patients_repository.dart`، `lib/features/patients/patients_logic.dart`، `lib/features/labs/labs_tab.dart`، `lib/features/appointments/appointments_tab.dart`، `lib/features/desktop/screens/treasury_desktop.dart`، `lib/features/patients/patient_profile_screen.dart`.
- **التعديلات المطلوبة**: ربط keyset cursor `(act, name)` حقيقي في `clinicPageRowsProvider` و`clinicsPageRowsProvider` (`LIMIT 21` بدون `.skip(offset)`) مع `LinkedHashMap` LRU محدود وحذف Fallback `patientMapProvider`؛ الحفاظ على حالة التبويب (`IndexedStack`/`PageStorageKey`)؛ تحويل `LabsTab` و`AppointmentsTab` و`DesktopTreasuryScreen` لـ `ListView.builder`/`SliverList` وإزالة `shrinkWrap: true` من القوائم الساخنة؛ واستبدال حلقة `N+1` بـ `getByPatientIds`.
- **المخاطر**: تغيير مفاتيح `Provider.family` قد يكسر اختبارات الواجهة التي تفترض `offset` عددي.
- **الاعتماديات**: المرحلة 3 (الفهارس والـ Worker Isolate).
- **خطة التراجع**: الحفاظ على محوّل واجهة يترجم رقم الصفحة مؤقتاً إذا دعت الحاجة في التدرج، رغم سهولة تثبيته بالاختبارات.
- **اختبارات القبول**: ثبات زمن جلب الصفحة رقم `1` والصفحة رقم `1,000` (`O(1)`); انخفاض الذاكرة المستقر بعد تمرير `5,000` بطاقة مريض.

#### المرحلة 5: توحيد البحث المحلي والسحابي والتطبيع العربي
- **المشاكل المستهدفة**: `PROV-08`.
- **الملفات المتأثرة**: `lib/core/search/normalize.dart`، `lib/core/utils/ar_normalize.dart`، `lib/data/search/patient_search_session.dart`، `lib/data/cloud/supabase_transport.dart`، `lib/features/appointments/recent_patient_name_field.dart`، `lib/features/finance/debts_cloud_search.dart`، `lib/features/labs/labs_tab.dart`، `lib/features/records/add_record_screen.dart`، `supabase/migrations/0110_search_patients_v2.sql` (عبر `_v3` أو تعديل متوافق).
- **التعديلات المطلوبة**: توحيد إزالة التطويل `ـ` وتوحيد المسافات المكررة في جميع طبقات البحث دون مس الاسم الأصلي؛ تعميم `normalizeSearchName` وdebounce `250–300ms` في حقول البحث والمختبرات وسجلات إضافة الزيارة؛ تمرير إلغاء HTTP فعلي من `PatientSearchSession`؛ إصلاح `search_patients_v2` لاستخدام فهرس B-tree `text_pattern_ops` على `upper(btrim(file_code))` وفرض `LIMIT 20` داخلي لكل دلو وصيانة ترتيب `similarity DESC` في الدلو 3؛ وتصحيح `limit + 1` في `debts_cloud_search.dart`.
- **المخاطر**: إعادة بناء فهارس البحث المحلية بعد تعديل التطبيع تتطلب تشغيلها في الخلفية عبر Expand & Contract لتفادي تجميد الترقية.
- **الاعتماديات**: المرحلتان 3 و4.
- **خطة التراجع**: الحفاظ على `search_patients_v2` القديم في الخادم مؤقتاً وإتاحة التحويل بين `_v2` و`_v3`.
- **اختبارات القبول**: `EXPLAIN` يؤكد `Index Scan` لرقم الملف؛ تطابق البحث المحلي والسحابي لأسماء بتطويل ومسافات مضاعفة؛ استلام `<= 20` نتيجة دائماً دون بقاء طلبات HTTP يتيمة.

#### المرحلة 6: تجميع الأرباح وإعادة تفعيل حساب الخادم
- **المشاكل المستهدفة**: الجزء التلخيصي من `PROV-01`, `PROV-05`, `PROV-06` (القراءات الخام في الأرباح والخزينة وتعطيل `serverMoneyCalcEnabled`).
- **الملفات المتأثرة**: `lib/features/finance/profits_section.dart`، `lib/features/desktop/screens/profits_desktop.dart`، `lib/features/finance/money_snapshots.dart`، `lib/features/finance/money_snapshot_sync.dart`، `supabase/migrations/0132_money_month_compute.sql` (محدثة بمسح أحادي).
- **التعديلات المطلوبة**: دمج نداءات `money_month_core` الثلاثة في `compute_money_month` إلى مسح واحد (`single pass`) مستفيداً من فهارس `COLLATE "C"` في المرحلة 3؛ إعادة تفعيل `serverMoneyCalcEnabled` افتراضياً بعد التحقق؛ قراءة الأرباح الشهرية والسنوية (لكل شهر متوفر محلياً بدلاً من التراجع لكامل السنة) والخزينة من `money_snapshots` مباشرةً بدلاً من مسح الجداول الخام عند تمام تغطية الشهر.
- **المخاطر**: أي تباين بين منطق Dart ومنطق Postgres يُكشف فوراً في `verifyServerCalcParity`.
- **الاعتماديات**: المرحلتان 1 و3.
- **خطة التراجع**: تعطيل علم `serverMoneyCalcEnabled` لحظياً يعيد الاعتماد على `money_month_snapshots` المرفوعة من الأجهزة دون توقف الخدمة.
- **اختبارات القبول**: اجتياز `t4_server_calc_parity_test.dart` بنسبة خطأ `0`؛ هبوط زمن `compute_money_month` في Supabase من `21s` إلى `< 200ms`؛ فتح الأرباح السنوية والشهرية `< 300ms` محلياً.

#### المرحلة 7: تحسين صور الأشعة وCloudflare R2 والذاكرة
- **المشاكل المستهدفة**: `PROV-09`.
- **الملفات المتأثرة**: `supabase/worker/dental-xray-worker.js`، `lib/data/cloud/r2_client.dart`، `lib/features/xrays/xray_pipeline.dart`، `lib/features/xrays/xray_store.dart`، `lib/features/xrays/xray_section.dart`، `lib/features/xrays/xray_explorer_screen.dart`، `lib/features/xrays/xray_viewer.dart`، `lib/app/providers.dart`.
- **التعديلات المطلوبة**: فصل مسارات R2 إلى `${tenantId}/thumb/` و`${tenantId}/full/`؛ دعم `?v=thumb` فعلياً في العامل مع Fallback آمن وتقليص الاعتماد القسري `fail-closed` أثناء انقطاع عابر قصير باستخدام تخزين مؤقت أوسع نسبياً أو ترويسة تشخيصية واضحة؛ استبدال `_verify` بفحص `ETag`/SHA-256؛ توحيد `safeSegment` في `findUploaded` ونقل `.thumb.jpg` في إعادة التخطيط؛ تحويل معرض `xray_section.dart` لـ `GridView.builder`/`SliverGrid` وتطبيق `ResizeImage`/`cacheWidth` على كافة المصغرات بحد تزامن جلب `3`؛ وإضافة الجلب الكسول للنسخة الكاملة في `XrayViewerScreen` عند الطلب.
- **المخاطر**: صور الأشعة القديمة المرفوعة مسبقاً تفتقر لمجلد `thumb/` فتحتاج مسار fallback ذكي.
- **الاعتماديات**: المرحلة 2 (ثبات مزامنة جدول `xrays`).
- **خطة التراجع**: `wrangler rollback` للعامل مع بقاء القراءة المزدوجة من المسار القديم `${tenantId}/<key>`.
- **اختبارات القبول**: تحميل مصغرة `?v=thumb` بحجم `< 30 KB`؛ بقاء `ImageCache` محكوماً بالمقاس المنطقي في Memory View؛ فتح صورة غائبة محلياً وعرضها كاملة في `XrayViewerScreen`.

#### المرحلة 8: Flutter Rendering, APK Optimization & Desktop Polish
- **المشاكل المستهدفة**: الجزء البصري والبنائي من `PROV-11`, `RISK-03`, `ARCH-01`, وملاحظات Desktop/Android في القسمين 14–15.
- **الملفات المتأثرة**: `android/app/build.gradle.kts`، `android/app/proguard-rules.pro`، `.github/workflows/ci.yml`، `pubspec.yaml`، `lib/features/shell/app_shell.dart`، `lib/features/auth/post_login_gate.dart`، `lib/features/finance/finance_screen.dart`، `lib/core/theme/phone_glass_theme.dart`، `lib/core/device/hardware_id.dart`، `lib/features/desktop/widgets/desktop_table.dart`، `lib/features/desktop/screens/appointments_week_view.dart`، `lib/main.dart`.
- **التعديلات المطلوبة**: تفعيل `isMinifyEnabled = true`, `isShrinkResources = true`, و`splits.abi` في Gradle وإضافة فحص Release APK في `ci.yml`؛ إزالة `go_router`/`drift`/`MobileHost`/`server_patient_precheck.dart` الميتة؛ استخراج الـ 6 مهاجرات ومراقبي `syncUiProvider` من `AppShellScreen.build` لويدجتات ورقية وخدمات إقلاع؛ حصر تحديث `configRevProvider` في `PostLoginGate` عند التغيير الفعلي؛ إضافة `RepaintBoundary` وتخفيف `BackdropFilter(sigma: 20)` فوق القوائم المتحركة؛ حصر مؤقت `WeeklyScheduler` في خط المؤشر؛ استبدال `Process.run('reg query')` بـ Win32 FFI؛ وتثبيت `_filtered` بذاكرة مؤقتة في `DesktopDataTable`.
- **المخاطر**: R8 قد يزيل فئات مستدعاة بانعكاس أو JNI في إضافات مثل `camera` أو `flutter_blue_plus` أو `mobile_scanner` إذا لم تُضبط قواعد ProGuard واختبار Release الفعلي.
- **الاعتماديات**: المراحل 4–7.
- **خطة التراجع**: فصل تفعيل R8 في Gradle عن التغييرات البصرية مع إبقاء `--analyze-size` واختبار جهاز فعلي بوابةً إلزامية.
- **اختبارات القبول**: تمرير `flutter build apk --release --split-per-abi --analyze-size` وتشغيل الماسح والكاميرا والبلوتوث والتشفير بنجاح على جهاز Android فعلي؛ وتحقيق 60/120 FPS ثابتة في Timeline أثناء التمرير.

#### المرحلة 9: نظام Skeleton / Shimmer الموحد (الشاشات الخمس فقط)
- **المشاكل المستهدفة**: توحيد حالات التحميل الـ 5 دون وميض أو `Timer` أو استنزاف CPU (`§16`).
- **الملفات المتأثرة**: مكون جديد `lib/widgets/app_skeleton.dart` (بعد المراجعة)، `lib/features/patients/patients_tab.dart`، `lib/features/desktop/screens/records_desktop.dart`، `lib/features/patients/unified_search_section.dart`، `lib/features/finance/debts_cloud_search_panel.dart`، `lib/features/finance/profits_section.dart`، `lib/features/desktop/screens/profits_desktop.dart`، `lib/features/xrays/xray_section.dart`، `lib/features/xrays/xray_explorer_screen.dart`، `lib/features/xrays/xray_viewer.dart`.
- **التعديلات المطلوبة**: تطبيق `AppSkeleton`, `AppSkeletonScope`, و`AppSkeletonGate` بمهلة `180ms` بدون `Timer`/`Future.delayed`، بحد أقصى 8 عناصر متحركة بـ `Opacity` فقط، مع `RepaintBoundary` و`disableAnimations` وإيقاف الخلفية ودعم RTL وDark Mode، في الشاشات الخمس المقررة فقط وحسب شروط الجدول في القسم 16.
- **المخاطر**: ظهور Skeleton عن طريق الخطأ على بيانات محلية سريعة إذا نُسي شرط `hasData` أو تأخرت القراءة بسبب خطأ غير ملتقط.
- **الاعتماديات**: المراحل 4 و5 و6 و7 و8.
- **خطة التراجع**: متغير تكويني `useSkeletonLoading` يعيد مؤشرات النص/البلاطات الثابتة فوراً دون حذف الويدجتات.
- **اختبارات القبول**: اختبارات Widget تثبت صفر رسم skeleton عند وصول البيانات في `< 180ms`، أقصى عدد متحرك `<= 8`، صفر `Timer` في الكود، صفر `Layout Shift`، وتوقف المتحكم عند `AppLifecycleState.paused`.

#### المرحلة 10: اختبارات الضغط والإطلاق التدريجي (100k – 5M & Canary Rollout)
- **المشاكل المستهدفة**: `BENCH-01` والتحقق الميداني قبل التعميم.
- **الملفات المتأثرة**: `test/perf/*`، `integration_test/*`، `tool/perf/*`، إعدادات الإطلاق التدريجي في Supabase (`isolation_config`).
- **التعديلات المطلوبة**: تنفيذ مصفوفة الاختبار الكاملة على قواعد 100k -> 500k -> 1M مريض / 5M سجل علائقي على أجهزة Android حقيقية (منخفض/متوسط/حديث) وWindows Desktop x64؛ إطلاق تجريبي مرحلي (`10% -> 25% -> 100%`) مع مراقبة `client_errors` و`get_advisors` واسترجاعات R2 وزمن RPC P95.
- **المخاطر**: ظهور حافة غير مرصودة في أجهزة قديمة عند ارتفاع حجم القاعدة المحلية.
- **الاعتماديات**: المراحل 0–9 جميعها.
- **خطة التراجع**: تفعيل Kill-Switches المذكورة في القسم 19 وإيقاف ترقية الإصدار الإلزامي ريثما تُعالج الأعطال المرصودة.
- **اختبارات القبول**: استيفاء كافة مؤشرات القبول P95 في القسم 20 لمدة أسبوع إطلاق تجريبي بصفر أخطاء مالية أو فقدان مزامنة.

---

## 19. Rollback Strategy

تعتمد استراتيجية التراجع الآمن على عدم حرق الجسور في أي طبقة (العميل، الخادم، R2، SQLite):
1. **أعلام الميزات عن بُعد (`Feature Flags / Kill-Switches`)**:
   - الإبقاء على مفاتيح التحكم لكل تحسين جديد (`serverMoneyCalcEnabled`، مسار القراءة عبر Worker Isolate، `localWindowEnabled`، `fastFirstSync`، ونظام Skeleton)، مع قدرة الخادم على إطفائها عن بُعد في `settings`/`isolation_config` خلال ثوانٍ دون انتظار تحديث متجر التطبيقات.
2. **التراجع في Supabase (`supabase/rollback/`)**:
   - تغطية الهجرات الناقصة (`0110..0115`) بملفات تراجع واضحة بجانب الملفات القائمة (`0122..0132`).
   - استخدام دوال `_v3` عند تغيير أي عقد RPC وتوجيه العملاء المحدَّثين لها مع بقاء `_v2` متاحةً؛ للتراجع يكفي إرجاع الدالة عبر ملف rollback أو تبديل التوجيه، **مع الامتناع عن حذف فهارس أو أعمدة قديمة إلا بعد استقرار الإصدار الجديد في الميدان**.
3. **التراجع في Cloudflare R2 (`dental-xray-worker.js`)**:
   - عند نشر العامل عبر `wrangler deploy`, يُحتفظ بسجل الإصدارات لإجراء `wrangler rollback` فورياً.
   - في تخزين الصور، يبحث العامل المحدث في `${tenantId}/thumb/<key>` ويسقط بسلاسة إلى المسار السابق `${tenantId}/<key>` أو `${tenantId}/full/<key>`، فلا تنقطع الصور القديمة إطلاقاً.
4. **التراجع في SQLite والإصدارات الميدانية**:
   - جميع تغييرات المخطط إضافية (`Additive`) وتعمل خلف `PRAGMA user_version`؛ وفي حال اكتشاف عطل حرج في APK جديد، يُنشر تحديث Patch يقرأ من الجداول والبيانات نفسها أو يستعيد النسخة الاحتياطية المشفرة المأخوذة قبل الترحيل دون مسح بيانات العيادة.

---

## 20. Acceptance Criteria (معايير الأداء المستهدفة — أهداف قبول وليست قياسات فعلية)

> **إقرار صريح**: جميع الأرقام والعتبات الواردة في هذا القسم هي **أهداف قبول هندسية (`Acceptance Targets`) يجب قياسها وتحقيقها بعد التنفيذ** وليست نتائج فعلية مُقاسة على النسخة الحالية.

### أ. مصفوفة معايير الأداء P95 المطلوبة

| العملية | الهدف العام (P95) | Android (منخفض/متوسط/حديث) | Windows Desktop x64 |
|---|---|---|---|
| **فتح قائمة المرضى محلياً (`Local`)** | `P95 < 300ms` | منخفض: `< 300ms` · متوسط/حديث: `< 180ms` | `< 120ms` |
| **تحميل الصفحة التالية (`Local`)** | `P95 < 250ms` | منخفض: `< 250ms` · متوسط/حديث: `< 120ms` | `< 80ms` |
| **البحث المحلي (`Local`)** | `P95 < 150ms` | `< 150ms` (باستخدام Keyset/FTS Worker) | `< 80ms` |
| **البحث السحابي (`Network`)** | `P95 < 500ms` *(دون زمن الشبكة الخارجي)* | زمن تنفيذ الخادم `PG <= 200–350ms` + فك ترميز Flutter `< 50ms` | زمن الخادم نفسه + فك `< 30ms` |
| **فتح الأرباح من الملخص المحلي (`Local`)** | `P95 < 300ms` | `< 300ms` (من `money_snapshots`) | `< 120ms` |
| **التمرير (`Local Rendering`)** | `60 FPS` على الجهاز المرجعي | `60 FPS` بثبات على 60Hz، وسلاسة `120 FPS` (دون هبوط تحت 60) على الشاشات الداعمة | `60 FPS`+ مع سحب النافذة والجداول الكبيرة |
| **الذاكرة (`RAM`)** | لا يوجد نمو غير محدود | استقرار Heap والصور (دون نمو متصاعد بعد تمرير 5000 بطاقة أو 100 صورة أشعة)، ضمن الحد المتفق عليه مع المالك | استقرار Heap دون تسرب مزودات `Provider.family` |
| **المزامنة (`Network + Local`)** | استئناف دون فقد أو تكرار | صفر عمليات مفقودة أو مكررة، `0` حجب لخيط الواجهة أثناء `mergePage`، `0` طلبات خلفية عند `paused` | نفس ضمان الاستئناف والاتساق |
| **المطابقة المالية (`Integrity`)** | صفر فروقات غير مفسرة | `0` فرق بين SQLite وSupabase و`money_snapshots` بعد تعديل/حذف/تعارض/انقطاع | نفس الضمان الدفتري التام |
| **Skeleton (`Rendering & Accessibility`)** | لا يوجد `Layout Shift` + هدف مقترح `CPU < 2%` *(يُقاس عملياً)* | صفر قفز تخطيط، صفر `Timer`/`Future.delayed`، `<= 8` عناصر متحركة، لا يظهر عند `< 180ms`، يتوقف في الخلفية | نفس الضمانات مع احترام `disableAnimations` |

### ب. التمييز المرجعي الإلزامي لمواصفات الأجهزة وحالات البدء
تُفصل القياسات عند الاختبار عبر محاور مستقلة تماماً:
1. **الأجهزة المرجعية المقترحة**:
   - **Android منخفض المواصفات (جهاز القبول الأساسي)**: ذاكرة 3–4 GB RAM، تخزين eMMC، معالج متوسط/اقتصادي (فئة Cortex-A55)، شاشة 60Hz، Android 8–11.
   - **Android متوسط المواصفات**: ذاكرة 6 GB RAM، تخزين UFS، شاشة 60/90Hz.
   - **Android حديث**: ذاكرة 8–12 GB RAM، شاشة 120Hz (ميزانية إطار `8.33ms`).
   - **Windows Desktop x64 متوسط المواصفات**: معالج رباعي/سداسي النواة x64، ذاكرة 8–16 GB RAM، قرص NVMe/SSD، Windows 10/11 بتكبير DPI `100% / 125% / 150%`. *(بقية منصات Desktop غير موجودة حالياً في المستودع ولا تدخل الاختبار ما لم يُقرر دعمها في القسم 22).*
2. **فصل مسارات القياس**:
   - **`Cold Start` مقابل `Warm Start`**: قياس من نقرة الأيقونة حتى تفاعلية الشاشة الأولى (يشمل اشتقاق PBKDF2 وفتح SQLCipher وبناء النشاط) منفصلاً عن العودة من الخلفية أو استئناف التخبئة.
   - **`Local` مقابل `Network`**: فصل زمن استعلام SQLite/Isolate وفك تشفير الصفحات عن زمن RTT الشبكة لـ Supabase/R2 (مع قياس زمن تنفيذ خادم PostgreSQL مستقلاً عبر `EXPLAIN ANALYZE`).

---

## 21. Testing Strategy (خطة الاختبار الشاملة 100k – 5M)

1. **اختبارات البيانات الضخمة العلائقية (`Relational Scale Benchmarks`)**:
   - عدم الاكتفاء بجدول واحد؛ بل توليد قواعد اختبار مترابطة عند 4 مستويات:
     - **100 ألف مريض** (~500 ألف سجل علائقي)
     - **500 ألف مريض** (~2.5 مليون سجل علائقي)
     - **1 مليون مريض** (~3.5–5 ملايين سجل علائقي)
     - **5 ملايين سجل موزع**: مثلاً `1M patients` + `1.2M appointments` + `1.6M records` + `400k debts & multi-installments` + `300k prosthetics` + `350k expenses` + `150k xrays` (تحت توزيع عدة عيادات وحسابات أعضاء).
2. **حزمة الاختبارات المالية والحتمية (`Financial Invariance Tests`)**:
   - عمليات متزامنة (`BEGIN IMMEDIATE` تحت تحميل قراءة/مزامنة في الخلفية).
   - مبالغ صغيرة جداً (`0.001` و`0.01`) ومبالغ كبيرة (ملايين)، نسبة طبيب `0%` و`100%`، وأرقام عربية `'١٢٥٠٫٧٥'`.
   - تعديل وحذف تعاقبي (`deleteEntryCascade`, `updateRecAmount`, `editDebt`) وحقن تعطل اصطناعي منتصف المعاملة.
   - انقطاع المزامنة منتصف الدفع/السحب، إعادة إرسال `opId` المكررة، وتعارض جهازين يعدلان الأقساط والسجلات أوفلاين (`paidAmount + remaining == totalAmount` و`doctorEarned` محفوظ بدقة).
   - مطابقة ثلاثية آلية: `SQLite Raw == SQLite money_snapshots == Postgres sync_rows == Postgres money_month_snapshots`.
3. **هرم اختبارات Flutter**:
   - **Unit Tests**: منطق النقود، تطبيع العربية (`normalizeSearchName`/`arNormSql`), دمج الأقساط و`recomputeDebts`, تقليم `compaction`, إدارة أفق `PullResume`.
   - **Widget Tests**: اختبار `AppSkeletonGate` (صفر وميض عند `< 180ms`، ظهور بعد `180ms`، سقف `8` عناصر، احترام `MediaQuery.disableAnimations`, إيقاف عند `AppLifecycleState.paused`, RTL/Dark Mode، حالات الخطأ والنجاح)، وقوائم Keyset والتمرير.
   - **Golden Tests**: مطابقة الأبعاد بين حالة `AppSkeleton` والمحتوى النهائي (إثبات عدم وجود `Layout Shift`) بالوضع الفاتح والداكن وRTL.
   - **Integration Tests (`integration_test/`)**: تدفقات حقيقية من الدخول والتمهيد -> البحث -> فتح المريض -> تحميل صور R2 -> تسجيل دفعة دين -> إغلاق وإعادة فتح -> مزامنة.
   - **Performance Tests**: توسيع `test/perf/scale_bench.dart` و`g3_isolate_probe.dart` إضافةً إلى قياسات DevTools Timeline وMemory على الأجهزة الحقيقية.
4. **مصفوفة السيناريوهات على مصفوفة الأجهزة (Android المنخفض / المتوسط / الحديث + Windows x64)**:
   - اختبار السيناريوهات الـ 9 إلزامياً على كل جهاز مرجعي: ① فتح التطبيق (Cold/Warm)، ② تحميل وتمهيد مليون إلى 5 ملايين سجل، ③ التمرير الطويل 100 صفحة متتالية، ④ البحث المتكرر السريع (محلياً وسحابياً)، ⑤ تحميل وتمرير صور الأشعة وفتح العارض، ⑥ مراقبة استهلاك RAM الذروي والمستقر، ⑦ Frame Rendering (P95/P99 Frame Build+Raster)، ⑧ انقطاع الإنترنت أثناء التعديلات والمزامنة، ⑨ استعادة المزامنة والتحقق من Zero Data Loss، إضافةً إلى اختبار البطارية والشبكة أثناء الخلفية على Android.

---

## 22. Open Decisions (القرارات المعتمدة من صاحب المشروع وحالة التنفيذ)

تم حسم جميع القرارات الإلزامية من صاحب المشروع بتاريخ `2026-11-18` وتنفيذها على فرع `feat/speed-scale` وفق ما يلي:

1. **الوحدات المالية والنسب داخل الشهر (`Integer Minor Units + حماية تعديل النسبة/العملة`)**:
   - **القرار المعتمد**: إبقاء وحدات الحساب الداخلية متوافقة (`kMinorPerUnit = 100`) مع دعم ديناميكي لمنازل العملة في العرض والتنسيق (`minorScaleForCurrency`، `formatEditableAmount`، وإغلاق فروق `toDouble`/`tryParse` بتجميع صحيح للأجزاء)، **ومنع التغيير الصامت بأثر رجعي في الشهر نفسه**: عند تغيير العملة أو نسبة الطبيب مع وجود قيود في الشهر الحالي يظهر تنبيه يخيّر بين البدء **من اليوم** أو **من الشهر القادم**.
   - **مواضع التنفيذ**: `lib/core/money.dart`، `lib/data/rates/rate_snapshot.dart`، `lib/features/settings/settings_screen.dart`، `lib/data/sync/merge/recompute.dart`.
2. **جداول الملخصات الشهرية (`Summary Tables`)**:
   - **القرار المعتمد**: تفعيل الاعتماد على `money_snapshots` المحلّي (مع إبطال محكوم بـ`mutationSeq` وعرض هجين بالـ`buildHybridYearView` حتى مئات الآلاف من السجلات) وتجهيز `money_month_snapshots` الخادمي أحادي المسح في `0133` مع إبقاء `serverMoneyCalcEnabled` بوضع التوافق الآمن حتى نشر `0133`.
3. **سياسة حذف السجلات (`يمنع الحذف نهائياً وعرض سجل تدقيق وإلغاء`)**:
   - **القرار المعتمد**: منع الحذف النهائي الصلب تماماً لكل السجلات السريرية والمالية؛ الإلغاء يتم بالختم (`_deleted = 1` + `_voidedAt`/`_voidedBy`/`_audit`)، استبدال `removeAt` في الأقساط بشاهدة قبر قابلة للدمج، تسجيل كل عملية في `audit_events` (`recordAudit`)، إضافة زر عرض سجل التدقيق من شاشة الديون، وتقييد `purge_expired` في `0133` على الكيانات المؤقتة (`appointments`, `queue`, `queue_patients`) فقط.
4. **الحد الأقصى للعمل دون إنترنت**:
   - **القرار المعتمد**: التحكم في المهلة عبر لوحة التحكم الخادمية (`verify_license.grace_days`) مع افتراض **7 أيام** عند غياب الإعداد في `0133`، مع الحفاظ على توافق العميل (`kDefaultGraceDays = 1` لالتزام عقد الاختبار `m194`).
5. **سقف ذاكرة Android الاقتصادية (`<= 4 GB RAM`)**:
   - **القرار المعتمد**: تكييف التطبيق للأجهزة ذات الذاكرة المحدودة عبر سقف `ImageCache` (`80` صورة / `32 MB` على Android)، تخفيض `cache_size` في SQLite إلى `-8192` (`8 MB`) على Android، تقليل كاش مصغرات الأشعة `_thumbCacheCap = 48` بمقاس `<= 240px`، وإضافة `cacheWidth` على العارض الشبكي والوحدات، وتفعيل R8/shrinkResources للـRelease.
6. **أقل إصدار Android مدعوم**:
   - **القرار المعتمد**: **`minSdk = 24` (Android 7.0)**، مُثبّتاً في `android/app/build.gradle.kts` مع توافق كامل مع أجهزة الحقل الأقدم.
7. **سياسة حل التعارضات بين الأجهزة**:
   - **القرار المعتمد**: تفعيل دمج الحقول عبر `_fmeta` داخل `case 'scalar'` في `merge_engine.dart`، تمرير `base:` في التعديلات المالية، ومنع تعديل إجمالي دين لما دون المدفوع، واستخدام `recomputeDebts` بعد الدمج، وإبقاء شواهد الأقساط بدلاً من `removeAt`.
8. **صور R2 المصغّرة ومتعددة المقاسات**:
   - **القرار المعتمد**: فصل مساري R2 في `dental-xray-worker.js` و`XrayPipeline`/`XrayStore`: نسخة مصغّرة فعلية (`${tenantId}/thumb/`) بتمرير `?v=thumb` والنسخة الكاملة (`${tenantId}/full/`) تُجلب عند فتح العارض فقط مع توافق كامل مع المسار الإرثي القديم.
9. **منصات Desktop المدعومة**:
   - **القرار المعتمد**: **Windows x64 و32-bit (x86) فقط**؛ معالجة `hardware_id.dart` لقراءة `MachineGuid` عبر Win32 FFI مع `RegGetValueW` (ثنائي المعمارية 64/WOW64) وارتداد `Process.run`.
10. **التحديث الإجباري للـAPK**:
    - **القرار المعتمد**: تجنّب أي تغيير يكسر الأجهزة الحالية وترك قرار التحديث الإجباري بيد صاحب المشروع؛ لذا حُفظت توافقية توقيعات RPC والعقود القائمة وملفات `0110..0132` بلا كسر.
11. **التمهيد الخفيف (`التهيد الخفيف`)**:
    - **القرار المعتمد**: دمجه نظيفاً في `0133` (`bootstrap_window` بدون تكرار مرحلة 0 + `max_file_seq` مفهرس + مرحلة 13 لبيانات الأشعة الوصفية) وتفعيل `consultServerForNewPatient` (`server_patient_precheck.dart`) في `AddRecordScreen._save`.
12. **إعداد `localWindowEnabled` الافتراضي**:
    - **القرار المعتمد**: التحسين السلمي باستبدال فحوصات `LIKE '%id%'` بـ`ownerClause` + `json_extract` وحماية الجداول المالية واللقطات في `retention.dart`.
13. **متانة SQLite على Android (`synchronous`)**:
    - **القرار المعتمد**: الحفاظ على **`PRAGMA synchronous = FULL`** لقاعدة البيانات المالية الرئيسية (`bootstrap.dart`) لعدم ضياع أي معاملة مالية عند فقد البطارية، مع استخدام `NORMAL` لكاش الصور المشفّر (`blob_vault.dart`) ونقل العمليات الثقيلة إلى Worker Isolate (`worker_db_isolate.dart`) مع `BEGIN IMMEDIATE` و`busy_timeout = 5000`.
14. **سلوك عامل R2 عند تعثر Supabase المؤقت**:
    - **القرار المعتمد**: اعتماد **نافذة التسامح المؤقتة للقراءات المصادق عليها** (`AUTH_STALE_GRACE_MS = 5 دقائق` في `dental-xray-worker.js`) لتقليل انقطاع عرض الأشعة، مع بقاء الحماية `fail-closed` لطلبات الكتابة والحذف وتصفية التخبئة بعد انتهاء النافذة.

*(راجع أيضاً: [MIGRATIONS_AUDIT_AR.md](file:///c:/Users/TIGER-2/Desktop/dentshine/docs/MIGRATIONS_AUDIT_AR.md) لتفاصيل تدقيق الهجرات الكامل من `#1` إلى `0133c` وSQLite `v101`.)*
