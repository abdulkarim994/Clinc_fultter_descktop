/// R2 — مزامنةُ لقطاتِ المال مع الخادم (عقد BRIEF_R):
///   • تنزيلٌ: قبل جلب صفوفٍ خامٍ لأشهرٍ قديمة يُسأل `get_money_snapshots`
///     وتُقبل الصالحةُ فقط ([MoneySnapshotService.acceptServerRows]).
///   • رفعٌ: بعد دورة مزامنة، للأشهر القديمة الكاملة محلياً، مجموعاتٍ ≤ 6.
/// كلُّ شيءٍ أفضلُ جهدٍ ولا يرمي؛ الدالةُ الغائبةُ ⇒ السلوكُ القديم حرفياً.
library;

import 'dart:async' show unawaited;
import 'dart:convert' show jsonDecode, jsonEncode;

import '../../core/error_log.dart' show recordError;
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/sync/context.dart' show SyncContext;
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;
import '../../data/sync/hlc.dart' show HlcState;
import '../../data/sync/local_window.dart' show markWindowMonthsFetched;
import '../../data/sync/money_coverage.dart' show markMoneyMonthsFetched;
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
  num pct, {
  ServerCalcOptions? serverCalc,
  void Function()? onEvidenceChanged,
}) async {
  final t = ctx.transport;
  if (t is! MoneySnapshotTransport) return {};
  final need = snapshotDownloadCandidates(svc, months, pct);
  if (need.isEmpty) return {};
  final ok = <String>{};
  final owner = ctx.db.getOwnerUid();
  try {
    final trustedRev = await _ensureServerCalcTrusted(ctx, svc, pct, serverCalc);
    if (trustedRev == null || !_sameAccount(ctx, owner)) return {};
    if (_captureUploadRev(ctx, svc) != trustedRev) {
      onEvidenceChanged?.call();
      return {};
    }
    final tr = t as MoneySnapshotTransport;
    for (final c in _chunks(need, kSnapshotDownloadChunk)) {
      final guard =
          _RemoteMoneyGuard(ctx, svc, c, allowed: serverCalc?.isOwner);
      if (!guard.valid() || !serverCalcTrusted(ctx)) return ok;
      final before = _uniqueFingerprints(await tr.moneyMonthFingerprints(c), c);
      bool validAfterAwait() {
        if (guard.valid()) return true;
        // Retry only a previously valid request invalidated by concurrent
        // local evidence changes, not a dirty/untrusted month or transport
        // denial. Every retry must pass the original guard from the start.
        if (guard.evidenceChanged) onEvidenceChanged?.call();
        return false;
      }
      if (before == null || !validAfterAwait()) return ok;
      final part = await tr.getMoneySnapshots(c);
      if (!validAfterAwait()) return ok;
      if (part == null) break;
      final after = _uniqueFingerprints(await tr.moneyMonthFingerprints(c), c);
      if (after == null || !validAfterAwait() || !serverCalcTrusted(ctx)) {
        return ok;
      }
      if (!c.every((m) => _sameFingerprint(before[m]!, after[m]!))) {
        if (_sameAccount(ctx, owner)) onEvidenceChanged?.call();
        return ok;
      }
      final by = <String, List<ServerSnapshotRow>>{};
      for (final r in part) {
        (by[r.month] ??= []).add(r);
      }
      // No await between this final evidence check and the transactional writes.
      for (final m in c) {
        final mr = by[m];
        if (mr == null) continue;
        if (svc.acceptServerRows(m, mr, pct)) ok.add(m);
      }
    }
  } catch (_) {
    return ok;
  }
  // T4 — لا لقطةَ على الخادم لهذه الأشهر: حسابُ الخادم إن ثبت تكافؤُه على هذا الجهاز.
  if (serverCalc != null && _sameAccount(ctx, owner)) {
    final rest = [
      for (final m in need)
        if (!ok.contains(m)) m,
    ];
    if (rest.isNotEmpty) {
      try {
        ok.addAll(await fetchServerCalcMonths(ctx, svc, rest, pct, serverCalc));
      } catch (_) {
        /* أفضلُ جهد */
      }
    }
  }
  return ok;
}

/// T1 — عدّادُ أسباب تخطّي الأشهر (تراكميٌّ للجلسة) + آخرُ دورة؛ يُسجَّل في
/// سجلّ الأخطاء كي تظهر مشكلاتُ الميدان.
final Map<String, int> moneyUploadSkipReasons = <String, int>{};
Map<String, int> moneyUploadLastRunReasons = <String, int>{};

