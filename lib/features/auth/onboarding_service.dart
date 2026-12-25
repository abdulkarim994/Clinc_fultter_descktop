/// منطق الإعداد الإلزامي لأول مرة + مسح بيانات الحساب — التوأم الحرفي لـ
/// services/onboarding.service.js (+ دلالات clearLocalData للتبديل).
///
/// القاعدة (حالة + صحة بيانات معاً): الإعداد مكتمل ⇔ (بيانات الحساب صحيحة)
/// **و** (علم الإكمال مضبوط لهذا الـ uid). صحة البيانات هي الحارس الرئيسي:
/// بيانات ناقصة ⇒ غير مكتمل مهما كان العلم؛ بيانات صحيحة وعلم غير مضبوط
/// (حساب قديم) ⇒ ترحيل: نضبط العلم تلقائياً فلا نحبس مكتملاً بالخطأ.
library;

import '../../data/db/local_db.dart';
import '../../data/db/schema_sql.dart' show migrationTables;

typedef JMap = Map<String, Object?>;

/// م180/٦ — اسم العلامة التجارية (بديل «طب الأسنان الرقمي» في كل التطبيق).
const kAppBrandName = 'DENTSHINE';

/// اسم المركز الافتراضي — لا يُعدّ إعداداً صحيحاً (توأم DEFAULT_CONFIG).
///
/// م180/٦ — **قيمتان لا واحدة**: الاسم الجديد والقديم معاً. حسابٌ قديم
/// اسمُ مركزه «طب الأسنان الرقمي» (الافتراضي وقتها) يجب أن يبقى **غير
/// مكتمل الإعداد** كما كان — ولو حذفنا القديمة لاعتُبر مكتملاً خطأً
/// ودخل التطبيق باسمٍ نائب.
const defaultCenterName = kAppBrandName;
const legacyDefaultCenterName = 'طب الأسنان الرقمي';

/// هل بيانات الحساب صحيحة؟ اسم مركز حقيقي (غير فارغ وغير الافتراضي) +
/// عيادة واحدة على الأقل — isAccountConfigured حرفياً.
bool isAccountConfigured(Map<String, Object?>? config) {
  if (config == null) return false;
  final name = '${config['centerName'] ?? ''}'.trim();
  final clinics = [
    for (final c in (config['clinics'] as List? ?? const []))
      if ('$c'.trim().isNotEmpty) '$c',
  ];
  final nameOk =
      name.isNotEmpty &&
      name != defaultCenterName &&
      name != legacyDefaultCenterName;
  return nameOk && clinics.isNotEmpty;
}

String _flagKey(String uid) => 'dental_setup_complete:$uid';
const _lastUidKey = 'dental_last_uid';

/// علم الإكمال الدائم لكل uid — مخزَّن في metadata (device-local، لا يُزامن)
/// توأم localStorage per-uid.
bool isSetupFlagSet(LocalDb db, String? uid) {
  if (uid == null || uid.isEmpty) return false;
  final row = db.queryFirst('SELECT value FROM metadata WHERE key = ?', [
    _flagKey(uid),
  ]);
  return '${row?['value'] ?? ''}' == '1';
}

void markSetupComplete(LocalDb db, String? uid) {
  if (uid == null || uid.isEmpty) return;
  db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES (?, '1', datetime('now'))",
    [_flagKey(uid)],
  );
}

void clearSetupComplete(LocalDb db, String? uid) {
  if (uid == null || uid.isEmpty) return;
  db.execute('DELETE FROM metadata WHERE key = ?', [_flagKey(uid)]);
}

/// م191/ز — **خطوة المعالج الجارية** داخل `app.config` (تُزامَن عمداً).
///
/// العلة التي يسدّها: الخطوة ١ تكتب اسم المركز والعيادات في `app.config`
/// **فوراً** قبل المعالجات والمختبرات. فمن أغلق التطبيق عندها كان
/// [isAccountConfigured] يراه صحيحاً (اسمٌ وعيادة موجودان) فيختم
/// [isSetupComplete] العلمَ ترحيلاً ويدخله التطبيقَ **بلا معالجةٍ ولا
/// مختبر** — وهو «الحساب الناقص» بعينه.
///
/// القيمة تتصاعد ولا تعود: ١ بعد المركز · ٢ بعد المعالجات · ٣ بعد المختبرات.
/// علامات المراحل اللاحقة تميّز سؤال النسب الاختياري وخطوة الشعار الاختيارية؛
/// فـ٣ مع `setupLogoPending` لا يعني أن الإعداد اكتمل بعد.
const kSetupStepKey = 'setupStep';
const kSetupRateChoicePendingKey = 'setupRateChoicePending';
const kSetupLabsPendingKey = 'setupLabsPending';
const kSetupLogoPendingKey = 'setupLogoPending';
const kSetupCurrencyPendingKey = 'setupCurrencyPending';
const kSetupRollbackKey = 'setupRollback';

