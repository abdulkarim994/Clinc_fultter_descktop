/// ============================================================================
///  Sync feature flags — functional port of services/sync/featureFlags.js
/// ============================================================================
///
///  The original layers env parsing + localStorage overrides + staged rollout
///  on top of boolean gates. The Dart port keeps the same GATES and semantics
///  (per-entity override → rollout set → global default) with programmatic
///  setters instead of Vite env/localStorage plumbing.
///
///  Defaults mirror the original's production defaults:
///    • SYNC_V2            : ON  (the delta engine is the wired path)
///    • FIELD_MERGE global : OFF — لكن قائمة الطرح FIELD_MERGE_ROLLOUT
///      **مشحونة في مصدر الأصل مفعّلة للكيانات الثمانية كلها** (بما فيها
///      `settings`)، فالدمج الحقلي/البنيوي هو المسار الإنتاجي الفعلي —
///      انظر featureFlags.js §Commit 4 وthe rollout const at line ~400.
///      م18: نقلُها فارغةً كان علة «إعدادات الحساب وخطط العلاج لا تظهر»:
///      أي كتابة إعدادات محلية قبل أول سحب تجعل LWW بالقيمة الكاملة يحجب
///      config الحساب نزولاً (kept-local) ويمسحه دفعاً.
///    • FIELD_MERGE_VERIFY : OFF (dual-run divergence logging)
///    • PHONE_IDENTITY     : OFF (legacy TRIM(name) patient keys)
///    • COLD_FETCH         : OFF (server augmentation of sparse searches)
library;

/// قائمة الطرح الإنتاجية — التوأم الحرفي لـ FIELD_MERGE_ROLLOUT في
/// featureFlags.js (كل كيان أُدرج هناك بعد نجاح حزمته الخاصة):
/// `new Set(['patients','appointments','xrays','records','prosthetics',
///           'debts','queue_patients','settings'])`
const Set<String> kFieldMergeRolloutDefault = {
  'patients',
  'appointments',
  'xrays',
  'records',
  'prosthetics',
  'debts',
  'queue_patients',
  'settings',
};

class SyncFlags {
  /// م-عزل الهوية — **الافتراضي ON** (كان OFF حرفيةً للأصل): البناء
  /// السحابي (build_cloud.sh) يمرّر PHONE_IDENTITY=1 أصلاً، فبياناتُ
  /// الإنتاج مكتوبةٌ بمفاتيح الهوية p:هاتف:اسم؛ توحيدُ الافتراضي معها
  /// يمنع تشغيل عميلٍ يفصم الهوية. `resetForTest` يبقى OFF عمداً كخطّ
  /// أساسٍ للاختبارات القديمة (مفاتيح TRIM(name) الموروثة).
  bool phoneIdentity = true;
  bool coldFetch = false;

  /// م474 — تمهيدُ الذيلِ (أحدثُ الإدخالاتِ أوّلاً) والقراءةُ الباردةُ
  /// (بحثٌ اسميٌّ + ملفٌّ عند الفتح). ثلاثةُ مفاتيحَ مستقلّةٍ — إطفاءُ أيٍّ
  /// منها مخرجُ طوارئٍ فوريٌّ يعيد السلوكَ القديمَ حرفياً (تمهيدُ الأشهرِ
  /// والخلفيةُ كما هما). الغيابُ تشغيلٌ (كسابقةِ `recentFirst` في م473).
  bool tailBoot = true;
  bool coldNameSearch = true;
  bool historyOnOpen = true;

  /// Phase H — CLINIC_XRAY_ISOLATION: يغيّر **القراءة فقط** (معرض أشعة
  /// المريض داخل عيادة يعرض صورها الموسومة بها + القديمة غير الموسومة —
  /// لا فقد صور أبداً). وسم البيانات نفسه دائم التفعيل.
  /// م35 — **قرار مالك v12**: العزل الكامل بالعيادة مفعّل افتراضياً
  /// (كان مطفأً حرفيةً للأصل قبل القرار).
  bool clinicXrayIsolation = true;

  bool syncV2 = true;


  /// م487 — تجاوزٌ صريحٌ لعلَمِ النافذةِ الساخنةِ في الاختبارات:
  /// `null` = الافتراضيّ الإنتاجيُّ (مفعَّلٌ). تُخفض `false` في اختباراتِ
  /// المسارِ العامِّ القديمة كي تُجرّب السحبَ الكاملَ لا تمهيدَ النافذة.
  bool? hotWindowOverride;

  /// Global field-merge default (row entities + settings/app.config).
  bool fieldMerge = false;

  /// Dual-run verify mode: legacy result applied, divergences logged.
  bool fieldMergeVerify = false;

  /// Gradual rollout stage: entities force-enabled regardless of the global —
  /// تُشحن بقائمة الإنتاج (توأم الثابت FIELD_MERGE_ROLLOUT في الأصل).
  final Set<String> fieldMergeRollout = <String>{...kFieldMergeRolloutDefault};

