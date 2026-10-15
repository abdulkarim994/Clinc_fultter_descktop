/// م478-ب — القفلُ الصلبُ للإخلاء (القسم 1-ج من الخطة).
///
/// **القرار المُلزم (من المالك، r3):** أيُّ إخلاءٍ محليٍّ قد يُنتج نقصاً
/// صامتاً في الأرباح أو الكشف التاريخي **يُمنَع** — ولا يُكتفى بتحذيرٍ
/// يمكن تجاوزه. لا يوجد زر «متابعة على مسؤوليتي».
///
/// القفلُ في الدالة لا في الواجهة فقط: `evictColdSafe` و`evictCold`
/// تفحصان القفلَ في بدايتهما وتعودان فوراً بـ
/// `EvictResult.blockedNoCoverage` **دون أي `DELETE`** إن كان مقفلاً.
/// هكذا يُقفَل كلُّ مستدعٍ حاليٍّ أو مستقبليّ (الزر، والمُرحِّل التلقائي
/// م486، وأيُّ استدعاءٍ من الصيانة).
///
/// فكُّ القفل: في م480 فقط، بعد اخضرارِ اختباراتِ التغطيةِ والشاهدِ
/// السالب، وبموافقةِ المالكِ الصريحةِ في PR تلك المرحلة.
library;

import '../db/local_db.dart' show LocalDb;
import 'feature_flags.dart' show coverageGuardEnabled;

/// شهرٌ مُخلى (كيان، شهر `yyyy-MM`) — للاسترجاع.
typedef EvictedMonth = ({String entity, String month});

/// نتيجةُ إخلاءٍ آمنٍ (التقريرُ الغنيّ).
typedef EvictReport = ({
  int freed,
  Map<String, int> perTable,
  List<EvictedMonth> months,
  String stopped, // '' إن نُفِّذ · سببُ التوقّف إن لا
});

const EvictReport kEvictNone =
    (freed: 0, perTable: {}, months: [], stopped: 'disabled');

/// نتيجةٌ صريحةٌ لعمليةِ إخلاءٍ — لا لبسَ فيها ولا أرقامَ سحرية.
sealed class EvictResult {
  const EvictResult();

  /// القفلُ الصلبُ مطبَّق: مُنع الإخلاءُ لعدمِ موثوقيةِ التغطيةِ المالية.
  /// لم يُحذف أيُّ صفّ.
  static const blockedNoCoverage = EvictBlocked._('noCoverage');

  bool get blocked => this is EvictBlocked;
  bool get ok => this is EvictOk;
}

/// نُفِّذت العمليةُ (قد يكون المحذوفُ صفراً).
final class EvictOk extends EvictResult {
  const EvictOk(this.freed, {this.report});

  /// عددُ الصفوفِ المحذوفةِ فعلاً.
  final int freed;

  /// تقريرُ `evictColdSafe` الغنيُّ، إن وُجد.
  final EvictReport? report;
}

/// مُنعت العمليةُ بالقفلِ الصلب.
final class EvictBlocked extends EvictResult {
  const EvictBlocked._(this.reason);

  /// سببُ المنع (`noCoverage` حتى م480).
  final String reason;
}

/// هل التغطيةُ الماليةُ موثوقةٌ بما يكفي للسماحِ بالإخلاء؟
///
/// تعود `true` فقط إذا اجتمعت الثلاثة (القسم 1-ج):
/// (أ) نسخةُ الكودِ تحوي حارسَ م480 (الثابتُ المُجمَّع
///     `kCoverageGuardShipped`)،
/// (ب) جدولُ `evicted_months` موجودٌ ومهاجَر،
/// (ج) العلَمُ `coverageGuardEnabled` مفعَّل.
///
/// غيابُ أيٍّ منها = مقفل.
bool financialCoverageReliable(Map<String, Object?> cfg, [LocalDb? db]) {
  // (أ) — حارسُ م480 مشحونٌ (قُلِبَ بموافقةِ المالكِ 2026-10-16).
  if (!kCoverageGuardShipped) return false;
  // (ج) — العلَمُ الصريحُ (مفعَّلٌ بقرارِ المالكِ 2026-10-16).
  if (!coverageGuardEnabled(cfg)) return false;
  // (ب) — جدولُ evicted_months موجودٌ (هجرةُ م480).
  if (db != null) {
    try {
      final rows = db.query(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='evicted_months'",
      );
      if (rows.isEmpty) return false;
    } catch (_) {
      return false;
    }
  }
  return true;
}

/// ثابتٌ مُجمَّع: قُلِبَ `true` في م480 بموافقةِ المالكِ الصريحةِ (2026-10-16)
/// بعدَ اخضرارِ اختباراتِ التغطيةِ والشواهدِ السالبةِ.
const bool kCoverageGuardShipped = true;