const _setupOwnedFields = <String>[
  'centerName',
  'clinics',
  'services',
  'servicePrices',
  'labs',
  'labTypesByLab',
  'payments',
  'ratesEnabled',
  'currency',
  'clinicRates',
  'clinicRatePeriods',
];

/// لقطات الحقول التي قد يغيّرها المعالج، لا قاعدة المرضى أو سجلاتها.
Map<String, Object?> captureSetupRollback(Map<String, Object?> config) {
  final present = [
    for (final key in _setupOwnedFields)
      if (config.containsKey(key)) key,
  ];
  return {
    'present': present,
    'values': {for (final key in present) key: config[key]},
  };
}

/// استرجاع الإعداد السابق عند إلغاء معالجٍ جزئي قبل الخروج.
/// إن كان المعالج قديماً ولا يحمل لقطةً أصلية، تزال فقط حقول إعداد الحساب.
void restoreSetupRollback(Map<String, Object?> config) {
  final raw = config[kSetupRollbackKey];
  final present = raw is Map && raw['present'] is List
      ? (raw['present'] as List).map((e) => '$e').toSet()
      : <String>{};
  final values = raw is Map && raw['values'] is Map
      ? Map<String, Object?>.from(raw['values'] as Map)
      : <String, Object?>{};
  const emptyDefaults = <String, Object?>{
    'centerName': '',
    'clinics': <String>[],
    'services': <String>[],
    'servicePrices': <String, Object?>{},
    'labs': <String>[],
    'labTypesByLab': <String, Object?>{},
    'payments': <String>[],
    'ratesEnabled': false,
    'currency': '',
    'clinicRates': <String, Object?>{
      'version': 1,
      'clinics': <String, Object?>{},
    },
    'clinicRatePeriods': <Map<String, Object?>>[],
  };
  for (final key in _setupOwnedFields) {
    config[key] = present.contains(key) && values.containsKey(key)
        ? values[key]
        : emptyDefaults[key];
  }
  config[kSetupRollbackKey] = false;
  config[kSetupStepKey] = 0;
  config[kSetupRateChoicePendingKey] = false;
  config[kSetupLabsPendingKey] = false;
  config[kSetupLogoPendingKey] = false;
  config[kSetupCurrencyPendingKey] = false;
}

/// آخر خطوةٍ اجتازها المعالج (0 = لم يبدأ أو حسابٌ قديم بلا مفتاح).
int setupStepOf(Map<String, Object?>? config) =>
    int.tryParse('${config?[kSetupStepKey] ?? ''}') ?? 0;

/// الخطوة التي يُستأنف عندها المعالج (0..2).
int setupResumeStep(Map<String, Object?>? config) {
  final s = setupStepOf(config);
  return s < 1 ? 0 : (s > 2 ? 2 : s);
}

/// معالجٌ بدأ ولم يبلغ نهايته ⇒ الحساب ناقصٌ مهما بدت بياناته صحيحة.
bool setupInProgress(Map<String, Object?>? config) {
  if (config?[kSetupRateChoicePendingKey] == true ||
      config?[kSetupLabsPendingKey] == true ||
      config?[kSetupLogoPendingKey] == true ||
      config?[kSetupCurrencyPendingKey] == true) {
    return true;
  }
  final s = setupStepOf(config);
  return s >= 1 && s < 3;
}