  /// Explicit per-entity overrides — win over rollout AND global
  /// (including `false` = instant rollback, exactly like the LS override).
  final Map<String, bool> fieldMergeOverride = <String, bool>{};

  void resetForTest() {
    phoneIdentity = false;
    coldFetch = false;
    tailBoot = false;
    coldNameSearch = false;
    historyOnOpen = false;
    clinicXrayIsolation = true; // م35 — قرار مالك: العزل الافتراضي

    syncV2 = true;
    hotWindowOverride = null;
    fieldMerge = false;
    fieldMergeVerify = false;
    // «إعادة الضبط» تعيد وضع الشحن الإنتاجي نفسه (لا صفراً مطلقاً) — كما
    // يعود متصفح بلا تجاوزات localStorage إلى قائمة الطرح المشحونة.
    fieldMergeRollout
      ..clear()
      ..addAll(kFieldMergeRolloutDefault);
    fieldMergeOverride.clear();
  }

  /// وضع ما-قبل-الطرح (اختبارات المسار القديم LWW حصراً): يفرغ قائمة
  /// الطرح ويطفئ الدمج الحقلي — يكافئ `FIELD_MERGE_&lt;ENTITY&gt;=0` للجميع.
  void disableFieldMergeForTest() {
    fieldMerge = false;
    fieldMergeVerify = false;
    fieldMergeRollout.clear();
    fieldMergeOverride.clear();
  }
}

final SyncFlags syncFlags = SyncFlags();

bool isPhoneIdentityEnabled() => syncFlags.phoneIdentity;
bool isColdFetchEnabled() => syncFlags.coldFetch;

/// م474 — مفاتيحُ الذيلِ والقراءةِ الباردة (الغيابُ تشغيلٌ في الإنتاج؛
/// `resetForTest` يطفئها لتبقى الاختباراتُ القديمةُ محكمةَ الإغلاق).
bool isTailBootEnabled() => syncFlags.tailBoot;

/// م475 — **المدةُ المركزيةُ** لتعريف «المريض النشط» (بالأشهر): المريضُ نشطٌ
/// إن كانت له زيارةٌ بتاريخ ≥ الآن − المدة. القيمةُ الافتراضية 6 (المعتمد)،
/// وتُقبل 3 أو 6 فقط — أيُّ قيمةٍ أخرى تُضبط على الافتراضي (فلا خطأَ صامتاً).
/// المصدرُ الوحيدُ لهذه القيمة؛ الخادمُ يُقيِّد الحدَّ نفسَه بين 1 و36 شهراً.
const int kActivePatientMonthsDefault = 6;
const List<int> kActivePatientMonthsAllowed = [3, 6];

int activePatientMonths(Map<String, Object?>? config) {
  final v = config?['activePatientMonths'];
  final n = v is num ? v.toInt() : int.tryParse('${v ?? ''}');
  if (n != null && kActivePatientMonthsAllowed.contains(n)) return n;
  return kActivePatientMonthsDefault;
}
bool isColdNameSearchEnabled() => syncFlags.coldNameSearch;
bool isHistoryOnOpenEnabled() => syncFlags.historyOnOpen;

/// Phase H — المعرض المعزول بالعيادة (الافتراضي مطفأ؛ الوسم دائم).
bool isClinicXrayIsolationEnabled() => syncFlags.clinicXrayIsolation;
bool isSyncV2Enabled() => syncFlags.syncV2;

/// Per-entity gate: explicit override wins, then rollout stage, then global.
bool isFieldMergeEnabled([String? entity]) {
  if (entity != null) {
    final per = syncFlags.fieldMergeOverride[entity];
    if (per != null) return per;
    if (syncFlags.fieldMergeRollout.contains(entity)) return true;
  }
  return syncFlags.fieldMerge;
}

bool isFieldMergeVerifyEnabled() => syncFlags.fieldMergeVerify;

/// م478-ب — أعلامُ النافذةِ الساخنة.
/// م487 — **مفعَّلةٌ افتراضياً** (الإصدارُ). تُقرأ من إعداداتِ التطبيقِ
/// (`sync.hot_window.*`) أو من `--dart-define`. `false` الصريحُ مخرجُ طوارئ.

/// `sync.hot_window.enabled` أو `--dart-define=HOT_WINDOW=1`. الافتراضي `true` (م487).
bool hotWindowEnabled(Map<String, Object?>? cfg) {
  final ov = syncFlags.hotWindowOverride;
  if (ov != null) return ov;
  const env = bool.fromEnvironment('HOT_WINDOW', defaultValue: false);
  if (env) return true;
  final v = cfg?['sync.hot_window.enabled'] ?? cfg?['hotWindowEnabled'];
  if (v == null) return true; // م487: الغيابُ ⇒ مفعَّلٌ.
  return v == true || v == 1 || v == '1' || v == 'true';
}

