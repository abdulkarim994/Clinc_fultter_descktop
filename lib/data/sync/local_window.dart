/// H5 — **المُخلي التلقائي للنافذة المحلية**.
///
/// يُخلي شهراً شهراً (سجلات · تركيبات · مصروفات) الأشهرَ الأقدمَ من النافذة،
/// بعد أن تُبنى **لقطةُ مال صالحة** لذلك الشهر داخل المعاملة نفسها. القاعدة
/// الحاكمة: **عند الشك لا حذف**.
///
/// * الشروط (كلها): المفتاح `localWindow` (غياب = تشغيل بقرار المالك · `false`
///   = إطفاء · أيُّ نوعٍ آخر = إطفاء) يُعاد قراءته قبل **كل شهر وكل دفعة** · آخر مزامنة
///   ناجحة · لا معلّق للدفع · خمول · مرور [minUptime] على الإقلاع · التاريخ
///   مسحوبٌ كاملاً.
/// * لا يُحذف أبداً: `_dirty=1` (عموداً أو كتلة) · ما في `sync_queue` · ما بلا
///   `server_seq` · سجلٌّ/تركيبةٌ مرتبطةٌ بدينٍ **مفتوح** (متبقٍّ ≥ 0.01 من
///   `recomputeDebts`) · أصلُ الدين ودفعاتُه حين يفتقد دينُها محلياً · سجلُّ
///   تحليلٍ `incomeDate` له داخل النافذة · ما ثُبّت (pin) في 24 ساعة.
/// * الديون نفسُها لا تُخلى إطلاقاً (مفتوحةً أو مسدّدة) — أكثرُ أماناً من
///   المطلوب؛ حجمُها صغير.
/// * الفهرس: `clinical.evicted.v1` (تقرؤه التغطيةُ ⇒ الشهرُ «غيرُ مغطّى» ⇒
///   جلبٌ) + `window.evicted.v1` (قائمة أشهر YYYY-MM لهذا المُخلي).
/// * المواعيد لا تُمسّ (لا مسارَ استرجاعٍ لها — انظر التقرير).
library;

import 'dart:convert';

import '../../core/money.dart' show toCents;
import '../../core/utils/js_compat.dart' show jsTruthy;
import '../db/local_db.dart';
import '../repositories/repositories.dart' show Repositories;
import 'db_sync.dart' show getMetaValue, setMetaValue;
import 'patient_retention.dart';
import 'merge/recompute.dart' show recomputeDebts;
import 'space_maintenance.dart'
    show EvictedMonth, addEvictedIndexInTx, evictedIndex;

typedef _DebtProtection = ({
  Set<String> openDebtIds, Set<String> linked, Set<String> allDebtIds,
  Set<String> settledSources,
});

const String kWindowEvictedKey = 'window.evicted.v1';
const String kWindowPinnedKey = 'window.pinned.v1';
const Duration kWindowPinTtl = Duration(hours: 24);
const int kWindowChunk = 500;
const String kWindowFlag = 'localWindow';
const List<String> kWindowEntities = ['records', 'prosthetics', 'expenses'];

/// قرارُ المالك (2026-10-22 23:00): الإخلاءُ **مشغَّلٌ افتراضياً**.
/// الغيابُ ⇒ مشغَّل · `false` ⇒ مفتاحُ الإطفاء · أيُّ قيمةٍ أخرى ⇒ مطفأ (عند الشك لا حذف).
bool localWindowEnabled(Map<String, Object?>? config) {
  if (config == null) return false;
  final v = config[kWindowFlag];
  if (v == null) return true;
  return v == true;
}

/// يثبّت أشهراً مجلوبةً من إعادة الإخلاء 24 ساعة.
void pinMonthsFromEviction(LocalDb db, String entity, Iterable<String> months,
    {DateTime? now}) {
  final map = _readPins(db);
  final exp = (now ?? DateTime.now()).add(kWindowPinTtl).millisecondsSinceEpoch;
  for (final m in months) {
    map['$entity|$m'] = exp;
  }
  setMetaValue(db, kWindowPinnedKey, jsonEncode(map));
}

