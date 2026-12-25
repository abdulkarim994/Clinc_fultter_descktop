/// خادم مزامنة محلي في الذاكرة — يُستخدم في الاختبارات وفي «الوضع المحلي»
/// للتطبيق إلى أن يُوصل SupabaseTransport في م5.
///
/// يحاكي دلالات الخلفية الفعلية — يحاكي دلالات خلفية Supabase الفعلية
/// (apply_changes / pull_changes في supabase/migrations) بأمانة:
///   • سجل عمليات idempotent بمعرف op_id (إعادة الدفع لا تكرر التطبيق)
///   • حارس LWW بساعة HLC لكل صف (الأقدم لا يسحق الأحدث)
///   • server_seq و txid رتيبان عالمياً؛ pull يقسّم بنافذة [lower, safe) مثبتة
///     مع ترقيم keyset على (txid, server_seq)
library;

import 'dart:convert' show jsonDecode, jsonEncode, utf8;

import 'package:crypto/crypto.dart' show md5;

import '../../core/search/normalize.dart'
    show
        isPhoneLikeQuery,
        kMinServerQueryLength,
        normalizeSearchFileCode,
        normalizeSearchName,
        normalizeSearchPhone,
        sqlTrim,
        trigramSimilarity,
        matchesReorderedSearchTokens;
import '../../core/utils/ar_normalize.dart' show normPhone;
import '../cloud/membership_transport.dart' show MembershipRevokedException;
import 'hlc.dart' show isNewer, kMaxClockDriftMs;
import 'fake_money_compute.dart';
import 'transport.dart';

/// م80 — انتهاء صلاحية الرمز (401) بوصفه صنفاً مستقلاً.
///
/// يُعرَّف هنا لا يُستورَد من `supabase_transport.dart`: تلك الطبقة تستورد
/// الآن من `data/sync/` (دافع التدقيق)، فالاستيراد المعاكس يُنشئ دورة.
/// والاختبار يحتاج تمييز «فشل عام» من «رمز منتهٍ» — مساران مختلفان تماماً.
class FakeAuthException implements Exception {
  FakeAuthException(this.message);
  final String message;
  final int statusCode = 401;
  @override
  String toString() => 'FakeAuthException(401): $message';
}

class SrvRow {
  SrvRow({
    required this.payload,
    required this.hlc,
    required this.deleted,
    this.origin,
    this.clinicId,
    required this.serverSeq,
    required this.txid,
    DateTime? updatedAt,
  }) : updatedAt = updatedAt ?? DateTime.now();

  /// نظيرُ `sync_rows.updated_at` (يقرؤه نطاقُ المرضى «المسجَّلين حديثاً»).
  /// يُضبط عند الكتابة؛ الاختبار يقدّمه للتاريخ لمحاكاة سجلٍّ قديم.
  DateTime updatedAt;

  Map<String, Object?> payload;
  String? hlc;
  bool deleted;
  String? origin;
  Object? clinicId;
  int serverSeq;
  int txid;
}

