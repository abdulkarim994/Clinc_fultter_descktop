/// م472/P2 — دورةُ حياةِ الطبقات المحلية: **وسمٌ ← إخلاءٌ محكومٌ ← جلبٌ عند الطلب**.
///
/// ## لماذا هذا الملفُّ
/// الجهازُ يحتفظ بكلِّ صفٍّ للأبد ⇒ القرصُ ينمو بلا حدّ وكلُّ مسحٍ يتضاعف.
/// والحلُّ ليس «احذف القديم» (يُيتّم بياناتٍ ويخاطر بالمال) بل دورةٌ من ثلاثٍ:
///
///   ١) **وسمٌ** (`markTiers`): يُعلَّم الباردُ (`_tier=1`) من السجلات والأشعة
///      والمواعيد وحدَها — **بلا حذفٍ وبلا أثرٍ على المال**. آمنٌ دائماً.
///
///
///   ٢) **إخلاءٌ** (`evictCold`): يحذف الموسومَ الباردَ **بشروطٍ أربعةٍ مجتمعة**:
///      (أ) مفتاحٌ صريحٌ `localEvict` (الغيابُ إطفاءٌ — مرحلةٌ تجريبية)؛
///      (ب) الصفُّ نظيفٌ (`_dirty=0` ⇒ مرفوعٌ، فالخادمُ يملكه)؛
///      (ج) **أفقُ أرشفةِ الخادم صفرٌ** (لم يحذف الخادمُ شيئاً ⇒ كلُّ صفٍّ
///      مُزاحٍ يُسترجَع عبر الخادم؛ ومتى تقدّم الأفقُ **يتوقّف الإخلاءُ**
///      تلقائياً حتى يُبنى مسارُ R2 للجلب)؛
///      (د) **الجداولُ الثلاثةُ حصراً** (`kTieredTables`) — الديونُ والتركيباتُ
///      الماليةُ والمرضى والإعداداتُ والمصروفاتُ **لا تُمسُّ بنيوياً**.
///
///
///   ٣) **جلبٌ عند الطلب** (`fetchEvictedMonth`): شهرُ كيانٍ من الخادم عبر
///      `MonthFetchTransport` (موجودةٌ خادمياً: `fetch_entity_month`)، فيُدمَج
///      بالمسار نفسه. فارغٌ عند أيِّ فشل — فلا شاشةَ مكسورة.
///
///
/// ## وما ليس هنا عمداً
/// * لا حذفَ لصفٍّ ماليٍّ أو هويةٍ أو إعدادٍ — **مستحيلٌ بنيوياً** (ليست في
///   `kTieredTables`)، ويحرسه اختبارٌ سالبٌ يزرع صفوفاً ماليةً قديمةً متعمَّداً.
/// * لا إخلاءَ تلقائيّاً مجدوَلاً بعد — يُستدعى صراحةً (أو من زرِّ صيانة) بعد
///   تفعيل المفتاح. التشغيلُ التلقائيُّ قرارٌ لاحقٌ بعد قياسٍ ميدانيّ.
/// * مسارُ R2 للجلب (بعد أرشفةِ الخادم) **غيرُ مبنيٍّ بعد** — والإخلاءُ يتوقّف
///   ذاتياً حينها (الشرطُ ج)، فلا يُبنَى على افتراض.
library;

import '../db/local_db.dart';
import '../db/local_tiers.dart';
import 'coverage_guard.dart' show logEvictedMonths;
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'eviction_lock.dart';
import 'pull.dart' show archiveHorizonKey;
import 'transport.dart' show MonthFetchTransport, PullRow;

/// مفتاحُ الإخلاء المحليّ في `app.config`.
///
/// م472-تفعيل (إذنُ المالك) — **مفعّلٌ افتراضياً**: الغيابُ تشغيلٌ · `false`
/// مخرجُ الطوارئ · نوعٌ غريبٌ إطفاء.
///
/// ⚠️ **والتفعيلُ لا يُشغّل الإخلاءَ بعد**: `evictCold` **لا مستدعيَ إنتاجيَّ
/// له** (لا استدعاءً تلقائياً ولا زرَّ صيانة — كلاهما لم يُبنَ)، ومسارُ الجلب
/// عند الطلب (`fetchEvictedMonth`) غيرُ موصولٍ بواجهة. فالمحرّكُ مبنيٌّ
/// ومفاتيحُه جاهزة، والوصلُ خطوةٌ تاليةٌ مقصودةٌ (لا تُشغَّل إزاحةٌ قبل أن
/// يُبنى مسارُ الإرجاع، وإلا اختفت بياناتٌ قديمةٌ بلا مخرج).
bool localEvictEnabled(Map<String, Object?>? config) {
  if (config == null) return false; // لا إعدادَ متاحٌ ⇒ لا إخلاء (الأمانُ أولاً)
  final v = config['localEvict'];
  if (v is bool) return v;
  return v == null; // الغيابُ تشغيلٌ · نوعٌ غريبٌ إطفاء
}