Map<String, int> _readPins(LocalDb db) {
  try {
    final raw = '${getMetaValue(db, kWindowPinnedKey) ?? ''}';
    if (raw.isEmpty || raw == 'null') return <String, int>{};
    return {
      for (final e in (jsonDecode(raw) as Map).entries)
        '${e.key}': (e.value as num).toInt()
    };
  } catch (_) {
    return <String, int>{};
  }
}

/// T1 — أشهرٌ (`entity|YYYY-MM`) جُلبت كاملةً عند الطلب: تُحتسب «مغطّاة» حتى لو
/// كانت أقدمَ من عتبة النافذة. تُشطب عند إخلائها بقاعدة الأشهر الستة.
const String kWindowFetchedKey = 'window.fetched.v1';

List<String> windowFetchedKeys(LocalDb db) {
  try {
    final raw = '${getMetaValue(db, kWindowFetchedKey) ?? ''}';
    if (raw.isEmpty || raw == 'null') return <String>[];
    return [for (final e in (jsonDecode(raw) as List)) '$e'];
  } catch (_) {
    return <String>[];
  }
}

/// هل جُلب (كيان، شهر) كاملاً بعد التمهيد؟
bool windowMonthFetched(LocalDb db, String entity, String month) =>
    windowFetchedKeys(db).contains('$entity|$month');

/// يسجّل أنّ [months] جُلبت كاملةً لـ[entity] **ويشطبها من فهرسَي الإخلاء**
/// (`clinical.evicted.v1` و`window.evicted.v1`). أفضلُ جهد؛ لا يرمي.
void markWindowMonthsFetched(
    LocalDb db, String entity, Iterable<String> months) {
  try {
    final ms = months.toList();
    final cur = windowFetchedKeys(db);
    for (final m in ms) {
      final k = '$entity|$m';
      cur
        ..remove(k)
        ..add(k);
    }
    final trimmed = cur.length > 600 ? cur.sublist(cur.length - 600) : cur;
    setMetaValue(db, kWindowFetchedKey, jsonEncode(trimmed));
    clearWindowEvicted(db, entity, ms);
  } catch (_) {}
}

/// يشطب (entity, month) من `clinical.evicted.v1`، ويشطب الشهرَ من
/// `window.evicted.v1` متى لم يبقَ له كيانٌ مُخلى في الفهرس الأول.
void clearWindowEvicted(LocalDb db, String entity, Iterable<String> months) {
  try {
    final ms = months.toSet();
    final idx = evictedIndex(db);
    final kept = [
      for (final e in idx)
        if (!(e.entity == entity && ms.contains(e.month)))
          '${e.entity}|${e.month}'
    ];
    if (kept.length != idx.length) {
      setMetaValue(db, 'clinical.evicted.v1', jsonEncode(kept));
    }
    final still = {
      for (final e in idx)
        if (!(e.entity == entity && ms.contains(e.month))) e.month
    };
    final win = windowEvictedMonths(db);
    final out = [
      for (final m in win)
        if (!(ms.contains(m) && !still.contains(m))) m
    ];
    if (out.length != win.length) {
      setMetaValue(db, kWindowEvictedKey, jsonEncode(out));
    }
  } catch (_) {}
}

/// أشهرُ الإخلاء المسجَّلة لهذا المُخلي.
List<String> windowEvictedMonths(LocalDb db) {
  try {
    final raw = '${getMetaValue(db, kWindowEvictedKey) ?? ''}';
    if (raw.isEmpty || raw == 'null') return <String>[];
    return [for (final e in (jsonDecode(raw) as List)) '$e'];
  } catch (_) {
    return <String>[];
  }
}

class LocalWindowReport {
  LocalWindowReport(this.stopped);
  /// '' اكتمل · disabled · not_synced · pending · busy · boot · no_history · error
  String stopped;
  final Map<String, int> deleted = {};
  final List<String> months = [];
  int snapshotsBuilt = 0;
  int tombstonesPruned = 0, conflictsPruned = 0;
  int get totalDeleted => deleted.values.fold(0, (a, b) => a + b);
}

class _Abort implements Exception {
  _Abort(this.why);
  final String why;
}

