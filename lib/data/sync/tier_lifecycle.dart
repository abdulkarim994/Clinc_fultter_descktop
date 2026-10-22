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
///   ٢) **إخلاءٌ** (`evictCold`) — 🔴 **متقاعدٌ في P7** (يعيد صفراً دائماً ولا
///      يحذف شيئاً): كان يقرّر البرودةَ بـ`_mod` لا بتاريخ العمل. المسارُ الوحيدُ
///      للإخلاء صار `evictLocalWindow` في `space_maintenance.dart`. وصفُه القديم:
///      يحذف الموسومَ الباردَ **بشروطٍ أربعةٍ مجتمعة**:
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
import 'transport.dart' show MonthFetchTransport, PullRow;

/// مفتاحُ الإخلاء المحليّ في `app.config`.
///
/// P7 — 🔴 **مطفأٌ افتراضياً**: لا يُفعَّل إلا بالقيمة `true` الصريحة (منطقيةً).
/// الغيابُ إطفاء · `false` إطفاء · أيُّ نوعٍ آخرَ (نصّ `'true'`، رقم) إطفاء.
/// (كان م472-تفعيل يعدّ الغيابَ تشغيلاً — وهذا ما جعل المفتاحَ «مفعّلاً دائماً»
/// في الفرع غير المدموج.) يُقرأ من مسار الإعدادات الحقيقي
/// (`SettingsRepository.assembledConfig`) في `evictLocalWindow`.
bool localEvictEnabled(Map<String, Object?>? config) {
  if (config == null) return false; // لا إعدادَ متاحٌ ⇒ لا إخلاء (الأمانُ أولاً)
  return config['localEvict'] == true;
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

/// P7 — 🔴 **متقاعد**: يعيد صفراً دائماً **ولا يحذف شيئاً**.
///
/// كان يحذف كلَّ صفٍّ موسومٍ بارداً بـ`_mod` (وقتِ آخرِ لمسة) — فموعدٌ قادمٌ
/// أُنشئ قديماً، أو سجلٌّ مرتبطٌ بدينٍ مفتوح، أو صفٌّ بلا تاريخ، كلُّها تُحذف
/// بلا سجلٍّ ولا إرجاع. لا مستدعيَ إنتاجيَّ له؛ أُبقي توقيعُه كي لا ينكسر
/// مستدعٍ قديم، وصار آمناً بنيوياً. المسارُ الوحيدُ للإخلاء:
/// `evictLocalWindow` / `syncThenEvictLocalWindow` في `space_maintenance.dart`.
int evictCold(LocalDb db,
    {required bool enabled, int windowDays = 180, DateTime? now}) {
  return 0;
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
