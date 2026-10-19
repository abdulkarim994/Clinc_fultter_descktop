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

import '../../core/search/normalize.dart'
    show
        normalizeForCodePrefix,
        normalizeSearchName,
        normalizeSearchPhone;
import 'hlc.dart' show isNewer, kMaxClockDriftMs;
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
  });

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
        MonthFetchTransport,
        EntityRangeFetchTransport,
        TailFetchTransport,
        ColdPatientReadTransport,
        ActivePatientsTransport,
        PagedPatientSearchTransport,
        FileCodeSearchTransport,
        HotWindowTransport {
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
        acks.add(ApplyAck(
          opId: op.opId,
          id: id,
          serverSeq: existing?.serverSeq,
          applied: false,
          appliedHlc: existing?.hlc,
        ));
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
          deleted: op.action == 'delete' ||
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
      acks.add(ApplyAck(
        opId: op.opId,
        id: id,
        serverSeq: byId[id]!.serverSeq,
        applied: didApply,
        appliedHlc: byId[id]!.hlc,
      ));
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
      out.add(PullRow(
        entity: e.entity,
        id: e.id,
        payload: r.payload,
        clinicId: r.clinicId,
        hlc: r.hlc,
        deleted: r.deleted,
        origin: r.origin,
        serverSeq: r.serverSeq,
        txid: r.txid,
      ));
      if (out.length >= limit) break;
    }
    // م80 — تشويهات الواقع، مطفأة افتراضياً.
    var page = out;
    if (duplicateRows && page.isNotEmpty) {
      page = [for (final r in page) ...[r, r]];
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
        out.add(PullRow(
          entity: ent,
          id: id,
          payload: r.payload,
          clinicId: r.clinicId,
          hlc: r.hlc,
          deleted: r.deleted,
          origin: r.origin,
          serverSeq: r.serverSeq,
          txid: r.txid,
        ));
      });
    });
    out.sort((a, b) {
      final t = a.txid.compareTo(b.txid);
      return t != 0 ? t : a.serverSeq.compareTo(b.serverSeq);
    });
    if (out.length > limit) return out.sublist(0, limit);
    return out;
  }

  /// م493 — نظيرُ `fetch_entity_range` الخادمية: نطاقٌ `[from..to]` على
  /// `payload['date']` (نصّيّاً، الطرفان ضمناً)، وترقيمٌ keyset على
  /// `(date, id)`، والشواهدُ **مشمولةٌ** كالخادمِ حرفياً (الحذفُ يُطبَّقُ ولا
  /// يُحيي ميتاً)، والسقفُ 1..2000، ومساراتُ الكياناتِ البيضاءُ نفسُها.
  @override
  Future<List<PullRow>> fetchEntityRange(
    String entity, {
    required String from,
    required String to,
    String? afterDate,
    String? afterId,
    int limit = 1000,
  }) async {
    await _delay();
    const allowed = {
      'records',
      'prosthetics',
      'expenses',
      'debts',
      'appointments',
    };
    if (!allowed.contains(entity)) return const [];
    final byId = rows[entity];
    if (byId == null) return const [];
    final out = <PullRow>[];
    byId.forEach((id, r) {
      final d = '${r.payload['date'] ?? ''}';
      if (d.isEmpty || d.compareTo(from) < 0 || d.compareTo(to) > 0) return;
      if (afterDate != null &&
          (d.compareTo(afterDate) < 0 ||
              (d == afterDate && id.compareTo(afterId ?? '') <= 0))) {
        return;
      }
      out.add(PullRow(
        entity: entity,
        id: id,
        payload: r.payload,
        clinicId: r.clinicId,
        hlc: r.hlc,
        deleted: r.deleted,
        origin: r.origin,
        serverSeq: r.serverSeq,
        txid: r.txid,
      ));
    });
    out.sort((a, b) {
      final da = '${a.payload['date'] ?? ''}';
      final db = '${b.payload['date'] ?? ''}';
      final t = da.compareTo(db);
      return t != 0 ? t : a.id.compareTo(b.id);
    });
    final capped = limit < 1 ? 1 : (limit > 2000 ? 2000 : limit);
    if (out.length > capped) return out.sublist(0, capped);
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
        all.add(PullRow(
          entity: ent,
          id: id,
          payload: r.payload,
          clinicId: r.clinicId,
          hlc: r.hlc,
          deleted: r.deleted,
          origin: r.origin,
          serverSeq: r.serverSeq,
          txid: r.txid,
        ));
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
      if (!'${r.payload['name'] ?? ''}'
          .toLowerCase()
          .contains(needle.toLowerCase())) {
        return;
      }
      out.add(PullRow(
        entity: 'patients',
        id: id,
        payload: r.payload,
        clinicId: r.clinicId,
        hlc: r.hlc,
        deleted: r.deleted,
        origin: r.origin,
        serverSeq: r.serverSeq,
        txid: r.txid,
      ));
    });
    out.sort((a, b) => b.txid.compareTo(a.txid));
    if (out.length > 50) return out.sublist(0, 50);
    return out;
  }

  /// م495 — نظيرُ `search_patients_by_file_code` (هجرة 0097) بدلالتها
  /// حرفياً: مطابقةٌ **تامّة** بعد `upper(trim(...))` مع `nullif(…,'')`
  /// (فالفراغُ لا يطابق شيئاً)، صفوفُ `patients` غير محذوفة، سقفُ 50.
  ///
  /// كان الخادمُ المزيّفُ بلا هذه الدالّة، فرغم وجودها على الإنتاج يبقى
  /// مسارُ «الكودُ غيرُ المحلي» في الاختبارات عاطلاً — وهذه الحلقةُ أخطرُ
  /// ما فيه: الميزةُ تركب على قناةٍ لا يختبرها اختبار.
  @override
  Future<List<Map<String, Object?>>> searchPatientsByFileCode(
      String code) async {
    await _delay();
    final want = code.trim().toUpperCase();
    if (want.isEmpty) return const [];
    final byId = rows['patients'] ?? const <String, SrvRow>{};
    final ids = byId.keys.toList()..sort();
    final out = <Map<String, Object?>>[];
    for (final id in ids) {
      final r = byId[id]!;
      if (r.deleted) continue;
      final have = '${r.payload['file_code'] ?? ''}'.trim().toUpperCase();
      if (have.isEmpty || have != want) continue;
      out.add(<String, Object?>{
        'entity': 'patients',
        'id': id,
        'payload': r.payload,
        '_deleted': false,
      });
      if (out.length >= 50) break;
    }
    return out;
  }

  /// م492 — نظيرُ `search_patients_paged` بدلالة 0107 الموحّدة حرفياً:
  /// المسارات الثلاثة تُدمَج بغضّ النظر عن `kind` (يبقى للتوافق): بادئةُ
  /// الاسمِ المطبَّع، **أيُّ جزءٍ** من الهاتف المطبَّع (≥3 أرقام)، بادئةُ
  /// الكود المطبَّع — بهذا الترتيب الفعلي تظهر البطاقةُ الصحيحة أولاً.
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
    final qName = normalizeSearchName(q);
    final qDigits = normalizeSearchPhone(q);
    final qCode = normalizeForCodePrefix(q);
    for (final id in ids) {
      if (afterId != null && id.compareTo(afterId) <= 0) continue;
      final r = byId[id]!;
      if (r.deleted) continue;
      final hit = (q.length >= 2 &&
              qName.isNotEmpty &&
              normalizeSearchName('${r.payload['name'] ?? ''}')
                  .startsWith(qName)) ||
          (qDigits.length >= 3 &&
              normalizeSearchPhone('${r.payload['phone'] ?? ''}')
                  .contains(qDigits)) ||
          (q.length >= 2 &&
              normalizeForCodePrefix('${r.payload['file_code'] ?? ''}')
                  .startsWith(qCode));
      if (!hit) continue;
      out.add(PullRow(
        entity: 'patients',
        id: id,
        payload: r.payload,
        clinicId: r.clinicId,
        hlc: r.hlc,
        deleted: r.deleted,
        origin: r.origin,
        serverSeq: r.serverSeq,
        txid: r.txid,
      ));
      if (out.length >= lim) break;
    }
    return out;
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
      out.add(PullRow(
        entity: 'patients',
        id: id,
        payload: r.payload,
        clinicId: r.clinicId,
        hlc: r.hlc,
        deleted: r.deleted,
        origin: r.origin,
        serverSeq: r.serverSeq,
        txid: r.txid,
      ));
      if (out.length >= lim) break;
    }
    return out;
  }

  /// م481 — النافذةُ الساخنةُ في الذاكرةِ (مطابقٌ لعقدِ الخادمِ).
  @override
  Future<List<PullRow>> pullHotWindow({
    int months = 6,
    String? afterEntity,
    String? afterId,
    int limit = 500,
  }) async {
    await _delay();
    final m = months < 3 ? 3 : (months > 24 ? 24 : months);
    final lim = limit < 1 ? 1 : (limit > 1000 ? 1000 : limit);
    final now = DateTime.now();
    final cutoff = DateTime(now.year, now.month - m, now.day);
    final cutStr =
        '${cutoff.year.toString().padLeft(4, '0')}-${cutoff.month.toString().padLeft(2, '0')}-${cutoff.day.toString().padLeft(2, '0')}';
    final apptCutoff = now.subtract(const Duration(days: 30));
    final apptStr =
        '${apptCutoff.year.toString().padLeft(4, '0')}-${apptCutoff.month.toString().padLeft(2, '0')}-${apptCutoff.day.toString().padLeft(2, '0')}';

    final out = <PullRow>[];
    final seen = <String>{};

    void addRow(String entity, String id, SrvRow r) {
      final key = '$entity|$id';
      if (seen.contains(key)) return;
      seen.add(key);
      out.add(PullRow(
        entity: entity,
        id: id,
        payload: r.payload,
        clinicId: r.clinicId,
        hlc: r.hlc,
        deleted: r.deleted,
        origin: r.origin,
        serverSeq: r.serverSeq,
        txid: r.txid,
      ));
    }

    // 1. المرجعية كاملة
    for (final ent in const ['settings', 'doctors', 'clinics', 'templates', 'prices']) {
      (rows[ent] ?? const <String, SrvRow>{}).forEach((id, r) {
        if (!r.deleted) addRow(ent, id, r);
      });
    }

    // 2+3. المرضى النشطون + السجلات المؤرخة داخل النافذة
    final activeIds = <String>{};
    final activeNames = <String>{};
    for (final ent in const ['records', 'prosthetics']) {
      (rows[ent] ?? const <String, SrvRow>{}).forEach((id, r) {
        if (r.deleted) return;
        if ('${r.payload['date'] ?? ''}'.compareTo(cutStr) < 0) return;
        addRow(ent, id, r);
        final k = '${r.payload['patient_id'] ?? ''}'.trim();
        final nm = '${r.payload['patient_name'] ?? ''}'.trim();
        if (k.isNotEmpty) activeIds.add(k);
        if (nm.isNotEmpty) activeNames.add(nm);
      });
    }
    (rows['patients'] ?? const <String, SrvRow>{}).forEach((id, r) {
      if (r.deleted) return;
      final nm = '${r.payload['name'] ?? ''}'.trim();
      if (activeIds.contains(id) || activeNames.contains(nm)) {
        addRow('patients', id, r);
      }
    });
    for (final ent in const ['xrays', 'expenses']) {
      (rows[ent] ?? const <String, SrvRow>{}).forEach((id, r) {
        if (r.deleted) return;
        if ('${r.payload['date'] ?? ''}'.compareTo(cutStr) < 0) return;
        addRow(ent, id, r);
      });
    }

    // 4. المواعيد
    (rows['appointments'] ?? const <String, SrvRow>{}).forEach((id, r) {
      if (r.deleted) return;
      if ('${r.payload['date'] ?? ''}'.compareTo(apptStr) < 0) return;
      addRow('appointments', id, r);
    });

    // 5. الديون المفتوحة + آباؤها
    final debtPatientIds = <String>{};
    final debtRecordIds = <String>{};
    (rows['debts'] ?? const <String, SrvRow>{}).forEach((id, r) {
      if (r.deleted) return;
      if ('${r.payload['status'] ?? ''}' == 'paid') return;
      addRow('debts', id, r);
      final pid = '${r.payload['patient_id'] ?? ''}'.trim();
      final rid = '${r.payload['record_id'] ?? ''}'.trim();
      if (pid.isNotEmpty) debtPatientIds.add(pid);
      if (rid.isNotEmpty) debtRecordIds.add(rid);
    });
    for (final pid in debtPatientIds) {
      final r = (rows['patients'] ?? const <String, SrvRow>{})[pid];
      if (r != null && !r.deleted) addRow('patients', pid, r);
    }
    for (final rid in debtRecordIds) {
      for (final ent in const ['records', 'prosthetics']) {
        final r = (rows[ent] ?? const <String, SrvRow>{})[rid];
        if (r != null && !r.deleted) addRow(ent, rid, r);
      }
    }

    // ترتيب + keyset
    out.sort((a, b) {
      final c = a.entity.compareTo(b.entity);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
    final filtered = <PullRow>[];
    for (final r in out) {
      if (afterEntity != null && afterId != null) {
        final c = r.entity.compareTo(afterEntity);
        if (c < 0 || (c == 0 && r.id.compareTo(afterId) <= 0)) continue;
      }
      filtered.add(r);
      if (filtered.length >= lim) break;
    }
    return filtered;
  }

  /// م481 — العلامةُ المائيةُ: أكبرُ txid.
  @override
  Future<int> hotWindowWatermark() async {
    await _delay();
    var max = 0;
    for (final ent in rows.values) {
      for (final r in ent.values) {
        if (r.txid > max) max = r.txid;
      }
    }
    return max;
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
  Future<List<PullRow>> fetchPatientHistory(
      {String? key, String? name}) async {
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
          hit = (k.isNotEmpty && id == k) ||
              (nm.isNotEmpty && '${r.payload['name'] ?? ''}'.trim() == nm);
        } else {
          hit = (k.isNotEmpty && '${r.payload['patient_id'] ?? ''}'.trim() == k) ||
              (nm.isNotEmpty &&
                  '${r.payload['patient_name'] ?? ''}'.trim() == nm);
        }
        if (!hit) return;
        out.add(PullRow(
          entity: ent,
          id: id,
          payload: r.payload,
          clinicId: r.clinicId,
          hlc: r.hlc,
          deleted: r.deleted,
          origin: r.origin,
          serverSeq: r.serverSeq,
          txid: r.txid,
        ));
      });
    });
    out.sort((a, b) => b.txid.compareTo(a.txid));
    if (out.length > 2000) return out.sublist(0, 2000);
    return out;
  }
}