class FakeSyncServer
    implements
        SyncTransport,
        BootstrapWindowTransport,
        AnalysisIncomeFetchTransport,
        MoneySnapshotTransport,
        MoneyComputeTransport,
        MonthFetchTransport,
        TailFetchTransport,
        ColdPatientReadTransport,
        ActivePatientsTransport,
        PagedPatientSearchTransport,
        UnifiedPatientSearchTransport,
        CancellablePatientSearchTransport {
  int _seq = 0;
  int _txid = 0;

  /// entity → id → row
  final Map<String, Map<String, SrvRow>> rows = {};

  /// applied_ops ledger (idempotent retry dedupe).
  final Set<String> appliedOps = {};

  /// Fault injection: fail the next N applyChanges calls.
  int failPushes = 0;

  /// Fault injection: fail the next N pullChanges calls.
  int failPulls = 0;

  /// م-عزل — يحاكي عضواً أُوقف حسابُه: `pullChanges` يرمي
  /// [MembershipRevokedException] (نظيرُ `{"error":"membership_revoked"}`).
  bool membershipRevoked = false;

  /// م-عزل — رفضٌ لكل عملية (نظيرُ `rejected` في `apply_changes`): معرّفُ الصف ⇒
  /// السبب ('clinic_forbidden' | 'membership_revoked' | 'clinic_readonly').
  /// العمليةُ المرفوضة لا تُكتب ولا تُسجَّل في [appliedOps]. فارغٌ افتراضياً.
  final Map<String, String> rejectOps = {};

  /// حقنُ عطل: أفشِل نداءات `searchPatientsV2` التالية (N) بـ«تعذّر الاتصال».
  int failSearches = 0;

  /// عددُ نداءات `searchPatientsV2` (يقرؤه الاختبار).
  int searchCalls = 0;

  // ── م80 — أمانة المحاكاة: ما كان الخادم الوهمي أودّ من الواقع فيه ──────
  //
  //  التدقيق رصد أن خُضرة الاختبارات تُثبت **أقلّ مما تبدو**: المزيّف كان
  //  متزامناً بلا تأخير، ويُرجع الصفوف مرتّبةً دائماً، ولا يكرّر شيئاً، ولا
  //  يميّز نوع الفشل. فأصنافٌ كاملة من أعطال الميدان **يستحيل** أن تظهر في
  //  الاختبار — لا لأنها غير موجودة بل لأن الأرضية لا تُنتجها.
  //
  //  الأعلام أدناه **مطفأة افتراضياً**: السلوك القديم يبقى كما هو حرفياً،
  //  فلا يتغيّر أي اختبار قائم. وتُشعَل في اختبارات المتانة وحدها.

  /// تأخير صناعي قبل كل ردّ — يكشف السباقات التي يخفيها الردّ الفوري.
  Duration latency = Duration.zero;

  /// يُرجع كل صفّ **مرتين** في الصفحة. الخادم الحقيقي يفعل ذلك عند حدود
  /// الصفحات حين تُحدِّث كتابةٌ متزامنة صفاً إلى txid الصفحة الجارية.
  bool duplicateRows = false;

  /// يعكس ترتيب صفوف الصفحة. مؤشّر السحب يفترض التصاعد على
  /// `(txid, server_seq)` — واستعلامٌ خادميّ بلا ترتيب صريح لا يضمنه.
  bool shuffleRows = false;

  /// يجعل إخفاق الدفع القادم انتهاءَ صلاحية رمز (401) لا عطلاً عاماً.
  /// المسار مختلف تماماً: 401 يستدعي تجديد الرمز وإعادة المحاولة.
  bool nextFailureIsAuth = false;

  /// عدد المرات التي طُلب فيها تجديد الرمز — يقرؤه الاختبار.
  int authFailures = 0;

  int get maxTxid => _txid;

  // ── S6 — نظيرُ `bootstrap_window` (هجرة 0127) ──────────────────────────

  /// يحاكي خادماً بلا الدالة: النداءُ يرمي [BootstrapWindowUnavailable].
  bool bootstrapMissing = false;

  /// حقنُ عطل: أفشِل نداءات `bootstrapWindow` التالية (N).
  int failBootstrap = 0;

  /// كلُّ نداءٍ: (since, after, highWater).
  final List<({String since, BootstrapCursor? after, int? highWater})>
  bootstrapCalls = [];

  static const _bwPhases = <String>[
    'patients', 'settings', 'employees', // 0..2: سجلّ كامل (id)
    'records', 'prosthetics', 'expenses', 'appointments', 'debts',
    'queue_patients', // 3..8: date >= since
  ];

  /// نظيرُ `public.debt_is_open`: status ≠ 'paid' أو remaining > 0.01.
  static bool debtIsOpen(Map<String, Object?> p) {
    final st = '${p['status'] ?? ''}'.trim();
    if (st != 'paid') return true;
    final rem = num.tryParse('${p['remaining'] ?? ''}'.trim()) ?? 0;
    return rem > 0.01;
  }

  /// مفاتيحُ المرحلة [phase] مرتّبةً (ka, kb) — الصفوفُ الحيّةُ فقط.
  List<({String ka, String kb, String entity, String id, SrvRow r})> _bwPhase(
    int phase,
    String since,
    String apptSince,
  ) {
    final out =
        <({String ka, String kb, String entity, String id, SrvRow r})>[];
    void add(String ent, String id, SrvRow r, String ka, String kb) =>
        out.add((ka: ka, kb: kb, entity: ent, id: id, r: r));
    String dateOf(SrvRow r) => '${r.payload['date'] ?? ''}';
    bool hasDate(SrvRow r) => r.payload['date'] != null;
    final live = <String, Map<String, SrvRow>>{
      for (final e in rows.entries)
        e.key: {
          for (final x in e.value.entries)
            if (!x.value.deleted) x.key: x.value,
        },
    };
    if (phase == 0) {
      // T2 — نظيرُ 0130: المرضى المُشار إليهم من صفوفٍ يسلّمها التمهيد + المسجَّلون حديثاً.
      final ids = <String>{};
      final names = <String>{};
      void ref(SrvRow r) {
        for (final k in const ['patient_id']) {
          final v = '${r.payload[k] ?? ''}'.trim();
          if (v.isNotEmpty) ids.add(v);
        }
        for (final k in const ['patient_name', 'name']) {
          final v = '${r.payload[k] ?? ''}'.trim();
          if (v.isNotEmpty) names.add(v);
        }
      }

      for (final ent in const [
        'records',
        'prosthetics',
        'appointments',
        'debts',
      ]) {
        (live[ent] ?? const <String, SrvRow>{}).forEach((id, r) {
          final d = dateOf(r);
          final from = ent == 'appointments' ? apptSince : since;
          final inWin = ent == 'debts'
              ? (debtIsOpen(r.payload) || d.compareTo(since) >= 0)
              : d.compareTo(from) >= 0;
          if (inWin || d.isEmpty) ref(r);
        });
      }
      final cutoff = DateTime.now().subtract(const Duration(days: 30));
      (live['patients'] ?? const <String, SrvRow>{}).forEach((id, r) {
        final nm = '${r.payload['name'] ?? ''}'.trim();
        if (r.updatedAt.isAfter(cutoff) ||
            ids.contains(id) ||
            (nm.isNotEmpty && names.contains(nm))) {
          add('patients', id, r, '', id);
        }
      });
    } else if (phase <= 2) {
      final ent = _bwPhases[phase];
      (live[ent] ?? const {}).forEach((id, r) => add(ent, id, r, '', id));
    } else if (phase <= 8) {
      final ent = _bwPhases[phase];
      final from = phase == 6 ? apptSince : since;
      (live[ent] ?? const {}).forEach((id, r) {
        if (hasDate(r) && dateOf(r).compareTo(from) >= 0) {
          add(ent, id, r, dateOf(r), id);
        }
      });
    } else {
      final open = <String, SrvRow>{
        for (final e in (live['debts'] ?? const <String, SrvRow>{}).entries)
          if (debtIsOpen(e.value.payload)) e.key: e.value,
      };
      bool older(SrvRow r) => !hasDate(r) || dateOf(r).compareTo(since) < 0;
      if (phase == 9) {
        open.forEach((id, r) {
          if (older(r)) add('debts', id, r, '', id);
        });
      } else if (phase == 10) {
        (live['records'] ?? const <String, SrvRow>{}).forEach((id, r) {
          final d = '${r.payload['debtId'] ?? ''}';
          if (open.containsKey(d) && older(r)) add('records', id, r, d, id);
        });
      } else {
        final pids = {
          for (final r in open.values)
            if (r.payload['prostheticId'] != null)
              '${r.payload['prostheticId']}',
        };
        (live['prosthetics'] ?? const <String, SrvRow>{}).forEach((id, r) {
          if (pids.contains(id) && older(r)) add('prosthetics', id, r, '', id);
        });
      }
    }
    out.sort((a, b) {
      final c = a.ka.compareTo(b.ka);
      return c != 0 ? c : a.kb.compareTo(b.kb);
    });
    return out;
  }

  // ── R2 — نظيرُ لقطات المال على الخادم (عقد BRIEF_R حرفياً) ───────────

  /// يحاكي خادماً بلا الدوال الثلاث: النداءاتُ تعيد null.
  bool snapshotsMissing = false;

  /// عدّاداتُ النداءات (شاهدُ «لا جلبَ خاماً»).
  int fpCalls = 0, getSnapshotCalls = 0, upsertCalls = 0;

  /// (clinic_key, month) → لقطةٌ مخزَّنةٌ + بصمتُها.
  final Map<String, ({ServerSnapshotRow row, String fp})> snapshotStore = {};

  /// يحاكي عضواً غيرَ مالك: upsert يعيد false، وget لا يعيد '*'.
  bool snapshotsCallerIsMember = false;

  static String _md5(String s) => md5.convert(utf8.encode(s)).toString();

  ({String fp, int liveCount, int maxTxid}) monthFingerprint(String month) {
    final r = <SrvRow>[];
    for (final e in const ['records', 'prosthetics', 'expenses']) {
      (rows[e] ?? const <String, SrvRow>{}).forEach((id, row) {
        final d = '${row.payload['date'] ?? ''}';
        final inc = '${row.payload['incomeDate'] ?? ''}';
        final dm = d.length >= 7 ? d.substring(0, 7) : d;
        final im = inc.length >= 7 ? inc.substring(0, 7) : inc;
        if (dm == month || (e == 'records' && im == month)) r.add(row);
      });
    }
    final debtIds = <String>{
      for (final x in r)
        if (x.payload['debtId'] != null) '${x.payload['debtId']}',
    };
    final ds = <MapEntry<String, SrvRow>>[];
    final dm = rows['debts'] ?? const <String, SrvRow>{};
    for (final id in debtIds) {
      final row = dm[id];
      if (row != null) ds.add(MapEntry(id, row));
    }
    ds.sort((a, b) => a.key.compareTo(b.key));
    var maxR = 0;
    for (final x in r) {
      if (x.txid > maxR) maxR = x.txid;
    }
    var maxAll = maxR;
    for (final d in ds) {
      if (d.value.txid > maxAll) maxAll = d.value.txid;
    }
    final dpart = _md5(
      ds
          .map(
            (d) =>
                '${d.key}:${d.value.payload['type'] ?? ''}:${d.value.deleted}',
          )
          .join(','),
    );
    final rSorted =
        [
          for (final e in const ['records', 'prosthetics', 'expenses'])
            for (final en in (rows[e] ?? const <String, SrvRow>{}).entries)
              if (r.contains(en.value)) (e, en.key, en.value),
        ]..sort((a, b) {
          final c = a.$1.compareTo(b.$1);
          return c != 0 ? c : a.$2.compareTo(b.$2);
        });
    final rHash = _md5(
      rSorted
          .map((x) => '${x.$1}:${x.$2}:${x.$3.txid}:${x.$3.deleted}')
          .join(','),
    );
    final fp = '$rHash:$dpart';
    var live = 0;
    for (final e in const ['records', 'prosthetics', 'expenses']) {
      (rows[e] ?? const <String, SrvRow>{}).forEach((id, row) {
        final d = '${row.payload['date'] ?? ''}';
        if (!row.deleted && d.length >= 7 && d.substring(0, 7) == month) {
          live++;
        }
      });
    }
    return (fp: fp, liveCount: live, maxTxid: maxAll);
  }

  /// S1 — أكبرُ قائمةِ أشهرٍ رآها استدعاءُ بصمات (الخادمُ الحقيقيُّ يرفض >36).
  int maxSnapshotMonthsPerCall = 0;

  @override
  Future<List<ServerMonthFp>?> moneyMonthFingerprints(
    List<String> months,
  ) async {
    await _delay();
    fpCalls++;
    if (months.length > 36) throw StateError('22023: too many months');
    if (months.length > maxSnapshotMonthsPerCall) {
      maxSnapshotMonthsPerCall = months.length;
    }
    if (snapshotsMissing) return null;
    return [
      for (final m in months)
        () {
          final f = monthFingerprint(m);
          return ServerMonthFp(
            month: m,
            fp: f.fp,
            liveCount: f.liveCount,
            maxTxid: f.maxTxid,
          );
        }(),
    ];
  }

  @override
  Future<List<ServerSnapshotRow>?> getMoneySnapshots(
    List<String> months,
  ) async {
    await _delay();
    getSnapshotCalls++;
    if (months.length > 36) throw StateError('22023: too many months');
    if (snapshotsMissing) return null;
    final cur = {for (final m in months) m: monthFingerprint(m).fp};
    return [
      for (final e in snapshotStore.values)
        if (cur[e.row.month] == e.fp &&
            !(snapshotsCallerIsMember && e.row.clinicKey == '*'))
          e.row,
    ];
  }

  // ── T4 — compute_money_month (نظيرٌ مستقلٌّ: fake_money_compute.dart) ──

  /// يحاكي خادماً بلا الدالة (0132 غيرُ مطبَّقة): النداءُ يعيد null.
  bool computeMissing = false;

  /// شاهدٌ سلبي: قواعدُ تُكسر عمداً في حساب الخادم (انظر fake_money_compute).
  Set<String> computeDeviations = {};

  /// عدّادُ نداءات compute_money_month.
  int computeCalls = 0;

  /// عضوٌ: أسماءُ العيادات المسموحة (null = مالك).
  List<String>? computeMemberClinics;

  @override
  Future<List<ServerSnapshotRow>?> computeMoneyMonth(
    String month,
    num doctorPct,
  ) async {
    await _delay();
    computeCalls++;
    if (computeMissing) return null;
    return fakeComputeMoneyMonth(
      rows: rows,
      month: month,
      doctorPct: doctorPct,
      deviations: computeDeviations,
      memberClinics: computeMemberClinics,
    );
  }

  @override
  Future<bool?> upsertMoneySnapshots({
    required String expectedFp,
    required String month,
    required List<ServerSnapshotRow> rows,
  }) async {
    await _delay();
    upsertCalls++;
    if (snapshotsMissing) return null;
    if (snapshotsCallerIsMember) return false;
    if (monthFingerprint(month).fp != expectedFp) return false;
    for (final r in rows) {
      // نسخةٌ مُعمّاة عبر JSON كما يفعل jsonb.
      final copy = ServerSnapshotRow(
        clinicKey: r.clinicKey,
        month: month,
        calcVersion: r.calcVersion,
        fields: (jsonDecode(jsonEncode(r.fields)) as Map)
            .cast<String, Object?>(),
        usesFallback: r.usesFallback,
        doctorPct: r.doctorPct,
      );
      snapshotStore['${r.clinicKey}|$month'] = (row: copy, fp: expectedFp);
    }
    return true;
  }

  final List<String> bootIncomeCalls = [];

  @override
  Future<List<PullRow>> fetchAnalysisIncomeMonth(
    String month, {
    String? afterId,
    int limit = 200,
  }) async {
    bootIncomeCalls.add(month);
    final found = (rows['records'] ?? const <String,SrvRow>{}).entries.where((e) {
      final p=e.value.payload;
      final flag=p['isAnalysis'];
      return (flag==true || flag==1 || flag=='1' || flag=='true') &&
          '${p['incomeDate'] ?? ''}'.startsWith(month) &&
          !'${p['date'] ?? ''}'.startsWith(month) &&
          (afterId==null || e.key.compareTo(afterId)>0);
    }).toList()..sort((a,b)=>a.key.compareTo(b.key));
    return [
      for(final e in found.take(limit.clamp(1,200).toInt()))
        PullRow(entity:'records',id:e.key,payload:e.value.payload,
          clinicId:e.value.clinicId,hlc:e.value.hlc,deleted:e.value.deleted,
          origin:e.value.origin,serverSeq:e.value.serverSeq,txid:e.value.txid),
    ];
  }

  @override
  Future<BootstrapWindowPage> bootstrapWindow({
    required String since,
    BootstrapCursor? after,
    int? highWater,
    int limit = 1000,
    String? apptSince,
  }) async {
    await _delay();
    bootstrapCalls.add((since: since, after: after, highWater: highWater));
    if (bootstrapMissing) {
      throw const BootstrapWindowUnavailable('fake: function missing');
    }
    if (membershipRevoked) throw const MembershipRevokedException();
    if (failBootstrap > 0) {
      failBootstrap--;
      _fail('bootstrap');
    }
    final lim = limit < 1 ? 1 : (limit > 2000 ? 2000 : limit);
    final phase = after?.phase ?? 0;
    final list = _bwPhase(phase, since, apptSince ?? since);
    final ka = after?.a ?? '';
    final kb = after?.b ?? '';
    final rest = [
      for (final e in list)
        if (after == null ||
            (after.a == null && after.b == null) ||
            e.ka.compareTo(ka) > 0 ||
            (e.ka == ka && e.kb.compareTo(kb) > 0))
          e,
    ];
    final page = rest.take(lim).toList();
    final more = rest.length > lim;
    final BootstrapCursor? next = more
        ? BootstrapCursor(phase: phase, a: page.last.ka, b: page.last.kb)
        : (phase < 11 ? BootstrapCursor(phase: phase + 1) : null);
    int? mt;
    int? ms;
    for (final byId in rows.values) {
      for (final r in byId.values) {
        if (mt == null || r.txid > mt || (r.txid == mt && r.serverSeq > ms!)) {
          mt = r.txid;
          ms = r.serverSeq;
        }
      }
    }
    return BootstrapWindowPage(
      rows: [
        for (final e in page)
          PullRow(
            entity: e.entity,
            id: e.id,
            payload: e.r.payload,
            clinicId: e.r.clinicId,
            hlc: e.r.hlc,
            deleted: e.r.deleted,
            origin: e.r.origin,
            serverSeq: e.r.serverSeq,
            txid: e.r.txid,
          ),
      ],
      next: next,
      highWater: highWater ?? ((mt != null && mt > _txid ? mt : _txid) + 1),
      maxTxid: highWater == null ? mt : null,
      maxServerSeq: highWater == null ? ms : null,
      maxFileSeq: phase == 0 && after?.a == null && after?.b == null
          ? _maxFileSeq()
          : null,
    );
  }

  /// نظيرُ `max_file_seq` في 0130: أولُ مجموعةِ أرقام في file_code لأيِّ مريضٍ (حتى المحذوف).
  int? _maxFileSeq() {
    int? best;
    for (final r in (rows['patients'] ?? const <String, SrvRow>{}).values) {
      final m = RegExp(
        r'[0-9]{1,9}',
      ).firstMatch('${r.payload['file_code'] ?? ''}');
      final v = m == null ? null : int.tryParse(m.group(0)!);
      if (v != null && (best == null || v > best)) best = v;
    }
    return best;
  }

  Future<void> _delay() async {
    if (latency > Duration.zero) await Future<void>.delayed(latency);
  }

  Never _fail(String what) {
    if (nextFailureIsAuth) {
      nextFailureIsAuth = false;
      authFailures++;
      throw FakeAuthException('fake server: 401 unauthorized ($what)');
    }
    throw Exception('fake server: injected $what failure');
  }

  /// يقصّ ختماً تتجاوز أجزاؤه الزمنية الحاضرَ بأكثر من حدّ الانحراف إلى
  /// «الآن»، مبقياً العدّاد والجهاز. مرآةٌ لـ`apply_changes` بعد م84.
  String? _clampFutureHlc(String? hlc) {
    if (hlc == null || hlc.isEmpty) return hlc;
    final parts = hlc.split(':');
    final ms = int.tryParse(parts.isNotEmpty ? parts[0] : '');
    if (ms == null) return hlc;
    final now = DateTime.now().millisecondsSinceEpoch;
    // الكشف بحدّ الانحراف، والقصّ إلى **الآن** لا إلى السقف: القصّ إلى
    // (الآن+الحدّ) يترك الختم في المستقبل يوماً كاملاً فيظلّ يحجب التعديلات.
    if (ms <= now + kMaxClockDriftMs) return hlc;
    final counter = parts.length > 1 ? parts[1] : '0';
    final device = parts.length > 2 ? parts[2] : '';
    return '$now:$counter:$device';
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    await _delay();
    if (failPushes > 0) {
      failPushes--;
      _fail('push');
    }
    final acks = <ApplyAck>[];
    for (final op in ops) {
      final rejId = '${op.row['id']}';
      final rej = rejectOps[rejId];
      if (rej != null) {
        acks.add(ApplyAck(opId: op.opId, id: rejId, rejected: rej));
        continue;
      }
      final byId = rows.putIfAbsent(op.entity, () => {});
      final id = '${op.row['id']}';
      final existing = byId[id];
      // م84 — قصّ الختم المستقبلي البعيد عند الاستقبال (مرآة `apply_changes`).
      //
      //  جهازٌ بساعة خاطئة يدفع ختماً في سنة 2100، فيَحجب حارسُ LWW **كل**
      //  تعديلٍ سليمٍ لاحق (ختمه أصغر) بصمت: الخادم يبقى على القيمة المسمومة،
      //  والعميل يمسح علم الاتساخ فيظنّ نفسه متزامناً — تباعُدٌ دائم حتى تبلغ
      //  ساعة الحائط ذلك الزمن. (رُصد بالتشغيل.) القصّ إلى الحاضر يمنع
      //  التلوّث من المصدر بلا فقد بيانات — فالصف يَلحق بالحاضر لا بالمستقبل.
      final opHlc = _clampFutureHlc(op.row['_hlc'] as String?);

      if (appliedOps.contains(op.opId)) {
        // Idempotent retry: already applied — ack with the current seq.
        // م215 — ومطابقةً لعقد `apply_changes` الحقيقي: العمليةُ المتخطّاة
        // تُقَرّ بـ`applied:false` ومعها ساعةُ الصفِّ القائمة، فيميّز
        // العميلُ «تخطٍّ لأن قيمتَنا وصلت سابقاً» (نجاح) من «لم تُطبَّق
        // لأن الخادمَ أحدثُ منا» (فقدٌ لو مُسح `_dirty`).
        acks.add(
          ApplyAck(
            opId: op.opId,
            id: id,
            serverSeq: existing?.serverSeq,
            applied: false,
            appliedHlc: existing?.hlc,
          ),
        );
        continue;
      }
      appliedOps.add(op.opId);

      // Server-side HLC LWW: apply only when strictly newer than stored.
      var didApply = false;
      if (existing == null || isNewer(opHlc, existing.hlc)) {
        didApply = true;
        _seq++;
        _txid++;
        // الختم المقصوص يُكتب في الحمولة أيضاً كي يقرأه العميل متّسقاً.
        final storedPayload = Map<String, Object?>.from(op.row);
        if (opHlc != null) storedPayload['_hlc'] = opHlc;
        byId[id] = SrvRow(
          payload: storedPayload,
          hlc: opHlc,
          deleted:
              op.action == 'delete' ||
              op.row['_deleted'] == 1 ||
              op.row['_deleted'] == true,
          origin: op.row['_origin'] as String?,
          clinicId: op.row['clinic_id'],
          serverSeq: _seq,
          txid: _txid,
        );
      }
      // م215 — الإقرارُ يحمل الحقيقةَ: `applied` يقول أطُبّقت كتابتُنا أم
      // غلبَتها ساعةُ الخادم، و`appliedHlc` ساعةُ الصفِّ القائمة بعدها.
      // كان الإقرارُ صامتاً عن ذلك (والتعليقُ القديم يصرّح بأن العميلَ
      // يمسح علمَ الاتساخ ويتقارب بالسحب — وهو ما لا يحدث: الصفُّ لا
      // يُعاد بثُّه، فالتباعدُ دائم. تدقيقُ م214).
      acks.add(
        ApplyAck(
          opId: op.opId,
          id: id,
          serverSeq: byId[id]!.serverSeq,
          applied: didApply,
          appliedHlc: byId[id]!.hlc,
        ),
      );
    }
    return acks;
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    await _delay();
    if (membershipRevoked) throw const MembershipRevokedException();
    if (failPulls > 0) {
      failPulls--;
      _fail('pull');
    }
    // Commit-safe watermark: everything committed so far is safe.
    final safe = upto ?? (_txid + 1);

    final all = <({String entity, String id, SrvRow row})>[];
    rows.forEach((entity, byId) {
      byId.forEach((id, row) {
        all.add((entity: entity, id: id, row: row));
      });
    });
    all.sort((a, b) {
      final t = a.row.txid.compareTo(b.row.txid);
      return t != 0 ? t : a.row.serverSeq.compareTo(b.row.serverSeq);
    });

    final out = <PullRow>[];
    for (final e in all) {
      final r = e.row;
      if (r.txid < lower || r.txid >= safe) continue;
      // keyset: strictly after (pageTxid, pageSeq)
      if (pageTxid != null &&
          (r.txid < pageTxid ||
              (r.txid == pageTxid && r.serverSeq <= pageSeq))) {
        continue;
      }
      out.add(
        PullRow(
          entity: e.entity,
          id: e.id,
          payload: r.payload,
          clinicId: r.clinicId,
          hlc: r.hlc,
          deleted: r.deleted,
          origin: r.origin,
          serverSeq: r.serverSeq,
          txid: r.txid,
        ),
      );
      if (out.length >= limit) break;
    }
    // م80 — تشويهات الواقع، مطفأة افتراضياً.
    var page = out;
    if (duplicateRows && page.isNotEmpty) {
      page = [
        for (final r in page) ...[r, r],
      ];
    }
    if (shuffleRows && page.length > 1) {
      page = page.reversed.toList();
    }
    return PullPage(rows: page, safe: safe);
  }

  /// م472/P0/P2 — جلبُ شهرٍ للجلب عند الطلب (نظيرُ `fetch_entity_month`
  /// الخادمية: نفسُ الدلالة — كيانٌ وشهرٌ `YYYY-MM` بحدٍّ أقصى).
  @override
  Future<List<PullRow>> fetchEntityMonth(
    String entity,
    String month, {
    int limit = 5000,
  }) async {
    await _delay();
    final out = <PullRow>[];
    rows.forEach((ent, byId) {
      if (ent != entity) return;
      byId.forEach((id, r) {
        if (r.deleted) return;
        if (!'${r.payload['date'] ?? ''}'.startsWith(month)) return;
        out.add(
          PullRow(
            entity: ent,
            id: id,
            payload: r.payload,
            clinicId: r.clinicId,
            hlc: r.hlc,
            deleted: r.deleted,
            origin: r.origin,
            serverSeq: r.serverSeq,
            txid: r.txid,
          ),
        );
      });
    });
    out.sort((a, b) {
      final t = a.txid.compareTo(b.txid);
      return t != 0 ? t : a.serverSeq.compareTo(b.serverSeq);
    });
    if (out.length > limit) return out.sublist(0, limit);
    return out;
  }

  /// م474 — نظيرُ `pull_tail`: الأحدثُ إدخالاً أوّلاً، والشواهدُ مشمولةٌ
  /// (كالخادمِ الحقيقي: الحذفُ الحديثُ يُطبَّق ولا يُحيي ميتاً).
  @override
  Future<List<PullRow>> pullTail({int count = 1500}) async {
    await _delay();
    final all = <PullRow>[];
    rows.forEach((ent, byId) {
      byId.forEach((id, r) {
        all.add(
          PullRow(
            entity: ent,
            id: id,
            payload: r.payload,
            clinicId: r.clinicId,
            hlc: r.hlc,
            deleted: r.deleted,
            origin: r.origin,
            serverSeq: r.serverSeq,
            txid: r.txid,
          ),
        );
      });
    });
    all.sort((a, b) {
      final t = b.txid.compareTo(a.txid);
      return t != 0 ? t : b.serverSeq.compareTo(a.serverSeq);
    });
    final n = count < 1 ? 1 : (count > 2000 ? 2000 : count);
    if (all.length > n) return all.sublist(0, n);
    return all;
  }

  /// م474 — نظيرُ `search_patients_by_name`: `patients` الحيّةُ التي
  /// يحوي اسمُها الاستعلامَ (غيرُ حسّاسٍ لحالةِ الأحرفِ اللاتينية).
  @override
  Future<List<PullRow>> searchPatientsByName(String query) async {
    await _delay();
    final needle = query.trim();
    if (needle.isEmpty) return const [];
    final byId = rows['patients'] ?? const {};
    final out = <PullRow>[];
    byId.forEach((id, r) {
      if (r.deleted) return;
      if (!'${r.payload['name'] ?? ''}'.toLowerCase().contains(
        needle.toLowerCase(),
      )) {
        return;
      }
      out.add(
        PullRow(
          entity: 'patients',
          id: id,
          payload: r.payload,
          clinicId: r.clinicId,
          hlc: r.hlc,
          deleted: r.deleted,
          origin: r.origin,
          serverSeq: r.serverSeq,
          txid: r.txid,
        ),
      );
    });
    out.sort((a, b) => b.txid.compareTo(a.txid));
    if (out.length > 50) return out.sublist(0, 50);
    return out;
  }

  /// م475/ه-2 — نظيرُ `search_patients_paged` بدلالته حرفياً: الاسمُ احتواءٌ
  /// بلا حساسيةِ حالة، والهاتفُ بالتطبيع، ورقمُ الملفِّ بالبادئة، keyset على id.
  @override
  Future<List<PullRow>> searchPatientsPaged({
    required String kind,
    required String query,
    String? afterId,
    int limit = 25,
  }) async {
    await _delay();
    final q = query.trim();
    if (q.isEmpty) return const [];
    final lim = limit < 1 ? 1 : (limit > 50 ? 50 : limit);
    final byId = rows['patients'] ?? const <String, SrvRow>{};
    final ids = byId.keys.toList()..sort();
    final out = <PullRow>[];
    final qDigits = normPhone(q);
    for (final id in ids) {
      if (afterId != null && id.compareTo(afterId) <= 0) continue;
      final r = byId[id]!;
      if (r.deleted) continue;
      bool hit;
      switch (kind) {
        case 'phone':
          hit =
              qDigits.isNotEmpty &&
              normPhone('${r.payload['phone'] ?? ''}') == qDigits;
        case 'file':
          hit = '${r.payload['file_code'] ?? ''}'.toUpperCase().startsWith(
            q.toUpperCase(),
          );
        default:
          hit = '${r.payload['name'] ?? ''}'.toLowerCase().contains(
            q.toLowerCase(),
          );
      }
      if (!hit) continue;
      out.add(
        PullRow(
          entity: 'patients',
          id: id,
          payload: r.payload,
          clinicId: r.clinicId,
          hlc: r.hlc,
          deleted: r.deleted,
          origin: r.origin,
          serverSeq: r.serverSeq,
          txid: r.txid,
        ),
      );
      if (out.length >= lim) break;
    }
    return out;
  }

  /// البحث الموحّد — نموذجُ ترتيب `search_patients_v2` المحلي (0133):
  /// نفسُ التطبيع (`normalizeSearchName`/`normalizeSearchPhone` توأما
  /// norm_name/norm_phone)، ونفسُ الدلاء 0..3، ونفسُ الترتيب (bucket, sort_key,
  /// id) بمقارنةٍ ثنائية (= collate "C")، ونفسُ الـkeyset والسقف 1..50، والدلو 3
  /// مستبعَدٌ منه ما سبق ومسقوفٌ بـ200 (تشابهٌ تنازلياً ثم المعرّف).
  /// ⚠️ التشابه تقريبٌ لـ pg_trgm (`trigramSimilarity`)، وليس مرجعاً لإثبات
  /// تطابق SQL أو صلاحيات المستأجر/العيادات في الخادم الحقيقي.
  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) => _searchPatientsV2Base(query: query, after: after, limit: limit);

  @override
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
    required PatientSearchCancellation cancellation,
  }) async {
    if (cancellation.isCancelled || !_validSearchRequest(after, limit)) {
      return const PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'fake server: cancelled or invalid search request',
      );
    }
    const cancelled = PatientSearchResult.failed(
      PatientSearchFailure.unreachable,
      detail: 'fake server: search cancelled',
    );
    try {
      // Dispatch virtually so existing subclasses overriding only the legacy
      // method retain their rows/gates. The base legacy method never calls back
      // into this wrapper, so subclasses can also safely call super.
      final result = await Future.any<PatientSearchResult>([
        searchPatientsV2(query: query, after: after, limit: limit),
        cancellation.whenCancelled.then((_) => cancelled),
      ]);
      // A legacy implementation need not support abort and can win the Future
      // race after cancellation. Keep this guard and observe late source errors.
      return cancellation.isCancelled ? cancelled : result;
    } catch (_) {
      if (cancellation.isCancelled) return cancelled;
      return const PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'fake server: legacy search failed',
      );
    }
  }

  static bool _validSearchRequest(PatientSearchCursor? after, int limit) =>
      limit >= 1 &&
      limit <= 50 &&
      (after == null ||
          (after.bucket >= 0 &&
              after.bucket <= 3 &&
              after.id.trim().isNotEmpty));

  Future<PatientSearchResult> _searchPatientsV2Base({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    if (!_validSearchRequest(after, limit)) {
      return const PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'fake server: invalid search request',
      );
    }
    searchCalls++;
    await _delay();
    if (failSearches > 0) {
      failSearches--;
      return const PatientSearchResult.failed(
        PatientSearchFailure.unreachable,
        detail: 'fake server: injected search failure',
      );
    }
    final lim = limit < 1 ? 1 : (limit > 50 ? 50 : limit);
    if (sqlTrim(query).runes.length < kMinServerQueryLength) {
      return const PatientSearchResult.ok([]);
    }
    final nq = normalizeSearchName(query);
    final dq = normalizeSearchPhone(query);
    final cq = normalizeSearchFileCode(query);
    final isPhone = isPhoneLikeQuery(query);
    final byId = rows['patients'] ?? const <String, SrvRow>{};
    final ranked = <PatientSearchRow>[];
    final fuzzy = <({double sim, PatientSearchRow row})>[];
    byId.forEach((id, r) {
      if (r.deleted) return;
      final name = '${r.payload['name'] ?? ''}';
      final fileCode = '${r.payload['file_code'] ?? ''}';
      final nn = normalizeSearchName(name);
      final np = normalizeSearchPhone('${r.payload['phone'] ?? ''}');
      final fc = normalizeSearchFileCode(fileCode);
      PatientSearchRow mk(int bucket, [String? sortKey]) => PatientSearchRow(
        id: id,
        name: name,
        fileCode: fileCode,
        clinicId: '${r.clinicId ?? ''}',
        bucket: bucket,
        sortKey: sortKey ?? nn,
      );
      final tokenHit = matchesReorderedSearchTokens(nn, nq);
      final nameHit = nq.isNotEmpty && (nn.contains(nq) || tokenHit);
      final phoneHit = isPhone && np.contains(dq);
      final fileHit = cq.isNotEmpty && fc.startsWith(cq);
      if (nameHit || phoneHit || fileHit) {
        final int bucket;
        if ((nq.isNotEmpty && nn == nq) ||
            (isPhone && np == dq) ||
            (cq.isNotEmpty && fc == cq)) {
          bucket = 0;
        } else if ((nq.isNotEmpty &&
                (nn.startsWith(nq) || ' $nn'.contains(' $nq'))) ||
            fileHit) {
          bucket = 1;
        } else {
          bucket = 2;
        }
        final key = switch (bucket) {
          1 => '${nn.startsWith(nq) || fileHit ? '0' : '1'}:$nn',
          2 => '${tokenHit ? '0' : '1'}:$nn',
          _ => nn,
        };
        ranked.add(mk(bucket, key));
      } else if (nq.runes.length >= 3) {
        final sim = trigramSimilarity(nn, nq);
        if (sim >= 0.3) {
          final inv = (1000000 - (sim * 1000000).round().clamp(0, 1000000))
              .toString()
              .padLeft(7, '0');
          fuzzy.add((sim: sim, row: mk(3, '$inv:$nn')));
        }
      }
    });
    fuzzy.sort((a, b) {
      final s = b.sim.compareTo(a.sim);
      if (s != 0) return s;
      final k = _searchTextCompare(a.row.sortKey, b.row.sortKey);
      return k != 0 ? k : _searchTextCompare(a.row.id, b.row.id);
    });
    final all = <PatientSearchRow>[...ranked, for (final f in fuzzy) f.row];
    int cmp(PatientSearchRow a, int bBucket, String bKey, String bId) {
      final c = a.bucket.compareTo(bBucket);
      if (c != 0) return c;
      final k = _searchTextCompare(a.sortKey, bKey);
      if (k != 0) return k;
      return _searchTextCompare(a.id, bId);
    }

    all.sort((a, b) => cmp(a, b.bucket, b.sortKey, b.id));
    final out = <PatientSearchRow>[];
    for (final r in all) {
      if (after != null && cmp(r, after.bucket, after.sortKey, after.id) <= 0) {
        continue;
      }
      out.add(r);
      if (out.length >= lim) break;
    }
    return PatientSearchResult.ok(out);
  }

  // PostgreSQL UTF8 COLLATE "C" compares bytes, not UTF16 code units. Use only
  // in this fake search's ordering/keyset; never reorder opaque server pages.
  static int _searchTextCompare(String a, String b) {
    final aa = utf8.encode(a);
    final bb = utf8.encode(b);
    final length = aa.length < bb.length ? aa.length : bb.length;
    for (var i = 0; i < length; i++) {
      final difference = aa[i].compareTo(bb[i]);
      if (difference != 0) return difference;
    }
    return aa.length.compareTo(bb.length);
  }

  /// م475 — نظيرُ `list_active_patients` بدلالته حرفياً: المريضُ نشطٌ إن
  /// وُجد له سجلٌ/تركيبةٌ بتاريخ ≥ الآن − months (مفتاحُ الربط patient_id
  /// أو الاسم)، مرتّباً بـid مع keyset وسقف.
  @override
  Future<List<PullRow>> listActivePatients({
    int months = 6,
    String? afterId,
    int limit = 200,
  }) async {
    await _delay();
    final m = months < 1 ? 1 : (months > 36 ? 36 : months);
    final lim = limit < 1 ? 1 : (limit > 500 ? 500 : limit);
    final now = DateTime.now();
    final cutoff = DateTime(now.year, now.month - m, now.day);
    final cutStr =
        '${cutoff.year.toString().padLeft(4, '0')}-${cutoff.month.toString().padLeft(2, '0')}-${cutoff.day.toString().padLeft(2, '0')}';
    final keys = <String>{};
    final names = <String>{};
    for (final ent in const ['records', 'prosthetics']) {
      (rows[ent] ?? const <String, SrvRow>{}).forEach((_, r) {
        if (r.deleted) return;
        if ('${r.payload['date'] ?? ''}'.compareTo(cutStr) < 0) return;
        final k = '${r.payload['patient_id'] ?? ''}'.trim();
        final nm = '${r.payload['patient_name'] ?? ''}'.trim();
        if (k.isNotEmpty) keys.add(k);
        if (nm.isNotEmpty) names.add(nm);
      });
    }
    final byId = rows['patients'] ?? const <String, SrvRow>{};
    final ids = byId.keys.toList()..sort();
    final out = <PullRow>[];
    for (final id in ids) {
      if (afterId != null && id.compareTo(afterId) <= 0) continue;
      final r = byId[id]!;
      if (r.deleted) continue;
      final nm = '${r.payload['name'] ?? ''}'.trim();
      if (!keys.contains(id) && !names.contains(nm)) continue;
      out.add(
        PullRow(
          entity: 'patients',
          id: id,
          payload: r.payload,
          clinicId: r.clinicId,
          hlc: r.hlc,
          deleted: r.deleted,
          origin: r.origin,
          serverSeq: r.serverSeq,
          txid: r.txid,
        ),
      );
      if (out.length >= lim) break;
    }
    return out;
  }

  static const _historyEntities = {
    'patients',
    'records',
    'prosthetics',
    'debts',
    'appointments',
    'xrays',
    'queue_patients',
  };

  /// م474 — نظيرُ `fetch_patient_history`: كلُّ ما يرتبط بالمفتاحِ أو
  /// الاسمِ المطبَّعِ (والشواهدُ مشمولةٌ كالخادمِ الحقيقي).
  @override
  Future<List<PullRow>> fetchPatientHistory({String? key, String? name}) async {
    await _delay();
    final k = (key ?? '').trim();
    final nm = (name ?? '').trim();
    if (k.isEmpty && nm.isEmpty) return const [];
    final out = <PullRow>[];
    rows.forEach((ent, byId) {
      if (!_historyEntities.contains(ent)) return;
      byId.forEach((id, r) {
        var hit = false;
        if (ent == 'patients') {
          hit =
              (k.isNotEmpty && id == k) ||
              (nm.isNotEmpty && '${r.payload['name'] ?? ''}'.trim() == nm);
        } else {
          hit =
              (k.isNotEmpty &&
                  '${r.payload['patient_id'] ?? ''}'.trim() == k) ||
              (nm.isNotEmpty &&
                  '${r.payload['patient_name'] ?? ''}'.trim() == nm);
        }
        if (!hit) return;
        out.add(
          PullRow(
            entity: ent,
            id: id,
            payload: r.payload,
            clinicId: r.clinicId,
            hlc: r.hlc,
            deleted: r.deleted,
            origin: r.origin,
            serverSeq: r.serverSeq,
            txid: r.txid,
          ),
        );
      });
    });
    out.sort((a, b) => b.txid.compareTo(a.txid));
    if (out.length > 2000) return out.sublist(0, 2000);
    return out;
  }
}