/// م82 — منفذُ اللقطات: طبقةُ البيانات لا تستورد من features؛ التطبيقُ يحقن
/// خدمةَ اللقطات المالية (features/finance/money_snapshots.dart) عبر هذا العقد.
abstract class MonthSnapshotPort {
  String windowStartMonth();

  /// يُرجع true إن وُجدت لقطةٌ صالحةٌ للشهر بهذه النسبة.
  bool hasValid(String month, num doctorPct);

  void build(String month, num doctorPct);

  T runWithTriggersSuspended<T>(T Function() body);
}

/// يصنع منفذاً لنافذةٍ بحجمٍ وساعةٍ معيّنين.
typedef MonthSnapshotPortFactory = MonthSnapshotPort Function(
    {required int windowMonths, required DateTime Function() now});

class LocalWindowEvictor {
  LocalWindowEvictor(
    this.repos, {
    required this.snapshots,
    required this.config,
    required this.lastSyncOk,
    required this.pendingPush,
    required this.fullHistory,
    this.isIdle,
    DateTime Function()? now,
    DateTime? bootAt,
    this.minUptime = const Duration(seconds: 120),
    this.windowMonths = 6,
    this.chunk = kWindowChunk,
    this.doctorPct,
    this.beforeChunk,
    this.canRestore,
    this.onMonthEvicted,
  })  : _now = now ?? DateTime.now,
        _bootAt = bootAt ?? (now ?? DateTime.now)();

  final Repositories repos;
  LocalDb get db => repos.db;

  /// منفذُ اللقطات المحقون (انظر [MonthSnapshotPort]).
  final MonthSnapshotPortFactory snapshots;
  MonthSnapshotPort _port() => snapshots(windowMonths: windowMonths, now: _now);

  /// يُقرأ قبل كل دفعة (مفتاح الإطفاء).
  final Map<String, Object?> Function() config;
  final bool Function() lastSyncOk;
  final int Function() pendingPush;
  final bool Function() fullHistory;
  final bool Function()? isIdle;
  final DateTime Function() _now;
  final DateTime _bootAt;
  final Duration minUptime;
  final int windowMonths;
  final int chunk;
  final num Function()? doctorPct;

  /// هل توجد قناةُ جلبٍ (تُسترجع منها الأشهرُ المُخلاة)؟ false ⇒ لا إخلاء.
  /// null (اختبارات) ⇒ مسموح.
  final bool Function()? canRestore;

  /// بعد كلِّ شهرٍ أُخلي: نبضُ كلِّ مراجع البيانات لتتحدّث الشاشاتُ المفتوحة.
  final void Function(String month)? onMonthEvicted;

  /// خطّافُ اختبار: يُنادى قبل كل دفعة حذف (داخل المعاملة).
  final void Function(String entity, String month)? beforeChunk;

  bool _running = false;
  int _lastUserMs = 0;

  /// يُنادى من الواجهة عند أي نشاط مستخدم (اختياري).
  void noteUserActivity() => _lastUserMs = _now().millisecondsSinceEpoch;

  bool _flagOn() {
    try {
      return localWindowEnabled(config());
    } catch (_) {
      return false;
    }
  }

  /// نسبةُ الطبيب = نفسُ قاعدة المال (provider يمرّر moneyDoctorPctOf).
  /// فشلُ القراءة ⇒ إيقافٌ (لا افتراضَ 50 صامت).
  num _pct() {
    try {
      return doctorPct?.call() ?? 50;
    } catch (_) {
      throw _Abort('error');
    }
  }

  /// أولُ شهر داخل النافذة (`YYYY-MM`).
  String windowStart() => _port().windowStartMonth();

  /// 🔴 **المدخل الوحيد**: يُنادى عند الخمول (لا في الإقلاع).
  Future<LocalWindowReport> onIdle() async {
    if (_running) return LocalWindowReport('busy');
    _running = true;
    try {
      return await _run();
    } catch (_) {
      return LocalWindowReport('error');
    } finally {
      _running = false;
    }
  }

