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
import 'db_sync.dart' show getMetaValue;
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