void _noteSkip(Map<String, int> run, String reason) {
  run[reason] = (run[reason] ?? 0) + 1;
  moneyUploadSkipReasons[reason] = (moneyUploadSkipReasons[reason] ?? 0) + 1;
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

/// حجمُ دفعة تنزيل اللقطات عبر `get_money_snapshots`: شهران في كل نداء لأن
/// حسابَ البصمة `money_month_fp` للشهر الواحد يستغرق حتى ~2.9 ث على البارد
/// (حدُّ الجملة 8 ث).
const int kSnapshotDownloadChunk = 2;

/// حجمُ دفعة سؤال البصمات: حسابُ البصمة على الخادم ~0.1–0.5 ث للشهر، وحدُّ
/// الجملة 8 ث ⇒ 6 أشهر لكل نداء (بلاغ 2026-10-23: تجاوزُ الحدّ بدفعاتٍ كبيرة).
const int kFingerprintChunk = 6;

/// مفتاحُ `sync_meta` للسنوات المكتشفة على الخادم حين لا توجد لها صفوفٌ بعد التمهيد السريع.
const String kRemoteMoneyYearsKey = 'money.remote_years.v1';

final Expando<Set<String>> _remoteYearProbedByDb =
    Expando<Set<String>>('remoteYearProbed');
final RegExp _remoteYearRe = RegExp(r'^\d{4}$');

/// السنواتُ المخزَّنة محلياً التي ثبت وجودُ بياناتٍ لها على الخادم.
List<String> readRemoteMoneyYears(LocalDb db) {
  try {
    final raw = getMetaValue(db, kRemoteMoneyYearsKey);
    if (raw == null || '$raw'.isEmpty || '$raw' == 'null') return const [];
    final j = jsonDecode('$raw');
    if (j is! List) return const [];
    return [
      for (final e in j)
        if (_remoteYearRe.hasMatch('$e')) '$e',
    ];
  } catch (_) {
    return const [];
  }
}

/// فحصٌ خفيفٌ مرّةً واحدةً بالجلسة لاكتشاف السنواتِ السابقةِ على الخادمِ عند
/// تفعيل النافذة السريعة وعدم وجود ديون/سجلاتٍ محليّةٍ لتلك السنوات.
Future<bool> discoverRemoteMoneyYears(
  SyncContext ctx, {
  Set<String> skipYears = const {},
  DateTime Function()? now,
}) async {
  try {
    final t = ctx.transport;
    if (t is! MoneySnapshotTransport || !ctx.isOnline()) return false;
    final floor = '${getMetaValue(ctx.db, 'sync.window.floor.v1') ?? ''}';
    if (floor.isEmpty || floor == 'null') return false;

    final owner = ctx.db.getOwnerUid() ?? '';
    final curYear = (now ?? DateTime.now)().year;
    final probeKey = '$owner|$curYear';
    final seen = (_remoteYearProbedByDb[ctx.db] ??= <String>{});
    if (!seen.add(probeKey)) return false;

    await Future<void>.delayed(Duration.zero);
    if (!ctx.isOnline()) {
      seen.remove(probeKey);
      return false;
    }

    final cached = readRemoteMoneyYears(ctx.db).toSet();
    final newlyFound = <String>{};
    var aborted = false;
    for (var offset = 1; offset <= 3; offset++) {
      final y = '${curYear - offset}';
      if (cached.contains(y) || skipYears.contains(y)) continue;
      final monthsDesc = [
        for (var m = 12; m >= 1; m--) '$y-${m.toString().padLeft(2, '0')}',
      ];
      for (final chunk in _chunks(monthsDesc, kSnapshotDownloadChunk)) {
        final fps = await (t as MoneySnapshotTransport)
            .moneyMonthFingerprints(chunk);
        if (fps == null) {
          aborted = true;
          break;
        }
        if (fps.any((f) => f.liveCount > 0)) {
          newlyFound.add(y);
          break;
        }
      }
      if (aborted) break;
    }
    if (aborted) seen.remove(probeKey);
    if (newlyFound.isEmpty) return false;
    final merged = ({...cached, ...newlyFound}.toList())
      ..sort((a, b) => b.compareTo(a));
    setMetaValue(ctx.db, kRemoteMoneyYearsKey, jsonEncode(merged));
    return true;
  } catch (_) {
    return false;
  }
}

/// يُشفي شهراً «مُعلَّماً ناقصاً» بعلامةٍ قديمة (ترقيةٌ من 2439) **بالعدّ الفعلي**:
/// المؤشّرُ ≥ آخر تغييرٍ للشهر على الخادم، ولا تعديلاتٌ معلّقة، وعددُ الصفوف
/// الحيّة محلياً = عددَها على الخادم (> 0)، والديونُ المُشار إليها موجودة ⇒
/// الشهرُ كاملٌ فعلاً ⇒ تُشطب العلامةُ ويُسجَّل مجلوباً. عند أيِّ شكٍّ: لا.
bool _healIfCountComplete(SyncContext ctx, MoneySnapshotService svc,
    ServerMonthFp f, int cursor, Set<String> dirty) {
  try {
    final m = f.month;
    if (f.liveCount <= 0 || cursor < f.maxTxid || dirty.contains(m)) {
      return false;
    }
    if (_localLiveCount(ctx, m) != f.liveCount) return false;
    if (!_dependenciesComplete(ctx, svc, m)) return false;
    for (final e in const ['records', 'prosthetics', 'expenses']) {
      markWindowMonthsFetched(ctx.db, e, [m]);
      markMoneyMonthsFetched(ctx, e, [m]);
    }
    return !svc.monthIsEvicted(m) && svc.rowsLocal(m);
  } catch (_) {
    return false;
  }
}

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
  final dirty = _dirtyOrQueuedMonths(ctx);
  for (final r in income) {
    final dm = _m7(r['date']);
    if (dm == month) continue;
    if (dm.isEmpty) return false;
    if (svc.monthIsEvicted(dm)) return false;
    if (!svc.rowsLocal(dm)) return false;
    if (dirty.contains(dm) || _hasDirtyOrQueuedDebt(ctx, dm)) return false;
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

bool _hasDirtyOrQueuedDebt(SyncContext ctx, String month) {
  final db = ctx.db;
  final oc = db.ownerClause();
  final up = _nextMonthOf(month);
  final want = <String>{};
  for (final r in db.query(
      'SELECT debtId, data FROM records WHERE _deleted = 0 AND ('
      '(date >= ? AND date < ?) OR '
      "(json_extract(data, '\$.incomeDate') >= ? AND json_extract(data, '\$.incomeDate') < ?))"
      '${oc.sql}',
      [month, up, month, up, ...oc.params])) {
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
    } catch (_) {}
  }
  if (want.isEmpty) return false;
  final ids = want.toList();
  for (final c in _chunks(ids, 400)) {
    final marks = List.filled(c.length, '?').join(',');
    final dirtyRow = db.queryFirst(
        'SELECT 1 c FROM debts WHERE _dirty = 1 AND id IN ($marks)${oc.sql} LIMIT 1',
        [...c, ...oc.params]);
    if (dirtyRow != null) return true;
    final queuedRow = db.queryFirst(
        "SELECT 1 c FROM sync_queue WHERE table_name = 'debts' AND status <> 'done' "
        'AND record_id IN ($marks) LIMIT 1',
        c);
    if (queuedRow != null) return true;
  }
  return false;
}

typedef _UploadGuardRev = ({
  int dataVersion,
  int totalChanges,
  HlcState hlcState,
  int mutationSeq,
});

_UploadGuardRev _captureUploadRev(SyncContext ctx, MoneySnapshotService svc) {
  final dv =
      (ctx.db.queryFirst('PRAGMA data_version')!.values.first as num).toInt();
  final tc =
      (ctx.db.queryFirst('SELECT total_changes() c')!['c'] as num).toInt();
  return (
    dataVersion: dv,
    totalChanges: tc,
    hlcState: ctx.db.hlc.getState(),
    mutationSeq: svc.mutationSeq,
  );
}

int _readCursor(SyncContext ctx) =>
    (num.tryParse('${getMetaValue(ctx.db, cursorKey) ?? ''}') ?? 0).toInt();

String? _monthUploadPrecheck(
  SyncContext ctx,
  MoneySnapshotService svc,
  ServerMonthFp f,
  int cursor, {
  required bool allowHeal,
}) {
  final m = f.month;
  final dirty = _dirtyOrQueuedMonths(ctx);
  if (cursor < f.maxTxid) return 'cursor_behind';
  if ((svc.monthIsEvicted(m) || !svc.rowsLocal(m)) &&
      (!allowHeal || !_healIfCountComplete(ctx, svc, f, cursor, dirty))) {
    return svc.monthIsEvicted(m) ? 'evicted' : 'rows_not_local';
  }
  if (dirty.contains(m) || _hasDirtyOrQueuedDebt(ctx, m)) {
    return 'dirty_or_queued';
  }
  if (_localLiveCount(ctx, m) != f.liveCount) return 'count_mismatch';
  if (!_dependenciesComplete(ctx, svc, m)) return 'dependencies_incomplete';
  return null;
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
  final reasons = <String, int>{};
  try {
    if (!ctx.isOnline()) return const SnapshotUploadResult();
    final tr = t as MoneySnapshotTransport;
    final months = [
      for (final m in candidateMonths)
        if (svc.isOldMonth(m)) m,
    ]..sort();
    if (months.isEmpty) return const SnapshotUploadResult();
    final uploaded = _readUploaded(ctx);
    await _yield();
    // الأحدثُ أولاً، ≤36 شهراً لكل استدعاء.
    final chunks = _chunks(months, kFingerprintChunk).reversed;
    outer:
    for (final chunk in chunks) {
      final fps = await tr.moneyMonthFingerprints(chunk);
      if (fps == null) {
        return SnapshotUploadResult(uploaded: up, skipped: skipped);
      }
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
        if (onServer.contains(m) && !_dirtyOrQueuedMonths(ctx).contains(m)) {
          continue; // لقطتُه الصالحةُ على الخادم ولم يتغيّر محلياً
        }
        final why = _monthUploadPrecheck(ctx, svc, f, _readCursor(ctx), allowHeal: true);
        if (why != null) {
          _noteSkip(reasons, '$m:$why');
          skipped++;
          continue;
        }
        var rev = _captureUploadRev(ctx, svc);
        if (svc.readValid(m, pct) == null) {
          await _yield();
          final buildRace = _captureUploadRev(ctx, svc) != rev ||
              _monthUploadPrecheck(ctx, svc, f, _readCursor(ctx),
                      allowHeal: false) !=
                  null;
          if (buildRace) {
            _noteSkip(reasons, '$m:raced_before_build');
            skipped++;
            continue;
          }
          svc.buildMonth(m, pct);
          rev = _captureUploadRev(ctx, svc);
          await _yield();
        }
        final preUploadRace = _captureUploadRev(ctx, svc) != rev ||
            _monthUploadPrecheck(ctx, svc, f, _readCursor(ctx),
                    allowHeal: false) !=
                null ||
            svc.readValid(m, pct) == null;
        if (preUploadRace) {
          _noteSkip(reasons, '$m:raced_before_upload');
          skipped++;
          continue;
        }
        final rows = svc.localRowsForUpload(m, pct);
        if (rows == null) {
          _noteSkip(reasons, '$m:no_local_rows');
          skipped++;
          continue;
        }
        // تحقّق أخير ملاصق للاستدعاء الشبكي مباشرة بعد أيّ await أو yield.
        if (_captureUploadRev(ctx, svc) != rev ||
            _monthUploadPrecheck(ctx, svc, f, _readCursor(ctx),
                    allowHeal: false) !=
                null) {
          _noteSkip(reasons, '$m:raced_before_upload');
          skipped++;
          continue;
        }
        final r = await tr.upsertMoneySnapshots(
            expectedFp: f.fp, month: m, rows: rows);
        if (r == null) break outer; // غائبة
        if (r) {
          final postUploadRace = _captureUploadRev(ctx, svc) != rev ||
              _monthUploadPrecheck(ctx, svc, f, _readCursor(ctx),
                      allowHeal: false) !=
                  null;
          if (postUploadRace) {
            _noteSkip(reasons, '$m:raced_during_upload');
            skipped++;
            continue;
          }
          up.add(m);
          uploaded[m] = f.fp;
          _writeUploaded(ctx, uploaded);
        }
      }
    }
  } catch (e, st) {
    recordError(e, st, context: 'money_snapshot_upload');
  }
  moneyUploadLastRunReasons = reasons;
  if (reasons.isNotEmpty) {
    try {
      recordError(StateError('skipped ${reasons.length} month(s): $reasons'),
          null,
          context: 'money_snapshot_upload:skipped');
    } catch (_) {}
  }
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

  bool _again = false;

  /// T1 — شهرٌ قديمٌ جُلب للتوّ: ارفعه قريباً دون انتظار الفاصل (5 د).
  void runSoon() {
    if (_running) {
      _again = true;
      return;
    }
    unawaited(run(force: true).then((_) {
      if (_again) {
        _again = false;
        unawaited(run(force: true));
      }
    }));
  }

  Future<SnapshotUploadResult> run({bool force = false}) async {
    if (_running) return const SnapshotUploadResult();
    final n = _now();
    if (!force && _last != null && n.difference(_last!) < minInterval) {
      return const SnapshotUploadResult();
    }
    _running = true;
    try {
      if (!isOwner()) {
        _noteSkip(<String, int>{}, 'known_member');
        return const SnapshotUploadResult();
      }
      _last = n;
      final months = [
        for (final m in monthsProvider())
          if (!done.contains(m)) m,
      ];
      final r = await uploadMoneySnapshots(ctx, service, months, pct());
      done.addAll(r.uploaded);
      return r;
    } catch (e, st) {
      recordError(e, st, context: 'money_snapshot_uploader');
      return const SnapshotUploadResult();
    } finally {
      _running = false;
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  T4 — حسابُ الخادم لأشهرٍ ناقصة (compute_money_month) — **مشروطٌ بتكافؤٍ مُثبَت على هذا الجهاز**
// ═══════════════════════════════════════════════════════════════════════════
//
//  القاعدة: الخادمُ لا يُصدَّق. قبل أوّل استعمالٍ (ولكلِّ calc_version) يُقارَن ناتجُ
//  `compute_money_month` لحتى ٣ أشهرٍ **محليةٍ كاملةٍ ونظيفة** بحسابِ التطبيق نفسِه
//  (`computeLive`) مفتاحاً مفتاحاً للقرش. تساوٍ تامٌّ ⇒ «موثوق» في sync_meta؛ أيُّ فرقٍ ⇒
//  «غيرُ موثوق» + recordError بالفرق، ولا يُستعمل أبداً. لا شهرَ مؤهَّل ⇒ لا حكم (لا استعمال).

/// الغائبُ ⇒ مُشغَّل · `false` ⇒ مُطفأ · أيُّ نوعٍ آخر ⇒ مُطفأ (نفسُ ميثاق moneySnapshots).
bool serverMoneyCalcEnabled(Map<String, Object?> config) {
  final v = config['serverMoneyCalc'];
  // بلاغ 2026-10-23: compute_money_month ~21 ث للشهر > حدّ 8 ث ⇒ مطفأٌ افتراضياً
  // حتى تُسرَّع الدالة (يُشغَّل صراحةً بـ true).
  if (v == null) return false;
  if (v is bool) return v;
  return false;
}

/// مفتاحُ sync_meta: `{calcVersion, trusted, at, months, diff?}`.
const String kServerCalcMetaKey = 'money.servercalc.v1';

/// إعداداتُ استعمال حسابِ الخادم (تُمرَّر من طبقة الواجهة).
class ServerCalcOptions {
  const ServerCalcOptions({
    required this.isOwner,
    required this.enabled,
    this.verifyMonths,
    this.maxUploads = 6,
  });
  final bool Function() isOwner;
  final bool Function() enabled;

  /// أشهرٌ محليةٌ مرشّحةٌ لفحص التكافؤ (قديمةٌ أو حديثة).
  final Iterable<String> Function()? verifyMonths;
  final int maxUploads;
}

enum ServerCalcVerdict {
  trusted,
  untrusted,
  unavailable,
  noEligibleMonths,
  off,
}

class ServerCalcState {
  const ServerCalcState(
    this.calcVersion,
    this.trusted,
    this.diff, {
    this.owner,
  });
  final int calcVersion;
  final bool trusted;
  final Map<String, String> diff;
  final String? owner;
}

ServerCalcState? readServerCalcState(SyncContext ctx) {
  try {
    final raw = getMetaValue(ctx.db, kServerCalcMetaKey);
    if (raw == null || '$raw'.isEmpty) return null;
    final j = jsonDecode('$raw');
    if (j is! Map) return null;
    final version = j['calcVersion'];
    if (version is! num || !version.isFinite || version != version.toInt()) {
      return null;
    }
    return ServerCalcState(
        version.toInt(),
        j['trusted'] == true,
        {
          for (final e in ((j['diff'] as Map?) ?? const {}).entries)
            '${e.key}': '${e.value}',
        },
        owner: j['owner'] as String?);
  } catch (_) {
    return null;
  }
}

void _writeServerCalcState(
  SyncContext ctx,
  bool trusted,
  List<String> months,
  Map<String, String> diff,
) {
  try {
    setMetaValue(
      ctx.db,
      kServerCalcMetaKey,
      jsonEncode({
        'calcVersion': kMoneySnapshotCalcVersion,
        'owner': ctx.db.getOwnerUid() ?? '',
        'trusted': trusted,
        'at': DateTime.now().toUtc().toIso8601String(),
        'months': months,
        if (diff.isNotEmpty) 'diff': diff,
      }),
    );
  } catch (_) {}
}

/// موثوقٌ **لهذه النسخة** من الحساب فقط (رفعُ calc_version يُسقط الثقة).
bool serverCalcTrusted(SyncContext ctx) {
  final s = readServerCalcState(ctx);
  return !ctx.isStaleEpoch &&
      s != null &&
      s.trusted &&
      s.owner == (ctx.db.getOwnerUid() ?? '') &&
      s.calcVersion == kMoneySnapshotCalcVersion;
}

Future<_UploadGuardRev?> _ensureServerCalcTrusted(
  SyncContext ctx,
  MoneySnapshotService svc,
  num pct,
  ServerCalcOptions? opt,
) async {
  if (ctx.isStaleEpoch ||
      !svc.enabled ||
      !ctx.isOnline() ||
      (opt != null && !opt.isOwner())) {
    return null;
  }
  if (serverCalcTrusted(ctx)) return _captureUploadRev(ctx, svc);
  if (opt == null || !opt.enabled()) return null;
  final owner = ctx.db.getOwnerUid();
  _UploadGuardRev? trustedRev;
  final result = await _verifyServerCalcParity(
    ctx,
    svc,
    opt.verifyMonths?.call() ?? const [],
    pct,
    isOwner: opt.isOwner(),
    enabled: () => opt.enabled() && opt.isOwner(),
    onTrusted: () => trustedRev = _captureUploadRev(ctx, svc),
  );
  if (trustedRev == null ||
      _captureUploadRev(ctx, svc) != trustedRev ||
      !_sameAccount(ctx, owner) ||
      !opt.enabled() ||
      !opt.isOwner() ||
      result != ServerCalcVerdict.trusted ||
      !serverCalcTrusted(ctx)) {
    return null;
  }
  return trustedRev;
}

/// ناتجُ الخادم كأرقام شهر (null ⇒ شكلٌ غيرُ صالح).
MonthMoney? serverRowsToMoney(List<ServerSnapshotRow> rows, String month) {
  return parseMoneySnapshotRows(rows, month)?.money;
}

bool _sameAccount(SyncContext ctx, String? owner) =>
    !ctx.isStaleEpoch && ctx.db.getOwnerUid() == owner;

Map<String, ServerMonthFp>? _uniqueFingerprints(
  List<ServerMonthFp>? rows,
  List<String> months,
) {
  if (rows == null || rows.length != months.length) return null;
  final out = <String, ServerMonthFp>{};
  for (final f in rows) {
    if (!months.contains(f.month) ||
        out.containsKey(f.month) ||
        f.fp.isEmpty ||
        f.liveCount < 0 ||
        f.maxTxid < 0) {
      return null;
    }
    out[f.month] = f;
  }
  return out.length == months.length ? out : null;
}

bool _sameFingerprint(ServerMonthFp a, ServerMonthFp b) =>
    a.month == b.month &&
    a.fp == b.fp &&
    a.liveCount == b.liveCount &&
    a.maxTxid == b.maxTxid;

/// Remote reads cannot certify missing raw rows; they can only prove that the
/// existing local/account/completeness evidence did not change across awaits.
class _RemoteMoneyGuard {
  _RemoteMoneyGuard(this.ctx, this.svc, this.months, {this.allowed})
      : owner = ctx.db.getOwnerUid(),
        rev = _captureUploadRev(ctx, svc),
        cursor = _readCursor(ctx),
        evicted = {for (final m in months) m: svc.monthIsEvicted(m)};
  final SyncContext ctx;
  final MoneySnapshotService svc;
  final List<String> months;
  final bool Function()? allowed;
  final String? owner;
  final _UploadGuardRev rev;
  final int cursor;
  final Map<String, bool> evicted;

  bool get evidenceChanged =>
      _sameAccount(ctx, owner) &&
      (_captureUploadRev(ctx, svc) != rev || _readCursor(ctx) != cursor);

  bool valid() =>
      _sameAccount(ctx, owner) &&
      (allowed?.call() ?? true) &&
      svc.enabled &&
      ctx.isOnline() &&
      _captureUploadRev(ctx, svc) == rev &&
      _readCursor(ctx) == cursor &&
      months.every(
        (m) =>
            !svc.rowsLocal(m) &&
            svc.monthIsEvicted(m) == evicted[m] &&
            !_dirtyOrQueuedMonths(ctx).contains(m) &&
            !_hasDirtyOrQueuedDebt(ctx, m) &&
            _dependenciesComplete(ctx, svc, m),
      );
}

/// فرقُ (محلي ⇒ خادم) حقلاً بحقل. ترتيبُ العيادات متساويةِ الإيراد غيرُ ملزِم (الفرزُ غيرُ
/// مستقرٍّ في Dart) — لكنّ تسلسلَ الإيرادات وقيمَ كلِّ عيادةٍ بالاسم ملزِمان.
Map<String, String> serverCalcDiff(MonthMoney local, MonthMoney server) {
  final out = <String, String>{};
  for (final k in {...local.main.keys, ...server.main.keys}) {
    if (local.main[k] != server.main[k]) {
      out[k] = '${local.main[k]} ⇒ ${server.main[k]}';
    }
  }
  if (local.clinics.length != server.clinics.length) {
    out['clinics.length'] = '${local.clinics.length} ⇒ ${server.clinics.length}';
  } else {
    final byName = {for (final c in server.clinics) c.name: c};
    for (final c in local.clinics) {
      final o = byName[c.name];
      if (o == null || o != c) out['clinic:${c.name}'] = '$c ⇒ ${o ?? 'غائب'}';
    }
    for (var i = 0; i < local.clinics.length; i++) {
      if (local.clinics[i].revenue != server.clinics[i].revenue) {
        out['clinics.order[$i]'] =
            '${local.clinics[i].revenue} ⇒ ${server.clinics[i].revenue}';
      }
    }
  }
  return out;
}

/// أهليةُ شهرٍ لفحص التكافؤ: محليٌّ كاملٌ، نظيفٌ (لا متسخَ ولا طابور)، والخادمُ على
/// المؤشّر نفسِه وعددُ صفوفه الحيّة = المحلي، ولديه مال (شهرٌ فارغٌ لا يُثبت شيئاً).
Future<Map<String, ServerMonthFp>?> _eligibleParityMonths(
  SyncContext ctx,
  MoneySnapshotService svc,
  MoneySnapshotTransport tr,
  Iterable<String> candidates,
  int maxMonths,
) async {
  final months = ({...candidates}.toList()..sort()).reversed.toList();
  if (months.isEmpty) return const {};
  final fps = <String, ServerMonthFp>{};
  for (final c in _chunks(months, kFingerprintChunk)) {
    final part = _uniqueFingerprints(await tr.moneyMonthFingerprints(c), c);
    if (part == null) return null;
    fps.addAll(part);
  }
  final out = <String, ServerMonthFp>{};
  for (final f in fps.values) {
    if (out.length >= maxMonths) break;
    // Verification is read-only until its final verdict. Incomplete evidence
    // must not be healed by the verifier's own writes across a race window.
    if (f.liveCount > 0 &&
        _monthUploadPrecheck(ctx, svc, f, _readCursor(ctx), allowHeal: false) ==
            null) {
      out[f.month] = f;
    }
  }
  return out;
}

/// يفحص التكافؤَ ويسجّل الحكم. **لا يرمي.** يُعيد الحكمَ المخزَّن إن وُجد (ما لم [force]).
Future<ServerCalcVerdict> verifyServerCalcParity(
  SyncContext ctx,
  MoneySnapshotService svc,
  Iterable<String> candidateMonths,
  num pct, {
  required bool isOwner,
  int maxMonths = 3,
  bool force = false,
  bool Function()? enabled,
}) =>
    _verifyServerCalcParity(
      ctx,
      svc,
      candidateMonths,
      pct,
      isOwner: isOwner,
      maxMonths: maxMonths,
      force: force,
      enabled: enabled,
    );

Future<ServerCalcVerdict> _verifyServerCalcParity(
  SyncContext ctx,
  MoneySnapshotService svc,
  Iterable<String> candidateMonths,
  num pct, {
  required bool isOwner,
  int maxMonths = 3,
  bool force = false,
  bool Function()? enabled,
  void Function()? onTrusted,
}) async {
  try {
    final owner = ctx.db.getOwnerUid();
    bool active() =>
        _sameAccount(ctx, owner) &&
        svc.enabled &&
        ctx.isOnline() &&
        (enabled?.call() ?? true);
    if (!active()) return ServerCalcVerdict.off;
    final t = ctx.transport;
    if (t is! MoneyComputeTransport || t is! MoneySnapshotTransport) {
      return ServerCalcVerdict.unavailable;
    }
    if (!isOwner) return ServerCalcVerdict.unavailable; // العضو لا يرى '*'
    final st = readServerCalcState(ctx);
    if (!force &&
        st != null &&
        st.owner == (owner ?? '') &&
        st.calcVersion == kMoneySnapshotCalcVersion) {
      if (st.trusted) onTrusted?.call();
      return st.trusted
          ? ServerCalcVerdict.trusted
          : ServerCalcVerdict.untrusted;
    }
    if (!ctx.isOnline()) return ServerCalcVerdict.unavailable;
    final tr = t as MoneySnapshotTransport;
    final ct = t as MoneyComputeTransport;
    final rev = _captureUploadRev(ctx, svc);
    final elig = await _eligibleParityMonths(
      ctx,
      svc,
      tr,
      candidateMonths,
      maxMonths,
    );
    if (!active() || _captureUploadRev(ctx, svc) != rev || elig == null) {
      return ServerCalcVerdict.unavailable;
    }
    if (elig.isEmpty) return ServerCalcVerdict.noEligibleMonths;
    final months = elig.keys.toList()..sort();
    bool evidenceCurrent() =>
        active() &&
        _captureUploadRev(ctx, svc) == rev &&
        elig.values.every(
          (f) =>
              _monthUploadPrecheck(
                ctx,
                svc,
                f,
                _readCursor(ctx),
                allowHeal: false,
              ) ==
              null,
        );

    final served = <String, List<ServerSnapshotRow>>{};
    for (final m in months) {
      await _yield();
      if (!evidenceCurrent()) return ServerCalcVerdict.unavailable;
      final rows = await ct.computeMoneyMonth(m, pct);
      if (!evidenceCurrent()) return ServerCalcVerdict.unavailable;
      if (rows == null) return ServerCalcVerdict.unavailable; // الدالةُ غائبة
      served[m] = rows;
    }
    // الخادمُ لم يتغيّر أثناء الحساب (وإلا فالشهرُ لا يُحكم به).
    final again = _uniqueFingerprints(
      await tr.moneyMonthFingerprints(months),
      months,
    );
    if (again == null ||
        !evidenceCurrent() ||
        !months.every((m) => _sameFingerprint(elig[m]!, again[m]!))) {
      return ServerCalcVerdict.unavailable;
    }
    final diffAll = <String, String>{};
    var compared = 0;
    final checked = <String>[];
    for (final m in months) {
      await _yield();
      if (!evidenceCurrent()) return ServerCalcVerdict.unavailable;
      final local = svc.computeLive(m, pct);
      final srv = serverRowsToMoney(served[m]!, m);
      compared++;
      checked.add(m);
      if (srv == null) {
        diffAll['$m/shape'] = 'ناتجُ الخادم بشكلٍ غيرِ صالح';
        continue;
      }
      for (final e in serverCalcDiff(local.money, srv).entries) {
        diffAll['$m/${e.key}'] = e.value;
      }
      final sf = served[m]!.any((r) => r.usesFallback);
      if (sf != local.usesFallback) {
        diffAll['$m/usesFallback'] = '${local.usesFallback} ⇒ $sf';
      }
      for (final r in served[m]!) {
        if (r.doctorPct == null || r.doctorPct!.toDouble() != pct.toDouble()) {
          diffAll['$m/doctorPct'] = '$pct ⇒ ${r.doctorPct}';
          break;
        }
      }
    }
    if (!evidenceCurrent()) return ServerCalcVerdict.unavailable;
    if (compared == 0) return ServerCalcVerdict.noEligibleMonths;
    if (diffAll.isEmpty) {
      _writeServerCalcState(ctx, true, checked, const {});
      // Capture after our safe metadata write, before yielding back to callers.
      onTrusted?.call();
      return ServerCalcVerdict.trusted;
    }
    _writeServerCalcState(ctx, false, checked, {
      for (final e in diffAll.entries.take(40)) e.key: e.value,
    });
    recordError(
      StateError(
        'server money calc parity FAILED — untrusted: '
        '${diffAll.entries.take(12).map((e) => '${e.key}: ${e.value}').join(' | ')}',
      ),
      StackTrace.current,
      context: 'money_servercalc:parity',
    );
    return ServerCalcVerdict.untrusted;
  } catch (e, st) {
    recordError(e, st, context: 'money_servercalc:verify');
    return ServerCalcVerdict.unavailable;
  }
}

/// أشهرٌ قديمةٌ ناقصةٌ محلياً ⇒ من `compute_money_month` (إن وُثِّق) تُخزَّن لقطةً محلية.
/// لا رفعَ من هذا المسار: بناءُ لقطات الخادم لدورٍ موثوق فقط.
/// **لا يرمي.** غيرُ موثوق/مُطفأ/عضو ⇒ لا شيء.
Future<Set<String>> fetchServerCalcMonths(
  SyncContext ctx,
  MoneySnapshotService svc,
  Iterable<String> months,
  num pct,
  ServerCalcOptions opt,
) async {
  final ok = <String>{};
  try {
    final owner = ctx.db.getOwnerUid();
    bool active() => _sameAccount(ctx, owner) && opt.enabled() && opt.isOwner();
    if (!opt.enabled() || !svc.enabled) return ok;
    final t = ctx.transport;
    if (t is! MoneyComputeTransport || t is! MoneySnapshotTransport) return ok;
    if (!active()) return ok;
    final trustedRev = await _ensureServerCalcTrusted(ctx, svc, pct, opt);
    if (trustedRev == null ||
        _captureUploadRev(ctx, svc) != trustedRev ||
        !active()) {
      return ok;
    }
    final tr = t as MoneySnapshotTransport;
    final ct = t as MoneyComputeTransport;
    final need = snapshotDownloadCandidates(svc, months, pct);
    for (final m in need) {
      final guard = _RemoteMoneyGuard(ctx, svc, [m]);
      await _yield();
      if (!active() || !guard.valid() || !serverCalcTrusted(ctx)) break;
      final fp0 = _uniqueFingerprints(await tr.moneyMonthFingerprints([m]), [
        m,
      ]);
      if (fp0 == null || !active() || !guard.valid()) break;
      final rows = await ct.computeMoneyMonth(m, pct);
      if (rows == null || !active() || !guard.valid()) break;
      final fp1 = _uniqueFingerprints(await tr.moneyMonthFingerprints([m]), [
        m,
      ]);
      if (fp1 == null ||
          !active() ||
          !guard.valid() ||
          !serverCalcTrusted(ctx) ||
          !_sameFingerprint(fp0[m]!, fp1[m]!)) {
        break;
      }
      if (!svc.acceptServerRows(m, rows, pct)) continue;
      ok.add(m);
    }
  } catch (e, st) {
    recordError(e, st, context: 'money_servercalc:fetch');
  }
  return ok;
}
