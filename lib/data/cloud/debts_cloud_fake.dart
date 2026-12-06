/// ف4/الديون — **التوأمُ المزيَّف** لـ`search_debts` (هجرة 0112) للاختبارات.
///
/// يحاكي الدالّةَ الخادميّةَ **بنفس القواعد** بنداً بنداً:
///  * صفوفُ `debts` غيرُ المحذوفة وحدَها (كلُّها لمالكٍ واحد هنا).
///  * الاسم: **احتواءٌ** على الاسمِ المطبَّع (`normAr` — توأمُ `norm_name`).
///  * التاريخ: `from ≤ left(date,10) ≤ to` شاملان.
///  * الحالة: الفعليّةُ (`effectiveDebtStatus`) و`open` = ليس مسدَّداً.
///  * العيادة: `clinic_id` وإلا `payload.clinic`.
///  * الترتيب: التاريخُ تنازلاً ثم المعرّفُ تصاعداً، والـkeyset بالزوج.
///  * الحدّ: يُقصّ إلى 1..50.
///  * رقمُ الملف: من صفِّ مريضٍ حيٍّ بالمعرّف (`patient_id`) فقط، لا بالاسم.
///
/// [failWith] يجعله يرمي (محاكاةُ تعذُّر الشبكة)، و[gate] يؤخّر الردَّ حتى
/// يُكمَل (لاختبار إسقاطِ الردود القديمة) — و[calls] عدّادُ النداءات.
library;

import 'dart:async';

import '../../core/utils/ar_normalize.dart' show normAr;
import '../sync/transport.dart' show PatientSearchCancellation;
import 'debts_cloud_transport.dart';

class FakeDebtsCloudSearch
    implements DebtsCloudSearchTransport, CancellableDebtsCloudSearchTransport {
  FakeDebtsCloudSearch({
    List<FakeServerDebt> debts = const [],
    List<Map<String, Object?>> patients = const [],
  }) : debts = [...debts],
       patients = [...patients];

  final List<FakeServerDebt> debts;

  /// حمولاتُ صفوفِ `patients` (`id` · `name` · `file_code` · `_deleted` اختياري).
  final List<Map<String, Object?>> patients;

  Object? failWith;
  Completer<void>? gate;
  int calls = 0;
  final List<DebtsCloudQuery> seen = [];

  @override
  Future<List<DebtCloudRow>> searchDebts(DebtsCloudQuery query) =>
      _search(query);

  @override
  Future<List<DebtCloudRow>> searchDebtsCancellable(
    DebtsCloudQuery query,
    PatientSearchCancellation cancellation,
  ) async {
    void checkActive() {
      if (cancellation.isCancelled) {
        throw StateError('Debt search cancelled');
      }
    }

    checkActive();
    // Dispatch through the legacy virtual method so existing fake subclasses
    // retain their behavior. The base legacy method uses a private implementation,
    // not this capability, so overrides may safely delegate to super.
    final rows = await Future.any<List<DebtCloudRow>>([
      searchDebts(query),
      cancellation.whenCancelled.then<List<DebtCloudRow>>((_) {
        throw StateError('Debt search cancelled');
      }),
    ]);
    checkActive();
    return rows;
  }

  Future<List<DebtCloudRow>> _search(DebtsCloudQuery query) async {
    calls++;
    seen.add(query);
    final g = gate;
    if (g != null) await g.future;
    final f = failWith;
    if (f != null) throw f;

    final limit = query.limit < 1 ? 1 : (query.limit > 50 ? 50 : query.limit);
    final nq = normAr((query.q ?? '').trim());
    final from = (query.from ?? '').trim();
    final to = (query.to ?? '').trim();
    final status = (query.status ?? '').trim();
    final clinic = (query.clinic ?? '').trim();

    final rows = <DebtCloudRow>[];
    for (final d in debts) {
      if (d.deleted) continue;
      final p = d.payload;
      final name = '${p['name'] ?? p['patient_name'] ?? ''}';
      if (nq.isNotEmpty && !normAr(name).contains(nq)) continue;
      final date = _date10(p['date']);
      if (from.isNotEmpty && (date.isEmpty || date.compareTo(from) < 0)) {
        continue;
      }
      if (to.isNotEmpty && (date.isEmpty || date.compareTo(to) > 0)) continue;
      final cl = (d.clinicId ?? '').trim().isNotEmpty
          ? d.clinicId!.trim()
          : '${p['clinic'] ?? ''}'.trim();
      if (clinic.isNotEmpty && cl != clinic) continue;
      final total = safeDebtNum(
        p['totalAmount'] ?? p['total_amount'] ?? p['total'],
      );
      final paid = safeDebtNum(p['paidAmount'] ?? p['paid_amount']);
      final remaining = p.containsKey('remaining')
          ? safeDebtNum(p['remaining'])
          : ((total - paid) > 0 ? total - paid : 0);
      final st = effectiveDebtStatus(
        status: p['status'],
        total: total,
        paid: paid,
        remaining: remaining,
      );
      if (status == kDebtStatusOpen) {
        if (st == 'paid') continue;
      } else if (status.isNotEmpty && st != status) {
        continue;
      }
      final pid = '${p['patient_id'] ?? ''}';
      rows.add(
        DebtCloudRow(
          id: d.id,
          patientName: name,
          patientId: pid,
          fileCode: _fileCode(pid),
          clinic: cl,
          date: date,
          total: total,
          paid: paid,
          remaining: remaining,
          status: st,
          type: '${p['type'] ?? ''}',
        ),
      );
    }
    rows.sort((a, b) {
      final c = b.date.compareTo(a.date);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
    final afterId = (query.afterId ?? '').trim();
    final afterDate = query.afterDate ?? '';
    final page = <DebtCloudRow>[];
    for (final r in rows) {
      if (afterId.isNotEmpty) {
        final c = r.date.compareTo(afterDate);
        final after = c < 0 || (c == 0 && r.id.compareTo(afterId) > 0);
        if (!after) continue;
      }
      page.add(r);
      if (page.length >= limit) break;
    }
    return page;
  }

  static String _date10(Object? v) {
    final s = '${v ?? ''}'.trim();
    return s.length > 10 ? s.substring(0, 10) : s;
  }

  String? _fileCode(String pid) {
    if (pid.isEmpty) return null;
    for (final p in patients) {
      if (p['_deleted'] != true && p['id'] == pid) {
        final fc = '${p['file_code'] ?? ''}'.trim();
        return fc.isEmpty ? null : fc;
      }
    }
    return null;
  }
}

/// صفُّ `sync_rows` لكيان `debts` في الخادم المزيَّف.
class FakeServerDebt {
  const FakeServerDebt({
    required this.id,
    required this.payload,
    this.clinicId,
    this.deleted = false,
  });

  final String id;
  final Map<String, Object?> payload;
  final String? clinicId;
  final bool deleted;
}