  String? _gate() {
    if (!_flagOn()) return 'disabled';
    try {
      if (canRestore != null && !canRestore!()) return 'no_fetcher';
    } catch (_) {
      return 'no_fetcher';
    }
    if (_now().difference(_bootAt) < minUptime) return 'boot';
    if (!lastSyncOk()) return 'not_synced';
    if (pendingPush() != 0 || _queuePending() != 0) return 'pending';
    if (!fullHistory()) return 'no_history';
    if (_lastUserMs != 0 &&
        _now().millisecondsSinceEpoch - _lastUserMs < 30000) {
      return 'busy';
    }
    try {
      if (isIdle != null && !isIdle!()) return 'busy';
    } catch (_) {
      return 'busy';
    }
    return null;
  }

  int _queuePending() {
    try {
      return (db.queryFirst(
                  "SELECT COUNT(*) c FROM sync_queue WHERE IFNULL(status,'pending') <> 'done'")?['c']
              as num?)
          ?.toInt() ??
          1;
    } catch (_) {
      return 1; // شك ⇒ لا حذف
    }
  }

  Future<LocalWindowReport> _run() async {
    final g = _gate();
    if (g != null) return LocalWindowReport(g);
    final rep = LocalWindowReport('');
    _prune(rep);
    final start = windowStart();
    final owner = db.getOwnerUid();
    final months = _candidateMonths(start);
    // The eviction work itself never mutates debts. Between months the event
    // loop can accept new writes on this connection or an external connection.
    // Reuse the projection only when neither change counter has moved.
    Object stamp() => (
      db.queryFirst('SELECT total_changes() AS n')!['n'],
      db.queryFirst('PRAGMA data_version')!['data_version'],
    );
    Object? previous;
    _DebtProtection? protection;
    Set<String>? edits;
    for (final m in months) {
      await Future<void>.delayed(Duration.zero);
      final g2 = _gate();
      if (g2 != null) {
        rep.stopped = g2;
        break;
      }
      try {
        if (owner != db.getOwnerUid()) {
          rep.stopped = 'account_changed';
          break;
        }
        final n = _evictMonth(m, start, rep, () {
          if (previous != stamp()) {
            protection = _debtSets();
            edits = editedPatients(db, start);
          }
          return (protection!, edits!);
        }, () { previous = stamp(); });
        if (n > 0) {
          rep.months.add(m);
          try {
            onMonthEvicted?.call(m);
          } catch (_) {}
        }
      } on _Abort catch (a) {
        rep.stopped = a.why;
        break;
      } catch (_) {
        rep.stopped = 'error';
        break;
      }
    }
    return rep;
  }

  List<String> _candidateMonths(String start) {
    final set = <String>{};
    for (final t in kWindowEntities) {
      final oc = db.ownerClause();
      for (final r in db.query(
          "SELECT DISTINCT substr(date,1,7) m FROM $t WHERE _deleted = 0 "
          "AND date GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]*' "
          'AND substr(date,1,7) < ?${oc.sql}',
          [start, ...oc.params])) {
        set.add('${r['m']}');
      }
    }
    return set.toList()..sort();
  }

  // ── الديون المفتوحة (نفسُ قاعدة recomputeDebts) ─────────────────────────

  /// (مفتوحة: معرّفاتُ الدين + معرّفاتُ السجلات/التراكيب المرتبطة بها،
  ///  معرّفاتُ كلِّ الديون المحلية).
  _DebtProtection _debtSets() {
    final paid = <String>{};
    final open = <String>{}, linked = <String>{}, all = <String>{};
    final oc = db.ownerClause();
    for (final raw
        in db.query('SELECT * FROM debts WHERE _deleted = 0${oc.sql}', oc.params)) {
      final d = parseRowDataInPlace(Map<String, Object?>.from(raw));
      final id = '${d['id']}';
      all.add(id);
      final rc = recomputeDebts(Map<String, Object?>.from(d));
      final remC = toCents(rc['remaining']);
      if (remC > 0 || _truthy(raw['_dirty']) || _truthy(d['_dirty'])) {
        open.add(id);
        void add(Object? v) {
          if (v != null && '$v'.isNotEmpty && '$v' != 'null') linked.add('$v');
        }

        add(d['recordId']);
        add(d['prostheticId']);
        add(d['record_id']);
        add(d['prosthetic_id']);
        final ins = d['installments'];
        if (ins is List) {
          for (final i in ins) {
            if (i is Map) {
              add(i['recordId']);
              add(i['prostheticId']);
              add(i['record_id']);
              add(i['prosthetic_id']);
            }
          }
        }
      } else {
        for (final key in ['recordId', 'prostheticId', 'debtId', 'record_id', 'prosthetic_id']) {
          if (d[key] != null) paid.add('${d[key]}');
        }
      }
    }
    return (openDebtIds: open, linked: linked, allDebtIds: all, settledSources: paid);
  }