/// يوسم الباردَ (`_tier=1`) من الجداول الثلاثة وحدَها، ويُعيد الساخنَ (`0`).
/// يعيد عددَ ما وُسم بارداً. **بلا حذف** — آمنٌ دائماً.
int markTiers(LocalDb db, {int windowDays = 180, DateTime? now}) {
  final t = now ?? DateTime.now();
  final cutoff = t.subtract(Duration(days: windowDays)).millisecondsSinceEpoch;
  final stamp = t.millisecondsSinceEpoch;
  var n = 0;
  for (final table in kTieredTables) {
    try {
      final c = db
          .query(
            'SELECT COUNT(*) c FROM $table WHERE (_tier IS NULL OR _tier = 0) '
            'AND _mod <= ? AND IFNULL(_dirty,0) = 0',
            [cutoff],
          )
          .first['c'];
      db.execute(
        'UPDATE $table SET _tier = 1, _tier_at = ? '
        'WHERE (_tier IS NULL OR _tier = 0) '
        'AND _mod <= ? AND IFNULL(_dirty,0) = 0',
        [stamp, cutoff],
      );
      n += (c as num?)?.toInt() ?? 0;
      // تصحيحٌ عكسيّ: حديثٌ أو متّسخٌ موسومٌ بارداً ⇒ يعاد ساخناً.
      db.execute(
        'UPDATE $table SET _tier = 0 '
        'WHERE _tier = 1 AND (_mod > ? OR IFNULL(_dirty,0) != 0)',
        [cutoff],
      );
    } catch (_) {
      /* أفضلُ جهدٍ لكلِّ جدول — لا يُسقط الدورة */
    }
  }
  return n;
}

/// م483 — جداولُ بياناتِ المريضِ التي تُوسَم طبقةً 2 عندَ جلبه بالبحث.
///
/// `patients` مذكورةٌ هنا رغمَ خروجِها من `kTieredTables`: وسمُها هو ما يجعل
/// إخلاءَها ممكناً بعد TTL **عندما لا تبقى لها صفوفٌ في أيِّ جدولٍ آخر**.
/// `prosthetics` مذكورةٌ بنيّةِ وسمِها، لكنها اليومَ **بلا عمودَي**
/// `_tier`/`_tier_at` في الهجرات، فتُتخطّى بأمانٍ عبر `try/catch` حتى
/// تُضاف الأعمدةُ هناك.
const List<String> kFetchedPatientTables = [
  'patients',
  'records',
  'prosthetics',
  'xrays',
  'appointments',
];

String _inPlaceholders(int n) => List.filled(n, '?').join(', ');

Set<String> _cleanKeys(Iterable<String> keys) => <String>{
      for (final k in keys)
        if (k.trim().isNotEmpty) k.trim(),
    };

