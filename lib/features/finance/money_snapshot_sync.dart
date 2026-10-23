/// R2 — مزامنةُ لقطاتِ المال مع الخادم (عقد BRIEF_R):
///   • تنزيلٌ: قبل جلب صفوفٍ خامٍ لأشهرٍ قديمة يُسأل `get_money_snapshots`
///     وتُقبل الصالحةُ فقط ([MoneySnapshotService.acceptServerRows]).
///   • رفعٌ: بعد دورة مزامنة، للأشهر القديمة الكاملة محلياً، مجموعاتٍ ≤ 6.
/// كلُّ شيءٍ أفضلُ جهدٍ ولا يرمي؛ الدالةُ الغائبةُ ⇒ السلوكُ القديم حرفياً.
library;

import 'dart:async' show unawaited;
import 'dart:convert' show jsonDecode, jsonEncode;

import '../../data/sync/context.dart' show SyncContext;
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;
import '../../data/sync/pull.dart' show cursorKey;
import '../../data/sync/transport.dart';
import 'money_snapshots.dart';

/// أشهرٌ من [months] قديمةٌ وبلا لقطةٍ صالحةٍ وصفوفُها غيرُ محلية ⇒ مرشّحةُ التنزيل.
List<String> snapshotDownloadCandidates(
    MoneySnapshotService svc, Iterable<String> months, num pct) {
  return [
    for (final m in months)
      if (svc.isOldMonth(m) &&
          !svc.rowsLocal(m) &&
          svc.readValid(m, pct) == null)
        m,
  ];
}

/// يجلب لقطاتِ [months] من الخادم ويخزّن الصالحَ. يعيد الأشهرَ التي صارت
/// صالحةً محلياً. **لا يرمي**؛ null من الناقل ⇒ لا شيء.
Future<Set<String>> downloadMoneySnapshots(
  SyncContext ctx,
  MoneySnapshotService svc,
  Iterable<String> months,
  num pct,
) async {
  final t = ctx.transport;
  if (t is! MoneySnapshotTransport) return {};
  final need = snapshotDownloadCandidates(svc, months, pct);
  if (need.isEmpty) return {};
  try {
    if (!ctx.isOnline()) return {};
    final rows = <ServerSnapshotRow>[];
    for (final c in _chunks(need, kSnapshotRpcMaxMonths)) {
      final part = await (t as MoneySnapshotTransport).getMoneySnapshots(c);
      if (part == null) break;
      rows.addAll(part);
    }
    if (rows.isEmpty) return {};
    final by = <String, List<ServerSnapshotRow>>{};
    for (final r in rows) {
      (by[r.month] ??= []).add(r);
    }
    final ok = <String>{};
    for (final m in need) {
      final mr = by[m];
      if (mr == null) continue;
      // قد يكون الشهرُ صار محلياً أثناء الانتظار ⇒ المحليُّ أصدق.
      if (svc.rowsLocal(m)) continue;
      if (svc.acceptServerRows(m, mr, pct)) ok.add(m);
    }
    return ok;
  } catch (_) {
    return {};
  }
}

/// نتيجةُ دورة رفع (للاختبار).
class SnapshotUploadResult {
  const SnapshotUploadResult({this.uploaded = const [], this.skipped = 0});
  final List<String> uploaded;
  final int skipped;
}

/// أقصى أشهرٍ في استدعاء `money_month_fingerprints`/`get_money_snapshots`
/// (الخادمُ يرفض >36 بـ22023).
const int kSnapshotRpcMaxMonths = 36;

/// مفتاحُ meta: آخرُ بصمةٍ رُفع بها كلُّ شهر `{ "YYYY-MM": fp }`.
const String kSnapshotUploadedKey = 'money.snapshot.uploaded.v1';

List<List<T>> _chunks<T>(List<T> xs, int n) => [
      for (var i = 0; i < xs.length; i += n)
        xs.sublist(i, i + n > xs.length ? xs.length : i + n),
    ];

Future<void> _yield() => Future<void>.delayed(Duration.zero);

String _nextMonthOf(String m) {
  final y = int.parse(m.substring(0, 4)), mo = int.parse(m.substring(5, 7));
  return mo == 12
      ? '${(y + 1).toString().padLeft(4, '0')}-01'
      : '${y.toString().padLeft(4, '0')}-${(mo + 1).toString().padLeft(2, '0')}';
}

/// عددُ الصفوف الحيّة بتاريخ الشهر — مدىً نصفُ مفتوح (فهرسُ date).
int _localLiveCount(SyncContext ctx, String month) {
  final db = ctx.db;
  final oc = db.ownerClause();
  final up = _nextMonthOf(month);
  var n = 0;
  for (final t in const ['records', 'prosthetics', 'expenses']) {
    final r = db.queryFirst(
        'SELECT COUNT(*) c FROM $t WHERE _deleted = 0 AND '
        'date >= ? AND date < ?${oc.sql}',
        [month, up, ...oc.params]);
    n += (r?['c'] as num?)?.toInt() ?? 0;
  }
  return n;
}