  Set<String> _queued(String table) {
    final out = <String>{};
    try {
      for (final r in db.query(
          'SELECT record_id FROM sync_queue WHERE table_name = ?', [table])) {
        out.add('${r['record_id']}');
      }
    } catch (_) {
      // لا نعرف ⇒ نمنع كل شيء
      throw _Abort('error');
    }
    return out;
  }

  bool _truthy(Object? v) =>
      v == true || (v is num && v != 0) || v == '1' || v == 'true';

  /// معرّفاتُ صفوفٍ **قابلةٌ للحذف** في (جدول، شهر) — تُحسب داخل المعاملة.
  List<String> _plan(String table, String month, String windowStart,
      _DebtProtection ds,
      Set<String> queued, Set<String> edits, Set<String>? eligible) {
    final oc = db.ownerClause();
    final out = <String>[];
    final reading = eligible == null
        ? expiredCopies(db, table, month, _now(), active: true)
        : const <String>{};
    final rows = db.query(
        'SELECT * FROM $table WHERE _deleted = 0 AND IFNULL(_dirty,0) = 0 '
        'AND server_seq IS NOT NULL AND server_seq > 0 '
        'AND substr(date,1,7) = ?${oc.sql}',
        [month, ...oc.params]);
    for (final raw in rows) {
      final id = '${raw['id']}';
      if (eligible != null && !eligible.contains(id)) continue;
      if (queued.contains(id) || reading.contains(id)) continue;
      if (ds.linked.contains(id)) continue;
      Map<String, Object?> r;
      try {
        r = parseRowDataInPlace(Map<String, Object?>.from(raw));
      } catch (_) {
        continue; // كتلة فاسدة ⇒ تبقى
      }
      if (_truthy(r['_dirty']) ||
          edits.contains(r['patient_id']) || edits.contains(raw['patient_id'])) {
        continue;
      }
      if (table == 'expenses') {
        // سحوباتُ الرواتب (salaryWithdrawnThrough تجمع كلَّ التاريخ) وأيُّ
        // مصروفٍ مرتبطٍ بموظف: لا إخلاء أبداً.
        final cat = '${r['category'] ?? raw['category'] ?? ''}';
        final emp = r['employee_id'] ?? r['employeeId'] ?? raw['employee_id'];
        if (cat == 'salary_withdrawal' ||
            (emp != null && '$emp'.isNotEmpty && '$emp' != 'null')) {
          continue;
        }
      }
      if (table == 'records' || table == 'prosthetics') {
        // سجلٌّ يحمل موعداً (يغذّي التقويم): يبقى ما لم يكن موعدُه أقدمَ من
        // اليوم-31. موعدٌ غيرُ مقروء ⇒ يبقى.
        if (jsTruthy(r['appointment']) && !_apptOlderThanCutoff(r['appointment'])) {
          continue;
        }
      }
      if (table == 'records') {
        final debtId = r['debtId'] ?? r['_debtId'];
        final hasDebtRef = debtId != null && '$debtId'.isNotEmpty;
        if (hasDebtRef) {
          // مرتبطٌ بمفتوح ⇒ يبقى. بدينٍ غائبٍ محلياً ⇒ يبقى (لا نعرف).
          if (ds.openDebtIds.contains('$debtId') ||
              !ds.allDebtIds.contains('$debtId')) {
            continue;
          }
        }
        if (_truthy(r['isDebt']) && !ds.allDebtIds.contains(id) ) {
          // أصلُ دَين لا نجد دَينَه مرتبطاً بنا: نحتاط.
          if (!ds.settledSources.contains(id)) continue;
        }
        final inc = '${r['incomeDate'] ?? ''}';
        if (inc.compareTo(windowStart) >= 0 && inc.isNotEmpty) continue;
      } else if (table == 'prosthetics') {
        if (_truthy(r['isDebt']) && !ds.settledSources.contains(id)) continue;
      }
      out.add(id);
    }
    return out;
  }