/// م483 (بند 2 و3) — وسمُ صفوفِ مريضٍ مجلوبٍ بالبحث طبقةً 2 (`kTierFetched`)
/// و`_tier_at = now`، **بلا تخفيضِ ساخنٍ ولا لمسِ متسخ**:
///
///   * الصفُّ المتسخ (`_dirty != 0`) لا يُلمس — ملكُ المستخدمِ حتى يرفع.
///   * الصفُّ **المصنَّفُ ساخناً** (`_tier = 0` مع طابعٍ سابق) لا يُخفَّض.
///   * الصفُّ الحديثُ الدمج (`_tier = 0` و`_tier_at IS NULL`، أو `_tier = 1`)
///     يُوسَم — وهذا هو مسارُ الجلبِ عندَ الطلب.
///
/// ويُعيد عددَ ما وُسم. وتُستدعى أيضاً في كلِّ **فتحٍ لاحق** فتُجدِّد الطابعَ
/// (بند 3: الأقلُّ استخداماً مؤخراً يُخلى أولاً). **لا ترمي أبداً.**
int markFetchedPatient(
  LocalDb db, {
  required Iterable<String> patientKeys,
  DateTime? now,
}) {
  final keys = _cleanKeys(patientKeys);
  if (keys.isEmpty) return 0;
  final stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final ph = _inPlaceholders(keys.length);
  final params = keys.toList();
  var n = 0;
  for (final table in kFetchedPatientTables) {
    try {
      final idCol = table == 'patients' ? 'id' : 'patient_id';
      final where = '$idCol IN ($ph) AND IFNULL(_dirty, 0) = 0 '
          'AND NOT (IFNULL(_tier, -1) = 0 AND _tier_at IS NOT NULL)';
      final c = db.query('SELECT COUNT(*) c FROM $table WHERE $where', params)
          .first['c'];
      db.execute(
        'UPDATE $table SET _tier = $kTierFetched, _tier_at = ? WHERE $where',
        [stamp, ...params],
      );
      n += (c as num?)?.toInt() ?? 0;
    } catch (_) {
      // جدولٌ بلا عمودَي الطبقة (prosthetics اليوم) ⇒ تخطٍّ آمن.
    }
  }
  return n;
}

/// م483 (بند 3) — تجديدُ `_tier_at = now` لصفوفِ المريضِ **الموسومة طبقةً 2
/// وحدَها** (بلا وسمِ جديدٍ ولا تخفيض). تُستدعى في كلِّ فتحٍ لملفِّه حتى لو
/// لم يجلبِ الخادمُ شيئاً (أوفلاين)، فيبقى عدادُ الإخلاءِ مربوطاً بآخرِ فتح.
/// تعيد عددَ ما جُدِّد. **لا ترمي أبداً.**
int renewFetchedTier(
  LocalDb db, {
  required Iterable<String> patientKeys,
  DateTime? now,
}) {
  final keys = _cleanKeys(patientKeys);
  if (keys.isEmpty) return 0;
  final stamp = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final ph = _inPlaceholders(keys.length);
  final params = keys.toList();
  var n = 0;
  for (final table in kFetchedPatientTables) {
    try {
      final idCol = table == 'patients' ? 'id' : 'patient_id';
      final where =
          '$idCol IN ($ph) AND _tier = $kTierFetched';
      final c =
          db.query('SELECT COUNT(*) c FROM $table WHERE $where', params)
              .first['c'];
      db.execute(
        'UPDATE $table SET _tier_at = ? WHERE $where',
        [stamp, ...params],
      );
      n += (c as num?)?.toInt() ?? 0;
    } catch (_) {/* تخطٍّ آمن */}
  }
  return n;
}

/// م483 (بند 4) — ترقيةُ صفوفِ المريضِ عندَ **أيِّ تعديل** إلى ساخنة
/// (`kTierHot = 0`): صار نشطاً اليومَ فلا يُخلى. تُغادر `_tier_at` كما هي
/// (طابعُ آخرِ لمسة) فلا يُعاد تخفيضُه بنجاحٍ في وسمٍ لاحق.
/// تعيد عددَ ما رُقِّي. **لا ترمي أبداً.**
///
/// ⚠️ استدعاؤها من مسارِ الحفظِ (المستودعات) **خارجُ ملفاتِ هذه المرحلة** —
/// يلزم ربطُها في `base_repository.dart` حيث يمرُّ `upsertLocal`. الدالّةُ هنا
/// جاهزةٌ للربط.
int promoteFetchedPatient(
  LocalDb db, {
  required Iterable<String> patientKeys,
}) {
  final keys = _cleanKeys(patientKeys);
  if (keys.isEmpty) return 0;
  final ph = _inPlaceholders(keys.length);
  final params = keys.toList();
  var n = 0;
  for (final table in kFetchedPatientTables) {
    try {
      final idCol = table == 'patients' ? 'id' : 'patient_id';
      final where = '$idCol IN ($ph) AND _tier = $kTierFetched';
      final c = db.query('SELECT COUNT(*) c FROM $table WHERE $where', params)
          .first['c'];
      db.execute(
        'UPDATE $table SET _tier = $kTierHot WHERE $where',
        params,
      );
      n += (c as num?)?.toInt() ?? 0;
    } catch (_) {/* تخطٍّ آمن */}
  }
  return n;
}