/// القرار النهائي (يعتمد على الحالة + صحة البيانات): بيانات ناقصة ⇒ غير
/// مكتمل؛ بيانات صحيحة وعلم غير مضبوط ⇒ ترحيل (نضبط العلم) ونعتبره مكتملاً.
///
/// م191/ز — استثناءٌ واحد يسبق الترحيل: معالجٌ جارٍ ([setupInProgress]).
/// العلم المضبوط يغلب دائماً — فمن أتمّ الإعداد لا يُعاد إليه أبداً.
bool isSetupComplete(LocalDb db, String? uid, Map<String, Object?>? config) {
  if (!isAccountConfigured(config)) return false;
  if (isSetupFlagSet(db, uid)) return true;
  if (setupInProgress(config)) return false;
  markSetupComplete(db, uid);
  return true;
}

// ── تبديل الحساب ومسح بياناته (دلالات clearLocalData) ───────────────────────

String? lastUid(LocalDb db) {
  final row = db.queryFirst('SELECT value FROM metadata WHERE key = ?', const [
    _lastUidKey,
  ]);
  final v = '${row?['value'] ?? ''}';
  return v.isEmpty ? null : v;
}

void setLastUid(LocalDb db, String? uid) {
  db.execute(
    "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
    "VALUES (?, ?, datetime('now'))",
    [_lastUidKey, uid ?? ''],
  );
}

/// م33 — تعافي الملكية الذاتي (علة «بيانات الحساب القديم تظهر عند الفتح»):
/// الصفوف القديمة كُتبت **بلا ختم مالك** وعبارة العزل تقبلها لأي حساب،
/// وتتبّع «آخر حساب» لم يكن موجوداً في الدخولات القديمة فالتبديل لا
/// يُكشف. عند أول إقلاع/دخول بلا آخر-حساب مسجل:
///   • cloud: الصفوف المتسخة بلا مالك (تعديلات غير مدفوعة لجلستك) تُختم
///     بالحساب الحالي حمايةً لها؛ النظيفة بلا مالك وصفوف الحسابات الأخرى
///     تُمسح؛ ويُصفَّر مؤشر السحب فتُعاد البيانات الحقيقية من الخادم
///     (مسار السحب-أولاً م18).
///   • local (بلا سحابة): لا خادم يعوّض — تُختم كل الصفوف بلا مالك
///     بالحساب الحالي (جهاز مستخدم واحد) ولا يُمسح شيء.
/// ثم يسجَّل آخر حساب فلا يعود المسار «مجهول المصدر» أبداً.
/// [claimDirty]: عند **استعادة الجلسة** (نفس الجلسة التي كتبت الصفوف)
/// تُختم المتسخة بلا مالك حمايةً؛ عند **دخول جديد** لا استمرارية جلسة —
/// قد تعود لحساب سابق — فلا تُختم.
///
/// م-خروج آمن (قرار المالك: لا خروج ولا تبديل مع تغييراتٍ غير مُزامَنة) —
/// 🔴 **لا يُحذف صفٌّ متسخٌ أبداً** هنا: الصفُّ المتسخ تعديلٌ لم يصل الخادم،
/// وحذفُه فقدٌ نهائي لا يعوّضه سحب. فالحذفُ مقصورٌ على النظيفة
/// (`_dirty = 0`) التي يحملها الخادم أصلاً. وأيُّ متسخٍ بلا مالك أو لحسابٍ
/// آخر يُترك كما هو، وبوابةُ الدخول (`countForeignPending` في
/// `account_cleaner.dart`) تمنع دخولَ حسابٍ آخر فوقه قبل هذه الدالة.
void healOwnershipAtBoot(
  LocalDb db,
  String uid, {
  required bool cloud,
  bool claimDirty = true,
}) {
  if (uid.isEmpty) return;
  for (final t in migrationTables) {
    try {
      if (cloud) {
        if (claimDirty) {
          db.execute(
            'UPDATE $t SET owner_uid = ? '
            'WHERE owner_uid IS NULL AND _dirty = 1',
            [uid],
          );
        }
        db.execute(
          'DELETE FROM $t WHERE (owner_uid IS NULL '
          'OR (owner_uid IS NOT NULL AND owner_uid <> ?)) '
          'AND IFNULL(_dirty, 0) = 0',
          [uid],
        );
      } else {
        db.execute('UPDATE $t SET owner_uid = ? WHERE owner_uid IS NULL', [
          uid,
        ]);
      }
    } catch (_) {
      /* جدول بلا هذه الأعمدة — تخطَّ */
    }
  }
  if (cloud) {
    // تصفير مؤشر السحب ⇒ الدورة التالية تسحب بيانات الحساب كاملة.
    //
    // م199 — كان يستهدف جدول `metadata` والمؤشر يسكن `sync_meta`
    // (`getMetaValue`/`setMetaValue` في db_sync.dart) — جدولان مختلفان.
    // فآليةُ الاستعادة الموثَّقة هنا كانت **لا تفعل شيئاً** بصمت: يبقى
    // المؤشر متقدّماً على جهازٍ عاد لحسابٍ سابق فلا يُسحب تاريخُه أبداً.
    // نحذف من الجدول الصحيح، ونُبقي القديم أيضاً لأن نسخاً قديمة قد
    // كتبته هناك.
    try {
      db.execute("DELETE FROM sync_meta WHERE key = 'sync.cursor.txid'");
    } catch (_) {
      /* best-effort */
    }
    try {
      db.execute("DELETE FROM metadata WHERE key = 'sync.cursor.txid'");
    } catch (_) {
      /* best-effort */
    }
  }
  setLastUid(db, uid);
}

