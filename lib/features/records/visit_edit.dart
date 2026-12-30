import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import '../../core/utils/js_compat.dart' show jsTruthy;
import '../../data/repositories/repositories.dart' show Repositories;
import '../finance/installment_link.dart'
    show completeInstallments, matchingInstallment, samePayment;
import 'record_saver.dart' show SaveRecordResult;

typedef VisitEditRow = Map<String, Object?>;

/// Optimistic concurrency across the entire time the form is open, including
/// the confirmation dialog. Transport acknowledgements alone do not invalidate
/// an edit. Never store a second copy of a clinical report as a version token.
String _version(VisitEditRow row, VisitEditRow? debt) {
  Object? ordered(Object? v) {
    if (v is List) return v.map(ordered).toList();
    if (v is Map) {
      final keys = v.keys.cast<String>().toList()..sort();
      return {for (final key in keys) key: ordered(v[key])};
    }
    return v;
  }

  Object? payload(VisitEditRow? r) => r == null
      ? null
      : ordered({
          for (final e in r.entries)
            if (!const {
              '_dirty',
              'server_seq',
              '_origin',
              'txid',
              '_hlc',
              '_fmeta',
              '_mod',
              '_base',
              '_base_seq',
            }.contains(e.key))
              e.key: e.value,
        });
  return sha256
      .convert(utf8.encode(jsonEncode([payload(row), payload(debt)])))
      .toString();
}

class VisitEdit {
  VisitEdit(this.kind, VisitEditRow row, VisitEditRow? debt)
    : id = '${row['id'] ?? ''}',
      clinic = '${row['clinic'] ?? ''}',
      patientId = '${row['patient_id'] ?? ''}',
      debtId = '${debt?['id'] ?? ''}',
      version = _version(row, debt);

  final String kind, id, clinic, patientId, debtId, version;

  /// Run inside the replacement transaction before the first write.
  List<VisitEditRow> check(Repositories repos) {
    final row = (kind == 'p' ? repos.prosthetics : repos.records).getById(id);
    final debt = debtId.isEmpty ? null : repos.debts.getById(debtId);
    if (row == null ||
        jsTruthy(row['_deleted']) ||
        jsTruthy(row['isDebtPayment']) ||
        jsTruthy(row['isAnalysis']) ||
        _version(row, debt) != version) {
      throw ArgumentError(
        'تغيّرت الزيارة أو دفعاتها. أعد فتح السجل لمراجعة آخر تعديل.',
      );
    }
    if (jsTruthy(row['isDebt']) || row['payment'] == 'دين' || debt != null) {
      final key = kind == 'p' ? 'prostheticId' : 'recordId';
      final linked = repos.debts.getByJsonFieldIn(key, [id]);
      final raw = debt?['installments'];
      final payments = raw is List ? raw : const [];
      if (debt == null ||
          !completeInstallments(debt) ||
          !jsTruthy(row['isDebt']) ||
          (raw != null && raw is! List) ||
          linked.length != 1 ||
          linked.single['id'] != debtId ||
          debt['clinic'] != clinic ||
          payments.length > 1) {
        throw ArgumentError(
          'راجع ارتباط الدين ودفعاته من ملف المريض قبل التعديل.',
        );
      }
      // During a partially applied sync the payment row may precede the
      // debt revision or vice versa. Replacing the parent would cascade over
      // that row, so only a matching, single initial installment is safe.
      final paid = repos.records
          .getByDebtId(debtId)
          .where((r) => jsTruthy(r['isDebtPayment']))
          .toList();
      if (paid.length != payments.length ||
          (paid.isNotEmpty &&
              (paid.single['clinic'] != clinic ||
                  paid.single['date'] != row['date'] ||
                  matchingInstallment(
                        repos,
                        payments,
                        paid.single,
                        receipts: paid,
                      ) !=
                      0 ||
                  !samePayment(paid.single, payments.single as Map)))) {
        throw ArgumentError(
          'دفعات الدين غير متطابقة. راجع الملف بعد اكتمال المزامنة.',
        );
      }
    }
    return repos.records
        .getByJsonFieldIn('analysisOf', [id])
        .where((r) => r['analysisOf'] == id && jsTruthy(r['isAnalysis']))
        .toList();
  }

  /// A visit replacement receives a fresh id. Move the link, never recreate
  /// the receipt or change its price, collection date or payment method.
  void relink(
    Repositories repos,
    List<VisitEditRow> receipts,
    SaveRecordResult result,
    String newClinic,
  ) {
    for (final row in receipts) {
      final target = result.patientId ?? '';
      final bound = '${row['patient_id'] ?? ''}';
      if (clinic != newClinic ||
          row['clinic'] != clinic ||
          target.isEmpty ||
          (patientId.isEmpty && bound.isEmpty) ||
          (patientId.isNotEmpty && patientId != target) ||
          (bound.isNotEmpty && bound != target)) {
        throw ArgumentError(
          'تعذّر تأكيد هوية صاحب الإيراد المرتبط. راجع ملف المريض أولًا.',
        );
      }
      repos.records.upsertLocal(
        {...row, 'analysisOf': result.entryId},
        base: row,
        inferPatientId: false,
      );
    }
  }
}