/// مدةُ النافذةِ الساخنةِ بالأشهر — الافتراضي 6، **مقيَّدٌ بين 3 و24**.
///
/// 🔴 خلافاً لـ `activePatientMonths` (التي تقبل `3` أو `6` فقط لأن حدَّ
/// المريضِ النشطِ يجب أن يبقى محصوراً)، فإنّ نافذةَ التمهيدِ قد تحتاج اتساعاً
/// حتى 24 شهراً (القسم 2-أ وسم `m478-ب`: clamp 3..24). فأيُّ عددٍ صحيحٍ
/// داخل المدى يُقبل ويُقيَّد، وغيرُ الصالحِ (أو الغائب) ⇒ الافتراضي 6.
///
/// المصادرُ بالترتيب: `sync.hot_window.months` ثم `hotWindowMonths` ثم
/// `activePatientMonths` (توافقٌ خلفيّ — لا إعدادان للشيءِ نفسِه في الإنتاج).
int hotWindowMonths(Map<String, Object?>? cfg) {
  final v = cfg?['sync.hot_window.months'] ??
      cfg?['hotWindowMonths'] ??
      cfg?['activePatientMonths'];
  final n = v is num ? v.toInt() : int.tryParse('${v ?? ''}');
  if (n == null) return kActivePatientMonthsDefault;
  return n.clamp(3, 24);
}

/// `sync.hot_window.rollups` — اللقطاتُ الماليةُ المختومة.
/// الافتراضي `true` (م487).
bool rollupsEnabled(Map<String, Object?>? cfg) {
  final v = cfg?['sync.hot_window.rollups'] ?? cfg?['rollupsEnabled'];
  if (v == null) return true; // م487: الغيابُ ⇒ مفعَّلٌ.
  return v == true || v == 1 || v == '1' || v == 'true';
}

/// `sync.hot_window.auto_evict` — المُرحِّلُ التلقائيُّ للإخلاء (م486).
/// الافتراضي `true` (م487).
/// ملاحظة: القفلُ الصلبُ في `eviction_lock.dart` يبقى الحارسَ النهائيَّ —
/// لا إخلاءَ دونَ تغطيةٍ ماليةٍ موثوقةٍ أبداً.
bool autoEvictEnabled(Map<String, Object?>? cfg) {
  final v = cfg?['sync.hot_window.auto_evict'] ?? cfg?['autoEvictEnabled'];
  if (v == null) return true; // م487: الغيابُ ⇒ مفعَّلٌ.
  return v == true || v == 1 || v == '1' || v == 'true';
}

/// `sync.hot_window.tier2_ttl_days` — مدةُ بقاءِ الطبقةِ 2 (المجلوبةِ
/// بالبحثِ مؤقتاً) قبل تنظيفِها، بالأيام. الافتراضي 7، مقيَّدٌ بين 1 و90.
int tier2TtlDays(Map<String, Object?>? cfg) {
  final v = cfg?['sync.hot_window.tier2_ttl_days'] ?? cfg?['tier2TtlDays'];
  final n = v is num ? v.toInt() : int.tryParse('${v ?? ''}');
  if (n == null) return 7;
  return n.clamp(1, 90);
}

/// م479 — `sync.statement.paged` — الكشفُ الماليُّ المحصورُ (المجاميعُ بـ SQL
/// والصفوفُ بصفحاتٍ).
/// م487 — الافتراضي `true` (التطابقُ الذهبيُّ بالقرشِ 100% تحقق في م479).
/// يعالج خطراً قائماً (تجمّدُ الكشفِ على المدى الطويل). وإطفاؤُه يعيد
/// المسارَ الحاليَّ حرفياً.
bool statementPagedEnabled(Map<String, Object?>? cfg) {
  const env = bool.fromEnvironment('STATEMENT_PAGED', defaultValue: false);
  if (env) return true;
  final v = cfg?['sync.statement.paged'] ?? cfg?['statementPagedEnabled'];
  if (v == null) return true; // م487: الغيابُ ⇒ مفعَّلٌ.
  return v == true || v == 1 || v == '1' || v == 'true';
}

/// م480 — علَمُ حارسِ التغطيةِ الماليةِ.
///
/// يُفعَّل صراحةً بقرارِ المالكِ (2026-10-16): «فعّل صريح العلم — حالياً كل
/// البيانات تجريبي». الافتراضي `true` — الإطفاءُ الصريحُ فقط يعيد القفلَ.
/// يُقرأ من `sync.coverage_guard.enabled` أو `coverageGuardEnabled` أو
/// `--dart-define=COVERAGE_GUARD=0` للإطفاءِ.
bool coverageGuardEnabled(Map<String, Object?>? cfg) {
  const env = bool.fromEnvironment('COVERAGE_GUARD', defaultValue: true);
  if (!env) return false;
  final v =
      cfg?['sync.coverage_guard.enabled'] ?? cfg?['coverageGuardEnabled'];
  if (v == null) return true; // الافتراضي: مفعَّل (بقرار المالك).
  return v == true || v == 1 || v == '1' || v == 'true';
}