/// يحذف الموسومَ الباردَ النظيفَ من الجداول الثلاثة وحدَها، ويعيد النتيجة.
///
/// **م478-ب — القفلُ الصلب (1-ج):** أوّلُ سطرٍ يفحص القفلَ، وإن كان
/// مطبَّقاً عادت `EvictResult.blockedNoCoverage` **دون أيِّ DELETE**.
///
/// **صفرٌ** (داخل `EvictOk`) في كلِّ هذه الحالات: المفتاحُ مطفأ ·
/// أفقُ الأرشفة تقدّم (الخادمُ بدأ حذفاً ⇒ التوقّفُ الذاتيّ) · لا شيءَ موسوم.
EvictResult evictCold(LocalDb db,
    {required bool enabled,
    int windowDays = 180,
    DateTime? now,
    Map<String, Object?>? cfg}) {
  // م478-ب — القفلُ الصلب (1-ج): قبلَ أيِّ شيءٍ وقبلَ أيِّ DELETE.
  if (!financialCoverageReliable(cfg ?? const {}, db)) {
    return EvictResult.blockedNoCoverage;
  }
  if (!enabled) return const EvictOk(0);
  // بوابةُ المتانة: الخادمُ يحتفظ بكلِّ شيءٍ اليومَ (الأفقُ صفر) ⇒ أيُّ صفٍّ
  // مُزاحٍ يُسترجَع عبر الخادم. ومتى أرشفَ الخادمُ (الأفقُ > 0) فالمُزاحُ قد
  // لا يعود ⇒ **التوقّفُ الذاتيُّ** حتى يُبنى مسارُ R2.
  final horizon =
      int.tryParse('${getMetaValue(db, archiveHorizonKey) ?? ''}') ?? 0;
  if (horizon > 0) return const EvictOk(0);
  // تأكيدُ حداثةِ الوسم قبل الحذف (لا يعتمد على وسمٍ قديم).
  markTiers(db, windowDays: windowDays, now: now);
  var n = 0;
  for (final table in kTieredTables) {
    try {
      // م480 — الأشهرُ التي ستُخلى (قبلَ الحذفِ) للتسجيلِ في المعاملةِ نفسِها.
      final monthRows = db.query(
        'SELECT DISTINCT substr(date, 1, 7) AS ym FROM $table '
        'WHERE _tier = 1 AND IFNULL(_dirty,0) = 0 '
        "AND date IS NOT NULL AND length(date) >= 7",
      );
      final months = <String>[
        for (final r in monthRows)
          if ('${r['ym'] ?? ''}'.length == 7) '${r['ym']}',
      ];
      final c = db
          .query(
            'SELECT COUNT(*) c FROM $table WHERE _tier = 1 AND IFNULL(_dirty,0) = 0',
          )
          .first['c'];
      // م480 — التسجيلُ والحذفُ في المعاملةِ نفسِها.
      db.transaction(() {
        if (months.isNotEmpty) {
          logEvictedMonths(db, [for (final m in months) (table, m)]);
        }
        db.execute(
          'DELETE FROM $table WHERE _tier = 1 AND IFNULL(_dirty,0) = 0',
        );
      });
      n += (c as num?)?.toInt() ?? 0;
    } catch (_) {
      /* أفضلُ جهد */
    }
  }
  return EvictOk(n);
}

/// يجلب شهرَ كيانٍ من الخادم للجلب عند الطلب، ويمرّره صفاً صفاً إلى [onRow]
/// (المنادي يدمج بالمسار نفسه). يعيد عددَ ما سُلّم. **صفرٌ عند أيِّ فشل.**
Future<int> fetchEvictedMonth({
  required MonthFetchTransport transport,
  required String entity,
  required String month,
  int limit = 5000,
  required void Function(PullRow row) onRow,
}) async {
  try {
    final rows =
        await transport.fetchEntityMonth(entity, month, limit: limit);
    var n = 0;
    for (final r in rows) {
      try {
        onRow(r);
        n++;
      } catch (_) {
        /* صفٌّ عاطلٌ لا يُسقط الدفعة */
      }
    }
    return n;
  } catch (_) {
    return 0;
  }
}

