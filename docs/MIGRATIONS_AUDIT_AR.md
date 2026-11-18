# تقرير التدقيق الشامل لهجرات قواعد البيانات — Dentshine (`0001 → 0133c` + SQLite `v1 → v101`)

> **تاريخ التدقيق**: 2026-11-18  
> **النطاق**: جرد ومطابقة جميع هجرات PostgreSQL/Supabase (`qajgqatflmiiwqznxfha`) من البداية وحتى الحزمة الجديدة `0133`/`0133b`/`0133c`، إضافةً إلى فحص هجرات SQLite المحلّية (`v1 → v101`).  
> **سلامة الإنتاج**: تم الفحص على القاعدة الحيّة بوضع **قراءة فقط (READ-ONLY)** للكتالوج والمخطط، ولم تُطبَّق هجرة `0133`/`0133b`/`0133c` على الإنتاج بعدُ بانتظار المراجعة والنشر من لوحة/CLI Supabase.

---

## 1. الجرد الزمني الكامل لهجرات Supabase ونتائج المطابقة مع المستودع

أظهر فحص جدول `supabase_migrations.schema_migrations` (`90` سجلاً حيّاً) وكتالوج `pg_proc` / `pg_indexes` / `pg_trigger` مقارنةً بمجلد `supabase/migrations/` الصورة التالية:

1. **التأسيس المبكر (`#1 .. #11`) — قبل بدء التتبّع (`قبل 2026-07-30`)**:
   - الجداول والدوال الأساسية (`sync_rows` المقسّمة إلى `64` شريحة `sync_rows_p0..p63`، `applied_ops`، `user_data`، `bump_server_seq`، `hlc_is_newer`، `update_updated_at`، `pull_changes`، `apply_changes`، `purge_expired`، `purge_rows`). غير موجودة في `schema_migrations` ولا في ملفات المستودع؛ بدأ التوثيق الخطي من `0012`/`0014`.
2. **هجرات المستودع المبكرة غير المسجّلة في `schema_migrations` (`0012` و`0013`)**:
   - [0012_applied_ops_retention.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0012_applied_ops_retention.sql) و[0013_compaction_horizon.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0013_compaction_horizon.sql): طُبّقتا تاريخياً قبل تفعيل سجل الهجرات؛ بقي أثرهما الحي (`idx_applied_ops_applied_at` و`prune_applied_ops`، واستُبدل `device_cursors` بـ`device_sync_state` في `0022`).
3. **حزمة الأمان والأرشفة (`0014 .. 0031`)**:
   - `0014 .. 0022` و`0024 .. 0031`: مسجّلة بالكامل في `schema_migrations` ومطابقة.
   - `0023` ([0023_normalize_bool_flags.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0023_normalize_bool_flags.sql)): غائبة عن `schema_migrations` لكنها نُفّذت تاريخياً وأُزيلت جداول النسخ الاحتياطي الخاصة بها لاحقاً في `0087`.
4. **نظام التراخيص والإدارة — موجودة على القاعدة الحيّة فقط (`0032 .. 0048`, `20260805044034 .. 20260805045520`)**:
   - **17 هجرة حيّة** (`app_private.config`، `app_private.rate_limit`، `plans`، `subscriptions`، `activation_codes`، `storage_usage`، `devices`، `user_presence`، `notifications`، `admins`، `admin_audit`، `verify_license`، `activate_code`، ودوال `admin_*` مع سياسات RLS وتثبيت Advisor) مسجّلة في الإنتاج ولا توجد ملفاتها في `supabase/migrations/`.
5. **توسعة الترخيص والإدارة ومراقبة التخزين والعيادات (`0049 .. 0083`)**:
   - `0049 .. 0065` و`0067 .. 0083`: مسجّلة ومطبّقة.
   - `0066` ([0066_delete_account_complete.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0066_delete_account_complete.sql)): غير مسجّلة في `schema_migrations` لكنها **مطبّقة حيّاً** (`account_purge_gaps()` ومنطق `delete_my_account()`).
   - `0074b_storage_recount_avg` و`0074c_storage_avg_by_filecount` و`0078b_clinic_guard_precompute`: تصحيحات ساخنة على الإنتاج فقط ودُمج أثرها حيّاً.