String _m7(Object? d) {
  final s = '${d ?? ''}';
  return s.length >= 7 ? s.substring(0, 7) : '';
}

/// أشهرُ كلِّ صفٍّ متسخٍ أو في طابور المزامنة (تاريخُه أو `incomeDate`).
/// تُحسب **مرةً** لكل دورة (فهرسُ `_dirty` + بحثٌ بالمفتاح) بدل مسحٍ لكل شهر.
Set<String> _dirtyOrQueuedMonths(SyncContext ctx) {
  final db = ctx.db;
  final oc = db.ownerClause();
  final out = <String>{};
  void addRow(Map<String, Object?> r) {
    out.add(_m7(r['date']));
    final inc = r['inc'];
    if (inc != null) out.add(_m7(inc));
  }

  for (final t in const ['records', 'prosthetics', 'expenses']) {
    for (final r in db.query(
        "SELECT date, json_extract(data, '\$.incomeDate') inc FROM $t "
        'WHERE _dirty = 1${oc.sql}',
        oc.params)) {
      addRow(r);
    }
    for (final q in db.query(
        "SELECT record_id FROM sync_queue WHERE table_name = ? AND status <> 'done'",
        [t])) {
      final r = db.queryFirst(
          "SELECT date, json_extract(data, '\$.incomeDate') inc FROM $t WHERE id = ?",
          ['${q['record_id']}']);
      if (r != null) addRow(r);
    }
  }
  out.remove('');
  return out;
}

/// S1 — اكتمالُ ما يعتمد عليه حسابُ الشهر محلياً (ما لا يغطيه عدُّ الصفوف):
///  (أ) كلُّ `debtId` تُشير إليه سجلاتُ الشهر موجودٌ محلياً (حيٌّ أو شاهدُ حذف)
///  (ب) سجلاتٌ `incomeDate` في الشهر وتاريخُها في غيره ⇒ شهرُ تاريخها محليٌّ كامل.
bool _dependenciesComplete(
    SyncContext ctx, MoneySnapshotService svc, String month) {
  final db = ctx.db;
  final oc = db.ownerClause();
  final up = _nextMonthOf(month);
  final recs = db.query(
      'SELECT date, debtId, data FROM records WHERE _deleted = 0 AND date >= ? '
      'AND date < ?${oc.sql}',
      [month, up, ...oc.params]);
  final income = db.query(
      "SELECT date, debtId, data FROM records WHERE _deleted = 0 AND "
      "json_extract(data, '\$.incomeDate') >= ? AND "
      "json_extract(data, '\$.incomeDate') < ?${oc.sql}",
      [month, up, ...oc.params]);
  final want = <String>{};
  void collect(Iterable<Map<String, Object?>> rows) {
    for (final r in rows) {
      final col = r['debtId'];
      if (col != null && '$col' != 'null' && '$col'.isNotEmpty) {
        want.add('$col');
      }
      final raw = r['data'];
      if (raw == null) continue;
      try {
        final j = jsonDecode('$raw');
        if (j is Map) {
          final id = j['debtId'];
          if (id != null && '$id' != 'null' && '$id'.isNotEmpty) {
            want.add('$id');
          }
        }
      } catch (_) {
        want.add('?corrupt');
      }
    }
  }

  collect(recs);
  collect(income);
  for (final r in income) {
    final dm = _m7(r['date']);
    if (dm == month) continue;
    if (dm.isEmpty) return false;
    if (svc.monthIsEvicted(dm)) return false;
    if (svc.isOldMonth(dm) && !svc.rowsLocal(dm)) return false;
  }
  if (want.isEmpty) return true;
  final ids = want.toList();
  final have = <String>{};
  for (final c in _chunks(ids, 400)) {
    final marks = List.filled(c.length, '?').join(',');
    for (final d in db.query(
        'SELECT id FROM debts WHERE id IN ($marks)${oc.sql}',
        [...c, ...oc.params])) {
      have.add('${d['id']}');
    }
  }
  return have.containsAll(want);
}

Map<String, String> _readUploaded(SyncContext ctx) {
  try {
    final raw = getMetaValue(ctx.db, kSnapshotUploadedKey);
    if (raw == null || '$raw'.isEmpty) return {};
    final j = jsonDecode('$raw');
    if (j is Map) return {for (final e in j.entries) '${e.key}': '${e.value}'};
  } catch (_) {}
  return {};
}

void _writeUploaded(SyncContext ctx, Map<String, String> m) {
  try {
    setMetaValue(ctx.db, kSnapshotUploadedKey, jsonEncode(m));
  } catch (_) {}
}