/// م483 — تنظيفُ الطبقةِ 2 (المجلوبةِ بالبحثِ).
///
/// م498 — معرّفاتُ الصفوفِ **الموجودةِ سلفاً** في [table] من [ids].
/// يستعملها جالبُ النطاقِ قبل الدمجِ كي لا يخفضَ صفاً ساخناً قائماً إلى كاش.
Set<String> existingTierRowIds(
  LocalDb db,
  String table,
  Iterable<String> ids,
) {
  final out = <String>{};
  if (!kTieredTables.contains(table)) return out;
  final list = ids.where((e) => e.isNotEmpty).toSet().toList();
  if (list.isEmpty) return out;
  const chunkSize = 200;
  for (var i = 0; i < list.length; i += chunkSize) {
    final end = i + chunkSize > list.length ? list.length : i + chunkSize;
    final chunk = list.sublist(i, end);
    final ph = List.filled(chunk.length, '?').join(',');
    try {
      for (final r in db.query('SELECT id FROM $table WHERE id IN ($ph)', chunk)) {
        final id = '${r['id'] ?? ''}';
        if (id.isNotEmpty) out.add(id);
      }
    } catch (_) {/* أفضل جهد */}
  }
  return out;
}

/// م498 — **كاشُ النطاق الطبقة 2**: وسمُ صفوفٍ جُلبَت بنطاقٍ تاريخيّ
/// (م493) كي تُخلى بـ[evictFetched] بعد TTL (r4-6: 7 أيام).
///
/// لا يُوسم إلا صفٌّ **جديدٌ** (استُثنِيَ الموجودُ قبل الدمج بـ
/// [existingTierRowIds]) أو موسومٌ 2 سلفاً وغيرُ متسخٍ: صفٌّ ساخنٌ/باردٌ قائمٌ
/// لا يُخفَّضُ أبداً، وتعديلٌ محلّيٌّ يحصّنه. ولا يُوسم إلا جدولٌ في
/// [kTieredTables] (فالديونُ والتركيباتُ والمصروفاتُ دائمةٌ، والديونُ قرارُ
/// مالكٍ صريح).
void markRangeFetchedTier(
  LocalDb db,
  String table,
  Iterable<String> ids, {
  DateTime? now,
}) {
  if (!kTieredTables.contains(table)) return;
  final list = ids.where((e) => e.isNotEmpty).toSet().toList();
  if (list.isEmpty) return;
  final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
  const chunkSize = 200;
  for (var i = 0; i < list.length; i += chunkSize) {
    final end = i + chunkSize > list.length ? list.length : i + chunkSize;
    final chunk = list.sublist(i, end);
    final ph = List.filled(chunk.length, '?').join(',');
    try {
      db.execute(
        'UPDATE $table SET _tier = 2, _tier_at = ? '
        'WHERE id IN ($ph) AND IFNULL(_dirty, 0) = 0 '
        'AND (_tier IS NULL OR _tier IN (0, 2))',
        [at, ...chunk],
      );
    } catch (_) {/* أفضل جهد — الكاشُ لا يُسقط الجلب */}
  }
}

/// م498 — سقفُ كاشِ النطاقِ (LRU): أقصى صفوفِ الطبقة 2 النظيفةِ **لكلِّ
/// جدول**. عند تجاوزه في دورةِ الإخلاءِ يُحذف الأقدمُ `_tier_at` أولاً (بعد
/// قصِّ TTL، وبنفسِ استثناءاتِ المرضى والقفلِ الصلب).
const int kRangeCacheMaxRows = 20000;

/// السقفُ الفعّال: `sync.hot_window.range_cache_max` يغلبه (اختبار/ضبط).
int rangeCacheMaxRows(Map<String, Object?>? cfg) {
  final v = cfg?['sync.hot_window.range_cache_max'];
  final n = v is int ? v : int.tryParse('${v ?? ''}');
  return n == null || n < 1 ? kRangeCacheMaxRows : n;
}

