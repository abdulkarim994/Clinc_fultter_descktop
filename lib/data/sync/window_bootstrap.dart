/// S6 — **المزامنةُ الأولى السريعة** لجهازٍ جديد (`bootstrap_window`).
///
/// جهازٌ لم يسحب قط (لا مؤشّر) يطلب من الخادم **النافذة** فقط: آخر 6 أشهر
/// + الديون المفتوحة ومرتبطاتها + المواعيد (من اليوم−31 والمستقبل) + سجلّ
/// المرضى/الإعدادات/الموظفين، ثم يضبط مؤشّرَ السحب على `high_water` فيكمل
/// السحبُ العاديُّ من «الآن».
///
/// ## الأمان
/// * أيُّ شكٍّ ⇒ لا شيءَ يتغيّر ⇒ السحبُ الكاملُ كما كان:
///   العلمُ مطفأ · النقلُ لا يدعم · الدالةُ غائبة (تُوسَم «غيرُ مدعومة» للجلسة)
///   · فشلان سابقان · أيُّ استثناء.
/// * ذرّية: المؤشّرُ **لا يُكتب إلا بعد** دمجِ كلِّ الصفحات. الفشلُ في المنتصف
///   يترك المؤشّرَ فارغاً (الدمجُ مُحايدُ التكرار عبر HLC) فيُعاد التمهيدُ، وبعد
///   فشلين متتاليين يُترك للسحب الكامل.
/// * الأشهرُ الأقدم من النافذة تُوسَم «بعيدةً» في فهرس الإخلاء
///   (`clinical.evicted.v1`، لكلِّ كيانٍ ماليّ) **و** تُسجَّل عتبةُ النافذة
///   ([windowFloorKey]) التي تقرؤها التغطيةُ لما هو أقدم من نطاق الفهرس —
///   فلا يُعرض شهرٌ قديمٌ كأنه مكتمل (المؤشّرُ الموجب وحده كان يعني «تاريخٌ كامل»).
library;

import 'context.dart';
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'feature_flags.dart' show isFastFirstSyncEnabled;
import 'money_coverage.dart' show kMoneyEntities;
import 'pull.dart' show cursorKey, mergePage;
import 'space_maintenance.dart' show addEvictedIndexInTx;
import 'transport.dart'
    show
        BootstrapCursor,
        BootstrapWindowTransport,
        BootstrapWindowUnavailable;

/// عتبةُ النافذة `YYYY-MM`: أولُ شهرٍ محلّيٌّ كاملٌ. ما قبلها «بعيدٌ».
const windowFloorKey = 'sync.window.floor.v1';

/// عدّادُ فشل التمهيد المتتالي (يُمسح عند النجاح).
const fastBootFailKey = 'sync.fast_boot.fails';

/// كم شهراً قبل العتبة يُوسَم صراحةً في فهرس الإخلاء (ما أقدمُ فتغطّيه العتبة).
const int kWindowIndexMonths = 36;

const int kFastBootMaxFails = 2;
const int kFastBootMonths = 6;

final Expando<bool> _unsupported = Expando<bool>('fastBootUnsupported');

String _ym(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
String _ymd(DateTime d) => '${_ym(d)}-${d.day.toString().padLeft(2, '0')}';

/// أولُ يومٍ من الشهر قبل [months] شهراً.
DateTime windowSince(DateTime now, [int months = kFastBootMonths]) =>
    DateTime(now.year, now.month - months, 1);

/// يشغّل التمهيد السريع. يعيد عددَ الصفوف المدموجة، أو `null` إن لم يُنفَّذ/فشل
/// (والمنادي يكمل بالسحب الكامل العاديّ). لا يرمي أبداً.
Future<int?> runWindowBootstrap(SyncContext ctx, {DateTime? now}) async {
  try {
    if (!isFastFirstSyncEnabled()) return null;
    final t = ctx.transport;
    if (t is! BootstrapWindowTransport) return null;
    if (_unsupported[t] == true) return null;
    if (getMetaValue(ctx.db, cursorKey) != null &&
        '${getMetaValue(ctx.db, cursorKey)}'.isNotEmpty &&
        '${getMetaValue(ctx.db, cursorKey)}' != '0') {
      return null; // سحبٌ سابق — ليس جهازاً جديداً
    }
    final fails =
        int.tryParse('${getMetaValue(ctx.db, fastBootFailKey) ?? ''}') ?? 0;
    if (fails >= kFastBootMaxFails) return null;
    if (!ctx.isOnline()) return null;
    if (ctx.isStaleEpoch) return null;

    final n = now ?? DateTime.now();
    final since = windowSince(n);
    final apptSince = _ymd(n.subtract(const Duration(days: 31)));
    final sinceStr = _ymd(since);

    var merged = 0;
    BootstrapCursor? after;
    int? highWater;
    for (var i = 0; i < 100000; i++) {
      final pg = await (t as BootstrapWindowTransport).bootstrapWindow(
        since: sinceStr,
        apptSince: apptSince,
        after: after,
        highWater: highWater,
      );
      highWater ??= pg.highWater;
      if (pg.rows.isNotEmpty) merged += mergePage(ctx, pg.rows);
      if (pg.next == null) {
        after = null;
        break;
      }
      after = pg.next;
      if (i == 99999) throw StateError('bootstrap_window: page cap');
    }
    final hw = highWater;
    if (hw == null || hw <= 0) throw StateError('bootstrap_window: no high_water');

    // الأشهرُ البعيدة + العتبة + المؤشّر — معاً في معاملةٍ واحدة.
    final floor = _ym(since);
    final months = <String>[];
    for (var k = 1; k <= kWindowIndexMonths; k++) {
      months.add(_ym(DateTime(since.year, since.month - k, 1)));
    }
    ctx.db.transaction(() {
      addEvictedIndexInTx(ctx.db, [
        for (final e in kMoneyEntities)
          for (final m in months) (entity: e, month: m),
      ]);
      setMetaValue(ctx.db, windowFloorKey, floor);
      setMetaValue(ctx.db, fastBootFailKey, '0');
      setMetaValue(ctx.db, cursorKey, '$hw'); // الأخير: «كلُّ ما دونه مطبَّق»
    });
    return merged;
  } on BootstrapWindowUnavailable {
    try {
      _unsupported[ctx.transport] = true;
    } catch (_) {}
    return null;
  } catch (_) {
    try {
      final f =
          int.tryParse('${getMetaValue(ctx.db, fastBootFailKey) ?? ''}') ?? 0;
      setMetaValue(ctx.db, fastBootFailKey, '${f + 1}');
    } catch (_) {}
    return null;
  }
}