  bool _apptOlderThanCutoff(Object? a) {
    try {
      var v = a;
      if (v is Map) v = v['date'] ?? v['appointment'];
      final s = '$v';
      if (s.length < 10) return false;
      final d = DateTime.tryParse(s.substring(0, 10));
      if (d == null) return false;
      final n = _now();
      final cutoff =
          DateTime(n.year, n.month, n.day).subtract(const Duration(days: 31));
      return d.isBefore(cutoff);
    } catch (_) {
      return false;
    }
  }

  /// يُخلي شهراً في معاملة واحدة، ويعيد عدد الصفوف المحلية المحذوفة.
  int _evictMonth(String month, String windowStart, LocalWindowReport rep,
      (_DebtProtection, Set<String>) Function() protections,
      void Function() remember) {
    final svc = _port();
    final already = {
      for (final e in _evictedNow()) '${e.entity}|${e.month}'
    };
    final pins = _readPins(db);
    final nowMs = _now().millisecondsSinceEpoch;
    var total = 0;
    db.transaction(() {
      // (1) لقطةٌ صالحة بصفوفٍ **كاملةِ الحضور**: شهرٌ مفهرسٌ كمُخلى جزئياً لا
      // يُبنى منه (صفوفه ناقصة) — يُجلب أولاً.
      final floor = '${getMetaValue(db, 'sync.window.floor.v1') ?? ''}';
      // A bounded evicted index cannot enumerate every year of history.
      final belowFloor = floor.isNotEmpty && month.compareTo(floor) < 0;
      final partial = belowFloor || kWindowEntities.any((e) => already.contains('$e|$month'));

      final pinned = kWindowEntities.any((e) {
        final x = pins['$e|$month'];
        return x != null && x > nowMs;
      });
      if (pinned) return;
      final eligible = <String, Set<String>>{};
      if (partial) {
        for (final t in kWindowEntities) {
          eligible[t] = belowFloor || already.contains('$t|$month')
              ? expiredCopies(db, t, month, _now())
              : const <String>{};
        }
        if (eligible.values.every((ids) => ids.isEmpty)) return;
      } else {
        final pct = _pct();
        if (!svc.hasValid(month, pct)) {
          svc.build(month, pct);
          rep.snapshotsBuilt++;
        }
        if (!svc.hasValid(month, pct)) throw _Abort('error');
      }
      final (ds, edits) = protections();
      final del = <String, List<String>>{};
      for (final t in kWindowEntities) {
        del[t] = eligible[t]?.isEmpty == true ? [] :
            _plan(t, month, windowStart, ds, _queued(t), edits, eligible[t]);
      }
      if (del.values.every((l) => l.isEmpty)) {
        remember();
        return;
      }
      // (4) المحفّزات موقوفةٌ داخل المعاملة وحدَها.
      svc.runWithTriggersSuspended(() {
        final idx = <EvictedMonth>[];
        for (final t in kWindowEntities) {
          final ids = del[t]!;
          if (ids.isEmpty) continue;
          for (var i = 0; i < ids.length; i += chunk) {
            if (!_flagOn()) throw _Abort('disabled');
            beforeChunk?.call(t, month);
            final part = ids.sublist(
                i, i + chunk > ids.length ? ids.length : i + chunk);
            final ph = List.filled(part.length, '?').join(',');
            db.execute(
                'DELETE FROM $t WHERE id IN ($ph) AND _deleted = 0 '
                'AND IFNULL(_dirty,0) = 0',
                part);
            final n = ((db.queryFirst('SELECT changes() n')?['n']) as num?)
                    ?.toInt() ??
                -1;
            if (n != part.length) {
              throw StateError('local-window: expected ${part.length} got $n');
            }
            // (3) shadow:* لما حُذف.
            db.execute(
                "DELETE FROM sync_meta WHERE key IN "
                "(${List.filled(part.length, '?').join(',')})",
                [for (final id in part) 'shadow:$t:$id']);
            forgetCopies(db, t, part);
            total += n;
            rep.deleted[t] = (rep.deleted[t] ?? 0) + n;
          }
          idx.add((entity: t, month: month));
        }
        // (5) الفهارس — في المعاملة نفسِها.
        addEvictedIndexInTx(db, idx);
        try {
          final f = windowFetchedKeys(db);
          final nf = [
            for (final k in f)
              if (!(k.endsWith('|$month') &&
                  idx.any((e) => k == '${e.entity}|${e.month}')))
                k
          ];
          if (nf.length != f.length) {
            setMetaValue(db, kWindowFetchedKey, jsonEncode(nf));
          }
        } catch (_) {}
        final cur = windowEvictedMonths(db);
        if (!cur.contains(month)) {
          cur.add(month);
          cur.sort();
          setMetaValue(db, kWindowEvictedKey, jsonEncode(cur));
        }
      });
      remember();
    });
    return total;
  }