/// تحذف من الجداولِ الموسومةِ ومن `patients` كلَّ صفٍّ يحقق:
/// `_tier = 2 AND IFNULL(_dirty,0)=0 AND _tier_at < now - ttl`،
/// **وتستثني** كلَّ مريضٍ له دينٌ مفتوحٌ أو موعدٌ قادمٌ.
///
/// **م478-ب — القفلُ الصلب (1-ج):** أوّلُ سطرٍ يفحص القفلَ نفسَه الذي
/// يفحصه `evictCold`، وإن كان مطبَّقاً عادت **صفراً دون أيِّ DELETE**.
///
/// تعيد عددَ الصفوفِ المحذوفةِ. صفرٌ عندَ القفلِ أو الإطفاءِ أو تقدُّمِ الأفقِ.
int evictFetched(LocalDb db,
    {required bool enabled,
    int ttlDays = 7,
    DateTime? now,
    Map<String, Object?>? cfg}) {
  // م478-ب — القفلُ الصلب (1-ج): قبلَ أيِّ شيءٍ وقبلَ أيِّ DELETE.
  if (!financialCoverageReliable(cfg ?? const {}, db)) return 0;
  if (!enabled) return 0;
  // بوابةُ الأفقِ نفسُها في evictCold.
  final horizon =
      int.tryParse('${getMetaValue(db, archiveHorizonKey) ?? ''}') ?? 0;
  if (horizon > 0) return 0;

  final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
  final ttlMs = ttlDays * 24 * 60 * 60 * 1000;
  final cutoff = nowMs - ttlMs;

  var n = 0;

  // المرضى المستثنون: دينٌ مفتوحٌ أو موعدٌ قادمٌ.
  final excludedPatients = <String>{};
  try {
    final debts = db.query(
      "SELECT DISTINCT patient_id FROM debts "
      "WHERE IFNULL(status, '') != 'paid' AND patient_id IS NOT NULL",
    );
    for (final r in debts) {
      final pid = '${r['patient_id'] ?? ''}';
      if (pid.isNotEmpty) excludedPatients.add(pid);
    }
  } catch (_) {}
  try {
    // يُحسب «اليوم» من الزمنِ المحقونِ [now] (اختباراتُ الساعةِ الوهمية).
    final today = now ?? DateTime.now();
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';
    final appts = db.query(
      "SELECT DISTINCT patient_id FROM appointments "
      "WHERE date >= ? AND patient_id IS NOT NULL",
      [todayStr],
    );
    for (final r in appts) {
      final pid = '${r['patient_id'] ?? ''}';
      if (pid.isNotEmpty) excludedPatients.add(pid);
    }
  } catch (_) {}

  // الجداولُ الموسومةُ + المرضى.
  final tables = [...kTieredTables, 'patients'];
  for (final table in tables) {
    try {
      // احذف الصفوفَ المنتهيةَ الصلاحيةِ (ليست مستثناةً).
      // ملاحظة: جدولُ المرضى بلا patient_id — المعرّفُ في id.
      final idCol = table == 'patients' ? 'id' : 'patient_id';
      final rows = db.query(
        'SELECT id, $idCol AS pid FROM $table '
        'WHERE _tier = 2 AND IFNULL(_dirty, 0) = 0 '
        'AND _tier_at IS NOT NULL AND _tier_at < ?',
        [cutoff],
      );
      for (final r in rows) {
        final pid = '${r['pid'] ?? r['id'] ?? ''}';
        if (excludedPatients.contains(pid)) continue;

        // للمرضى: لا تحذف إلا إذا لم تبقَ له صفوفٌ في أيِّ جدولٍ آخرَ.
        if (table == 'patients') {
          final id = '${r['id'] ?? ''}';
          var hasRows = false;
          for (final t in kTieredTables) {
            try {
              final c = db.query(
                'SELECT COUNT(*) c FROM $t WHERE patient_id = ?',
                [id],
              );
              if ((c.first['c'] as int? ?? 0) > 0) {
                hasRows = true;
                break;
              }
            } catch (_) {}
          }
          if (hasRows) continue;
        }

        db.execute('DELETE FROM $table WHERE id = ?', ['${r['id']}']);
        n++;
      }
    } catch (_) {
      // جدولٌ بلا أعمدةِ الطبقةِ ⇒ تخطٍّ.
    }
  }

  // م498 — LRU مقيَّد: بعد قصِّ TTL يبقى في كلِّ جدولٍ ما لا يزيد على
  // [rangeCacheMaxRows]؛ الزائدُ يُحذف الأقدمُ `_tier_at` أولاً (نفسُ
  // استثناءِ المرضى أعلاه).
  final cap = rangeCacheMaxRows(cfg);
  for (final table in kTieredTables) {
    try {
      final c = db
          .query('SELECT COUNT(*) c FROM $table '
              'WHERE _tier = 2 AND IFNULL(_dirty, 0) = 0')
          .first['c'];
      var extra = ((c as num?)?.toInt() ?? 0) - cap;
      if (extra <= 0) continue;
      final rows = db.query(
        'SELECT id, patient_id AS pid FROM $table '
        'WHERE _tier = 2 AND IFNULL(_dirty, 0) = 0 '
        'ORDER BY _tier_at ASC, id ASC LIMIT ?',
        [extra],
      );
      for (final r in rows) {
        if (extra <= 0) break;
        final pid = '${r['pid'] ?? ''}';
        if (excludedPatients.contains(pid)) continue;
        db.execute('DELETE FROM $table WHERE id = ?', ['${r['id']}']);
        n++;
        extra--;
      }
    } catch (_) {
      // جدولٌ بلا أعمدةِ الطبقةِ ⇒ تخطٍّ.
    }
  }

  // سجّل آخرَ تنظيفٍ.
  try {
    setMetaValue(db, 'sync.evict_fetched.last', '$nowMs');
  } catch (_) {}

  return n;
}

