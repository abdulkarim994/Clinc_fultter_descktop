/// م482 — تمهيدُ الجهازِ الجديدِ بالنافذةِ الساخنةِ.
///
/// الجهازُ الجديدُ لا يسحب تاريخَ 10 سنواتٍ أبداً — يسحب «الحاضرَ» فقط عبر
/// `pull_hot_window` (م481)، ثم يقصُّ نقطةَ بدايةِ السحبِ (`cursorKey`) على
/// العلامةِ المائيةِ.
///
/// القواعدُ (من الخطةِ):
/// - اخرج فوراً إذا: العلَمُ مطفأٌ، أو التمهيدُ تمَّ (`hotBootKey`)، أو النقلُ
///   لا يطبّق `HotWindowTransport`، أو الجهازُ غيرُ متصلٍ، أو `cursorKey != 0`
///   (جهازٌ قديمٌ — تعالجُه ق6).
/// - اقرأ العلامةَ **قبلَ** أيِّ سحبٍ.
/// - اسحب صفحاتٍ وادمج كلَّ صفحةٍ فوراً (لا تجمع في الذاكرةِ). احفظ موضعَ
///   الاستئنافِ بعدَ كلِّ صفحةٍ.
/// - بعدَ الاكتمالِ فقط: اكتب `cursorKey = w` و`hotBootKey` و`historyFloorKey`.
/// - عندَ الفشلِ: لا يُكتَب `cursorKey` ولا `hotBootKey`، والاستئنافُ يكمل.
library;

import 'context.dart';
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'feature_flags.dart' show hotWindowMonths;
import 'pull.dart' show cursorKey, mergePage, pullResumeKey;
import 'transport.dart' show HotWindowTransport;

/// مفتاحُ إتمامِ التمهيدِ الساخنِ.
const hotBootKey = 'sync.hot_boot.v1';

/// مفتاحُ موضعِ الاستئنافِ (آخرُ صفحةٍ مدموجةٍ + العلامةُ).
const hotBootResumeKey = 'sync.hot_boot.resume';

/// مفتاحُ أرضيةِ التاريخِ (أقدمُ ما يملكُه الجهازُ).
const historyFloorKey = 'sync.history_floor';

/// سقفُ أمانٍ لعددِ الصفحاتِ.
const _maxPages = 2000;

/// حجمُ الصفحةِ.
const _pageLimit = 500;

/// م482 — تمهيدُ النافذةِ الساخنةِ.
///
/// [enabled]: علَمُ `hotWindowEnabled` — مطفأٌ افتراضياً (سلوكُ م477).
/// تعيد عددَ الصفوفِ المدموجةِ، أو صفراً عندَ التخطي أو الفشلِ (لا ترمي).
Future<int> runHotWindowBootstrap(SyncContext ctx, {bool enabled = false}) async {
  if (!enabled) return 0;
  try {
    return await _run(ctx);
  } catch (_) {
    return 0;
  }
}

Future<int> _run(SyncContext ctx) async {
  final db = ctx.db;
  final transport = ctx.transport;

  // 1. شروطُ الخروجِ الفوريِّ.
  if (transport is! HotWindowTransport) return 0;
  if (!ctx.isOnline()) return 0;
  if ('${getMetaValue(db, hotBootKey) ?? ''}'.isNotEmpty) return 0;

  final cursor = int.tryParse('${getMetaValue(db, cursorKey) ?? ''}') ?? 0;
  if (cursor != 0) return 0; // جهازٌ قديمٌ — ق6.

  final t = transport as HotWindowTransport;

  // 2. العلامةُ المائيةُ **قبلَ** أيِّ سحبٍ.
  final w = await t.hotWindowWatermark();

  // 3. الاستئنافُ من آخرِ موضعٍ (إن وُجد).
  String? afterEntity;
  String? afterId;
  final resume = '${getMetaValue(db, hotBootResumeKey) ?? ''}';
  if (resume.isNotEmpty) {
    final parts = resume.split('|');
    if (parts.length == 3) {
      // الصيغةُ: w|entity|id
      final resumeW = int.tryParse(parts[0]) ?? -1;
      if (resumeW == w) {
        afterEntity = parts[1].isEmpty ? null : parts[1];
        afterId = parts[2].isEmpty ? null : parts[2];
      }
      // علامةٌ مختلفةٌ ⇒ ابدأ من الصفرِ (لقطةٌ جديدةٌ).
    }
  }

  // حدُّ النافذةِ (يُستخدم لأرضيةِ التاريخِ) — من الإعداداتِ لا ثابتٌ (م478-ب).
  // كانت 6 مثبّتةً فتُهمل قيمةُ `hotWindowMonths`؛ الآن تُقرأ حيّةً وتُقصّ 3..24.
  Map<String, Object?> cfg = const {};
  try {
    final v = ctx.repos.settings.get('app.config');
    if (v is Map) cfg = Map<String, Object?>.from(v);
  } catch (_) {/* أفضل جهد — الثابتُ الافتراضيّ داخل hotWindowMonths */}
  final months = hotWindowMonths(cfg);
  final cutoff = DateTime.now().subtract(Duration(days: months * 30));
  final cutoffStr =
      '${cutoff.year}-${cutoff.month.toString().padLeft(2, '0')}-01';

  var merged = 0;
  var pages = 0;

  while (pages < _maxPages) {
    final rows = await t.pullHotWindow(
      months: months,
      afterEntity: afterEntity,
      afterId: afterId,
      limit: _pageLimit,
    );
    if (rows.isEmpty) break;

    // ادمج فوراً — لا تجمع في الذاكرةِ.
    merged += mergePage(ctx, rows);

    // احفظ موضعَ الاستئنافِ (مع العلامةِ نفسِها).
    final last = rows.last;
    afterEntity = last.entity;
    afterId = last.id;
    setMetaValue(db, hotBootResumeKey, '$w|$afterEntity|$afterId');

    pages++;
    if (rows.length < _pageLimit) break; // الصفحةُ الأخيرةُ.
  }

  // 4. بعدَ الاكتمالِ الناجحِ فقط.
  setMetaValue(db, cursorKey, '$w');
  setMetaValue(db, hotBootKey, '1');
  setMetaValue(db, historyFloorKey, cutoffStr);
  setMetaValue(db, hotBootResumeKey, '');
  setMetaValue(db, pullResumeKey, '');

  return merged;
}