  List<EvictedMonth> _evictedNow() {
    try {
      final raw = '${getMetaValue(db, 'clinical.evicted.v1') ?? ''}';
      if (raw.isEmpty || raw == 'null') return const [];
      final out = <EvictedMonth>[];
      for (final s in (jsonDecode(raw) as List)) {
        final k = '$s';
        final i = k.indexOf('|');
        if (i > 0) out.add((entity: k.substring(0, i), month: k.substring(i + 1)));
      }
      return out;
    } catch (_) {
      throw _Abort('error'); // فهرسٌ فاسد ⇒ لا نكتب فوقه
    }
  }

  // ── تقليم ───────────────────────────────────────────────────────────────

  void _prune(LocalWindowReport rep) {
    try {
      db.execute(
          "DELETE FROM conflict_log WHERE created_at < datetime('now','-90 days')");
      rep.conflictsPruned =
          ((db.queryFirst('SELECT changes() n')?['n']) as num?)?.toInt() ?? 0;
    } catch (_) {}
    for (final t in const [
      'records',
      'prosthetics',
      'expenses',
    ]) {
      try {
        // شواهدُ الحذف: _deleted=1 غير متسخة، أقدم من 30 يوماً، أُرسلت للخادم.
        final cutoff = _now()
            .subtract(const Duration(days: 30))
            .toUtc()
            .toIso8601String()
            .substring(0, 19)
            .replaceFirst('T', ' ');
        final ids = [
          for (final r in db.query(
              'SELECT id FROM $t WHERE _deleted = 1 AND IFNULL(_dirty,0) = 0 '
              'AND server_seq IS NOT NULL AND server_seq > 0 '
              'AND IFNULL(updated_at, created_at) < ? '
              'AND id NOT IN (SELECT record_id FROM sync_queue WHERE table_name = ? AND record_id IS NOT NULL)',
              [cutoff, t]))
            '${r['id']}',
        ];
        for (var i = 0; i < ids.length; i += chunk) {
          final part =
              ids.sublist(i, i + chunk > ids.length ? ids.length : i + chunk);
          final svc = _port();
          db.transaction(() => svc.runWithTriggersSuspended(() {
            // صفٌّ محذوفٌ منطقياً أصلاً خارج الأرقام ⇒ لا إبطال للقطة.
            db.execute(
                'DELETE FROM $t WHERE id IN (${List.filled(part.length, '?').join(',')}) '
                'AND _deleted = 1 AND IFNULL(_dirty,0) = 0',
                part);
            db.execute(
                'DELETE FROM sync_meta WHERE key IN (${List.filled(part.length, '?').join(',')})',
                [for (final id in part) 'shadow:$t:$id']);
          }));
          rep.tombstonesPruned += part.length;
        }
      } catch (_) {/* أفضلُ جهد — لا حذفَ عند الشك */}
    }
  }
}