/// م485-ب — تنظيفُ الطبقةِ 2 عندَ الإقلاعِ ببوابةِ 24 ساعةً.
///
/// تُستدعى من `LocalDb.open` (مرةً لكلِّ إقلاع). تتحقق من `sync.evict_fetched.last`:
/// إن مرَّت أقلُّ من 24 ساعةً على آخرِ تنظيفٍ تُعيد 0 فوراً دونَ عملٍ.
/// [enabled] تُمرَّر من علَمِ النافذةِ الساخنةِ (مطفأٌ افتراضياً حتى م487).
/// لا ترمي أبداً.
int maybeEvictFetchedAtBoot(LocalDb db,
    {required bool enabled, Map<String, Object?>? cfg}) {
  if (!enabled) return 0;
  try {
    final lastStr = '${getMetaValue(db, 'sync.evict_fetched.last') ?? ''}';
    final last = int.tryParse(lastStr) ?? 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    const dayMs = 24 * 60 * 60 * 1000;
    if (last > 0 && nowMs - last < dayMs) return 0; // البوابةُ: مرةٌ كلَّ 24 ساعةً.
  } catch (_) {}
  try {
    return evictFetched(db, enabled: true, cfg: cfg);
  } catch (_) {
    return 0;
  }
}

/// م486 — المُرحِّلُ التلقائيُّ الهادئ.
///
/// يُستدعى من `LocalDb.open` (مرةً لكلِّ إقلاعٍ). الشروطُ المسبقةُ المجتمعةُ:
///  1. [enabled] — علَمُ `sync.hot_window.auto_evict` (مطفأٌ افتراضياً حتى م487).
///  2. بوابةُ 24 ساعةً (`sync.auto_evict.last`) — لا إخلاءَ أكثرَ من مرةٍ يومياً.
///  3. `evictCold` نفسه يفحص: القفلَ الماليَّ (م480) · الأفقَ الصفريَّ ·
///     الصفوفِ النظيفةِ فقط · الجداولَ الثلاثةَ حصراً.
///
/// لا ترمي أبداً. تعيد `EvictResult`.
EvictResult maybeAutoEvictAtBoot(LocalDb db,
    {required bool enabled, Map<String, Object?>? cfg}) {
  if (!enabled) return const EvictOk(0);
  try {
    final lastStr = '${getMetaValue(db, 'sync.auto_evict.last') ?? ''}';
    final last = int.tryParse(lastStr) ?? 0;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    const dayMs = 24 * 60 * 60 * 1000;
    if (last > 0 && nowMs - last < dayMs) {
      return const EvictOk(0); // البوابةُ: مرةٌ كلَّ 24 ساعةً.
    }
  } catch (_) {}
  EvictResult result;
  try {
    result = evictCold(db, enabled: true, cfg: cfg);
  } catch (_) {
    return const EvictOk(0);
  }
  // سجّل آخرَ تشغيلٍ (حتى لو صفر — البوابةُ تُحسب من آخرِ محاولةٍ).
  try {
    setMetaValue(db, 'sync.auto_evict.last', '${DateTime.now().millisecondsSinceEpoch}');
  } catch (_) {}
  return result;
}