/// مسح **كامل** لبيانات الحساب المحلية — يُستدعى عند دخول حساب **مختلف**
/// (كشف التبديل السلطوي في الأصل): الجداول الثمانية + مؤشر السحب + الظلال
/// + الحجر الصحي + طوابير الصور، فلا تتسرب بيانات حساب سابق. لا يمس ملفات
/// صور الأشعة على القرص (يتكفل بها المستدعي عبر XrayStore عند اللزوم).
void wipeAllAccountData(LocalDb db) {
  for (final t in migrationTables) {
    try {
      db.execute('DELETE FROM $t');
    } catch (_) {
      /* جدول غائب — تخطَّ */
    }
  }
  // إصلاح ثغرة تسرّب: `migrationTables` ثمانيةٌ فقط ويفوتها جدولا
  // `employees` (رواتب الموظفين) و`expenses` (المصروفات) — وكلاهما
  // بياناتٌ ماليةٌ حساسة تخصّ الحساب. بلا مسحهما يرى الحساب الجديد
  // (بعد تبديلٍ سلطوي) رواتبَ ومصروفاتِ الحساب السابق. يُمسحان صراحةً.
  for (final t in ['employees', 'expenses']) {
    try {
      db.execute('DELETE FROM $t');
    } catch (_) {
      /* جدول غائب — تخطَّ */
    }
  }
  for (final t in [
    'conflict_log',
    'sync_meta',
    'sync_queue',
    'pending_uploads',
    'active_patient_cache_activity',
    'active_patient_cache_provenance',
    'active_patient_appointment_snapshot',
    'active_patient_appointment_suppressed',
  ]) {
    try {
      db.execute('DELETE FROM $t');
    } catch (_) {
      /* اختياري */
    }
  }
  // مفاتيح المزامنة/الحُرّاس في metadata (المؤشر، الظلال، الحجر، الطوابير)
  // — نُبقي هوية الجهاز وساعة HLC وأعلام الإعداد per-uid.
  try {
    db.execute(
      "DELETE FROM metadata WHERE key LIKE 'sync.%' "
      "OR key LIKE 'shadow:%' "
      "OR key LIKE 'dental_%xray%' "
      "OR key LIKE 'dental_superseded%' "
      "OR key LIKE 'dental_deleted%' "
      "OR key LIKE 'xray.upload.reserved.%' "
      // إصلاح تبديل الحساب (حرج): حصة التخزين واستهلاكه المخبَّآن،
      // وتخبئة الرخصة — كلاهما per-account ولم يكونا ضمن أنماط المسح،
      // فيتسرّبان للحساب الجديد: مقياسٌ يعرض حصة الحساب السابق (فيرفع
      // الجديد الممتلئ)، ورخصةٌ تحكم بحقوق حسابٍ آخر. يُمسحان مع بياناته.
      "OR key LIKE 'xray.storage.%' "
      "OR key LIKE 'license.%' "
      // فتتراكم هاشات مرور **كل** حساب استُعمل على الجهاز إلى الأبد. على
      // لوحيّ عيادة مشترك هذا أرشيف اعتمادات. يُمسح مع بيانات الحساب.
      "OR key = 'local_auth_accounts' "
      "OR key = 'local_auth_session'",
    );
  } catch (_) {
    /* best-effort */
  }
}