/// يرفع حتى [maxMonths] شهراً قديماً مستوفياً قاعدةَ الرفع. **لا يرمي.**
Future<SnapshotUploadResult> uploadMoneySnapshots(
  SyncContext ctx,
  MoneySnapshotService svc,
  Iterable<String> candidateMonths,
  num pct, {
  int maxMonths = 6,
}) async {
  final t = ctx.transport;
  if (t is! MoneySnapshotTransport || !svc.enabled) {
    return const SnapshotUploadResult();
  }
  final up = <String>[];
  var skipped = 0;
  try {
    if (!ctx.isOnline()) return const SnapshotUploadResult();
    final tr = t as MoneySnapshotTransport;
    final months = [
      for (final m in candidateMonths)
        if (svc.isOldMonth(m)) m,
    ]..sort();
    if (months.isEmpty) return const SnapshotUploadResult();
    final cursor =
        (num.tryParse('${getMetaValue(ctx.db, cursorKey) ?? ''}') ?? 0).toInt();
    final uploaded = _readUploaded(ctx);
    await _yield();
    final dirty = _dirtyOrQueuedMonths(ctx);
    // الأحدثُ أولاً، ≤36 شهراً لكل استدعاء.
    final chunks = _chunks(months, kSnapshotRpcMaxMonths).reversed;
    outer:
    for (final chunk in chunks) {
      final fps = await tr.moneyMonthFingerprints(chunk);
      if (fps == null) return SnapshotUploadResult(uploaded: up, skipped: skipped);
      // ما رُفع بالبصمة نفسها سابقاً: نتأكّد أنّ الخادمَ ما زال يحمل لقطتَه
      // الصالحة (قد تُحذف) قبل التخطّي.
      final same = [
        for (final f in fps)
          if (uploaded[f.month] == f.fp) f.month,
      ];
      final onServer = <String>{};
      if (same.isNotEmpty) {
        final have = await tr.getMoneySnapshots(same);
        for (final r in have ?? const <ServerSnapshotRow>[]) {
          if (r.clinicKey == '*') onServer.add(r.month);
        }
      }
      for (final f in fps) {
        if (up.length >= maxMonths) break outer;
        await _yield(); // لا نحجب خيطَ الواجهة بين الأشهر
        final m = f.month;
        if (onServer.contains(m)) continue; // لقطتُه الصالحةُ على الخادم
        final ok = cursor >= f.maxTxid &&
            !svc.monthIsEvicted(m) &&
            svc.rowsLocal(m) &&
            !dirty.contains(m) &&
            _localLiveCount(ctx, m) == f.liveCount &&
            _dependenciesComplete(ctx, svc, m);
        if (!ok) {
          skipped++;
          continue;
        }
        if (svc.readValid(m, pct) == null) {
          await _yield();
          svc.buildMonth(m, pct);
          await _yield();
        }
        final rows = svc.localRowsForUpload(m, pct);
        if (rows == null) {
          skipped++;
          continue;
        }
        final r = await tr.upsertMoneySnapshots(
            expectedFp: f.fp, month: m, rows: rows);
        if (r == null) break outer; // غائبة
        if (r) {
          up.add(m);
          uploaded[m] = f.fp;
          _writeUploaded(ctx, uploaded);
        }
      }
    }
  } catch (_) {/* أفضلُ جهد */}
  return SnapshotUploadResult(uploaded: up, skipped: skipped);
}

/// مجدوِلُ الرفع: مرةً كلَّ [minInterval] كحدٍّ أقصى، لا يحجب، يتجاهل الفشل،
/// ويتذكّر ما رُفع/رُفض هذه الجلسة فلا يُعيد السؤال عنه.
class MoneySnapshotUploader {
  MoneySnapshotUploader({
    required this.ctx,
    required this.service,
    required this.pct,
    required this.isOwner,
    required this.monthsProvider,
    this.minInterval = const Duration(minutes: 5),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final SyncContext ctx;
  final MoneySnapshotService service;
  final num Function() pct;
  final bool Function() isOwner;

  /// الأشهرُ القديمةُ المرشّحة (تُسأل كسولاً).
  final List<String> Function() monthsProvider;
  final Duration minInterval;
  final DateTime Function() _now;
  DateTime? _last;
  bool _running = false;
  final Set<String> done = {};

  /// بلا انتظار؛ لا يرمي.
  void maybeRun() => unawaited(run());

  Future<SnapshotUploadResult> run({bool force = false}) async {
    if (_running) return const SnapshotUploadResult();
    final n = _now();
    if (!force && _last != null && n.difference(_last!) < minInterval) {
      return const SnapshotUploadResult();
    }
    _running = true;
    try {
      if (!isOwner()) return const SnapshotUploadResult();
      _last = n;
      final months = [
        for (final m in monthsProvider())
          if (!done.contains(m)) m,
      ];
      final r = await uploadMoneySnapshots(ctx, service, months, pct());
      done.addAll(r.uploaded);
      return r;
    } catch (_) {
      return const SnapshotUploadResult();
    } finally {
      _running = false;
    }
  }
}