6. **حزم التصلّب والتشغيل والقراءة الباردة (`0084 .. 0107`)**:
   - `0084` و`0085`: غير مسجّلتين لكنها مطبّقة حيّاً (`has_table_privilege` لـ`TRUNCATE` على `sync_rows` و`sync_rows_p0` لدورَي `anon` و`authenticated` = `false`).
   - `0086 .. 0098`: مطبّقة حيّاً (مع ملاحظة أنّ `0089..0095` و`0098` مسجّلة بـ`stmt_count = 0` لكن دوالها حيّة فعلاً).
   - `0099 .. 0102` (`pull_tail`، `search_patients_by_name`، `fetch_patient_history`، `list_active_patients`، `search_patients_paged`): غائبة عن `schema_migrations` لكنها موجودة في `pg_proc` وتعمل حيّاً.
   - `0106 .. 0107`: مسجّلتان بـ`stmt_count = 0` ومندمجتان في المستودع عبر `0110`–`0113`.
7. **حزمة السرعة والعزل ولقطات الأرباح (`0110 .. 0132`)**:
   - `0110 .. 0115`، `0120 .. 0125`، `0126 .. 0129`، `0132`: مسجّلة ومطبّقة.
   - `0125b` / `0125c`: غير مسجّلتين في `schema_migrations` لكنها مطبّقة (`64/64` شريحة صالحة لفهارس `idx_sync_rows_live_*` و`idx_sync_rows_open_debts` وفهارس `trgm`).
   - **`0130` (`0130_bootstrap_registry_scoped.sql`)**: طُبّقت ثم **تُراجع عنها حيّاً** بـ`rollback_0130_bootstrap_registry_scoped` (`20261023141943`)، ما يعني أنّ `bootstrap_window` الحيّة الحالية هي **`0127`**.
   - `0131` ([0131_money_fp_speed.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0131_money_fp_speed.sql)): غير مسجّلة في `schema_migrations` لكنها **مطبّقة حيّاً** (`idx_sync_rows_user_entity_datem` بـ`64/64` شريحة و`money_month_fp`/`get_money_snapshots`).
8. **الحزمة الجديدة قيد التسليم (`0133`, `0133b`, `0133c` + `rollback/0133`)**:
   - [0133_speed_scale_audit_fixes.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0133_speed_scale_audit_fixes.sql)
   - [0133b_speed_scale_partition_indexes.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0133b_speed_scale_partition_indexes.sql) (لـ`psql` مع `CONCURRENTLY`)
   - [0133c_speed_scale_partition_indexes_tx.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0133c_speed_scale_partition_indexes_tx.sql) (بديل داخل معاملة لمحرّر SQL)
   - [rollback/0133_speed_scale_audit_fixes.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/rollback/0133_speed_scale_audit_fixes.sql)
   - **قاعدة الحماية**: لم يُمسّ أي ملف من `0110` إلى `0132` (تظل محروسة باختبارات `s1` و`r1` و`s2` و`t3`).

---

## 2. فحص الحرّاس والانحدارات الأمنية والمنطقية وإصلاحاتها

### أ. حالة الدوال والحرّاس الرئيسية في `0133`
| الدالة | الحرّاس المتحقَّق من حفظها | التحديثات في `0133` |
|---|---|---|
| `verify_license(jsonb)` | `auth.uid()`، `user_presence`، `trial`، مقاعد الأجهزة `hw_id` (`device_seat_reused`)، `enforce_devices`/`max_devices`، `session_epoch`، `effective_features` (`max_clinics`/`active_clinics`)، `storage`، `SECURITY DEFINER SET search_path = ''` | الافتراض لـ`grace_days` يصبح **7 أيام** مع بقاء التحكّم الكامل من `app_private.config` (قرار المالك #4). |
| `purge_expired(int, int)` | حد أدنى `7` أيام (`0021`)، حارس الأجهزة النشطة (`0028`) بمستوى `180` يوماً (`GREATEST(..., 1)`)، عزل `my_tenant`/`my_clinics`/`can_see_row` (`0124`) | **قرار المالك #3**: تقييد الحذف الصّلب على الكيانات المؤقتة فقط `('appointments', 'queue', 'queue_patients')`؛ منع الحذف النهائي لكل السجلات المالية والسريرية. |
| `apply_changes(jsonb)` | `my_tenant`، `my_clinics`/`can_write_row`/`stored_row_hidden`/`stored_clinic_of`، حراس العيادات `0078b`/`0079`/`0081`/`0094`/`0095`، `hlc_clamp_future` (`0029`)، `applied_ops` معزولة (`0080`) | مسار `O(N)` بـ`jsonb[]` + `RETURNING server_seq, _hlc` (توفير 3 قراءات/عملية)، إغلاق `anon` (كان مفتوحاً حيّاً!) + إبقاء `authenticated` و`service_role`. |
| `pull_changes_v2(...)` | `my_tenant`، `my_clinics`، `v_lim <= 2000`، `archive_horizon` | رفع نافذة `device_sync_state` إلى `180` يوماً + إرجاع `seq_horizon`. |
| `compute_money_month(...)` & `m_*` | الحفاظ على معادلات المال لـ`0132` مع تصفير تحذيرات `search_path` (15 دالة) وإرجاع نفس البنية و`uses_fallback` | مسح أحادي مع فهارس `C`؛ قفل `app_private.m_*` بـ`REVOKE FROM public, anon, authenticated`. |
| `search_patients_v2(...)` & `norm_name` | التوقيع نفسه لـ`0110`/`0124` + ترتيب `similarity DESC` في الدلو `3` | إضافة فهرس `idx_sync_rows_pat_file_prefix_c` (`text_pattern_ops`) وتطابق طي المسافات `' +'` مع Dart. |
| `bootstrap_window(...)` | التوافق الكامل `SECURITY INVOKER` + `can_see_row` + مفتاح العيادات | التمهيد الخفيف (`max_file_seq` مفهرس، فصل استعلامات `refs`، إزالة التكرار في المرحلة 0، مرحلة `13` لبيانات `xrays` الوصفية دون `thumbnail_data`). |

### ب. العيوب الـ8 التي كشفها التدقيق وأُصلِحت قبل الإغلاق (`S1` – `S8`)
1. **`S1` (تكرار المرحلة 0 في `bootstrap_window`)**: استُبدل `UNION ALL` الموزَّع على 6 دلاء بذات `UNION` داخل `raw_ids` مع فرز وترقيم `keyset` على `(_ka = '', _kb = s.id)` بحيث يظهر كل مريض نشط **مرة واحدة فقط**.
2. **`S2` (حفظ تسلسل أرقام الملفات `v_maxfc`)**: أُزيل شرط `and not s._deleted` من حساب `v_maxfc` ومن فهرس `idx_sync_rows_pat_file_prefix_c` (`0133` و`0133b` و`0133c`) كي لا يُعاد استخدام رقم بطاقة مريض محذوف.
3. **`S3` (مسار التراجع في `rollback/0133`)**: استُبدلت نسخة `0130` من `bootstrap_window` في [rollback/0133_speed_scale_audit_fixes.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/rollback/0133_speed_scale_audit_fixes.sql) بالنسخة الحيّة **`0127`** حرفياً، مع منح `service_role` لـ`norm_name` و`apply_changes`.
4. **`S4` (GDPR / `account_purge_gaps()`)**: أُضيف تنظيف يتبع حذف الحساب `money_month_snapshots.user_id -> auth.users(id) ON DELETE CASCADE` وأُدرِجت `'client_errors'` داخل قائمة `account_purge_gaps()`.
5. **`S5` (صلاحيات `anon`/`authenticated` ووسم `hlc_clamp_future`)**: سُحبت صلاحيات `anon`/`public` عن `apply_changes`، و`hlc_clamp_future(text)` (مع تصحيح وسمها من `IMMUTABLE` إلى `STABLE` وإبقاء منحها لـ`authenticated` و`service_role` لأن `apply_changes` هي `SECURITY INVOKER`)، و`account_purge_gaps()`، ودالتَي المشغّل `assert_row_writable_in_grace()` و`admin_audit_append_only()`.
6. **`S6` (حذف الفهرس الميت `idx_sync_rows_member_pull`)**: أُزيل من `0133` و`0133b` و`rollback/0133` لأن الاستعلامات تعتمد على العمود الحقيقي `clinic_id` المغطى بفهرس `0121` الحيّ (`idx_sync_rows_user_clinic_txid_seq`).
7. **`S7` (تطابق البحث بين Dart وSQL)**: توحيد `norm_name` (`' +'`) مع `normalizeSearchName`، إضافة كسر التعادل `norm_name(...) collate "C"` داخل `fuzzy_b` في `search_patients_v2`، ومطابقة `FakeSyncServer` (`fake_server.dart`) لصيغة `sortKey` المرمّزة في الدلو 3.
8. **`S8` (التطبيق العملي للفهارس)**: استبدال `relkind in ('i', 'I')` في `0133b` بـ`relkind = 'i'` لتجنّب استدعاء `REINDEX INDEX CONCURRENTLY` على فهرس أب مجزّأ بعد فهرسة شرائحه الـ64، وإضافة [0133c_speed_scale_partition_indexes_tx.sql](file:///c:/Users/TIGER-2/Desktop/dentshine/supabase/migrations/0133c_speed_scale_partition_indexes_tx.sql) كبديل لمحرّر SQL.

### ج. ملاحظات معمارية قائمة على الإنتاج للمراجعة المستقبلية (خارج تغييرات `0133` غير المطلوبة)
- **`verify_license` تقرأ `auth.uid()`** لا `app_private.my_tenant()`: لأعضاء الفريق، تُستعمل سجلات اشتراك المستخدم نفسه ما لم تُوحَّد مستقبلاً.
- **`0053` (`license_allows_sync`) مقابل `0096` (`grace_write_days`)**: التحقّق المسبق في `apply_changes` يوقف الكتابة قبل وصولها لمحفّزات `grace_write_days` عند انتهاء الاشتراك؛ توحيدهما يتطلّب قراراً مخصصاً حول رمز الخطأ المتوافق مع الإصدارات القديمة.
- **فهرس مكرّر خارج `sync_rows`**: الجدول `public.subscriptions` يحوي `subscriptions_user_id_key` و`idx_subscriptions_user` على `(user_id)`؛ يمكن إسقاط الأخير بأمان لاحقاً.
- **مستشار الأمان (`auth_leaked_password_protection`)**: ميزة فحص كلمات المرور المسرّبة معطّلة حالياً في إعدادات Supabase Auth.

---

## 3. صحة قاعدة الإنتاج الحيّة (قراءة كتالوج فقط)

- **الفهارس المقسّمة (`sync_rows`)**: `17` فهرساً أباً، و**`64/64` شريحة صالحة وجاهزة لكل فهرس (`0` فهارس معطّلة أو غير مُلحقة)**. فهارس GIN الثلاثية (`idx_sync_rows_pat_*_trgm`) بحجم إجمالي ~`3.1 MB` بـ`0` مسحات قبل تطبيق `0133`.
- **سياسات RLS**: `43` سياسة حيّة عبر جداول العميل والإدارة كلها مغلفة بـ`(SELECT ...)`, و`0` تحذيرات `auth_rls_initplan`.
- **المشغّلات ومهام الجدولة**: `trg_sync_rows_seq`، `trg_sync_rows_grace_row`، `trg_sync_rows_license_gate` على `sync_rows` و64 شريحة؛ و3 مهام `pg_cron` نشطة (`prune_applied_ops_daily` كل يوم، و`audit_log_ttl_monthly` و`client_errors_ttl_monthly` لـ12 شهراً).

---

## 4. تدقيق وإصلاح هجرات SQLite المحلّية (`v1 → dbVersion = 101`)

فحصت مراجعة [schema_sql.dart](file:///c:/Users/TIGER-2/Desktop/dentshine/lib/data/db/schema_sql.dart) و[bootstrap.dart](file:///c:/Users/TIGER-2/Desktop/dentshine/lib/data/db/bootstrap.dart) و[migrations.dart](file:///c:/Users/TIGER-2/Desktop/dentshine/lib/data/db/migrations.dart) و[debts_repository.dart](file:///c:/Users/TIGER-2/Desktop/dentshine/lib/data/repositories/debts_repository.dart) المخاطر الخمسة التالية، **وتم إصلاحها جميعاً في الكود**:

1. **خطر ترقية القواعد القديمة (`idx_patients_file_code`)**: أُزيل `CREATE INDEX idx_patients_file_code` المبكر من `schemaSql` وبقي في مكانه الصحيح داخل `migrations.dart` **بعد** `ALTER TABLE patients ADD COLUMN file_code`.
2. **تجاوز قسرى لحارس `PRAGMA user_version` ووضع المتانة**: أُزيل التعديل القسري لـ`user_version` من `bootstrapSchema` لتنفرد `migrations.dart` برفعه فقط عند جاهزية المشغّلات، كما أُعيد `PRAGMA synchronous = FULL` لحماية السجل المالي عند انقطاع البطارية/التيار (بينما يحتفظ `blob_vault.dart` الخاص بالكاش بـ`NORMAL`).
3. **حارس `json_valid(data)` و`IFNULL(status, '') <> 'paid'`**: أُضيف `AND json_valid(data)` إلى مرحلتَي الترحيل `phaseH` و`phaseA2` وإلى استعلام `debts_repository.dart` مع `IFNULL(status, '') <> 'paid'`، وأُبقيت الفهارس الـ13 القديمة في `migrations.dart` غير جزئية كي تواصل خطط الاستعلام الحالية (`EXPLAIN QUERY PLAN`) استخدامها بسلاسة.
4. **ترقية FTS5 المانعة لفساد `VACUUM`**: جُعل `patients_fts` جدولاً بلا محتوى خارجي مع عمود `pid UNINDEXED` وتحديث مشغّلات `patients_fts` و`patients_tri` وإلزام إعادة بنائها عند الترقية إلى `101`.
5. **توسيع `expectedTriggers` في `migrations.dart`**: يشمل التحقّق الآن مشغّلات `patients_fts_*` و`patients_tri_*` وجميع مشغّلات `pa_*` (الـ15) و`moneySnapshotTriggerNames()` قبل رفع `PRAGMA user_version` إلى `101`.
