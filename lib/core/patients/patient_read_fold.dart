/// Shared ordered financial reducers for the legacy map and SQL aggregates.
/// Inputs are ephemeral projections; no reducer retains a visit or debt.
library;

import '../utils/js_compat.dart';

typedef PatientFields = Map<String, Object?>;

num patientEntryAmount(PatientFields r) =>
    jsNumOr0(jsOr(r['amount'], r['total']));

class PatientMoneyFold {
  num total = 0, grossTotal = 0, debtTotal = 0, debtRemaining = 0;
  num labTotal = 0, labPaid = 0;
  int visitCount = 0;

  void foldEntryMoney(PatientFields r, PatientFields? debt) {
    final gross = patientEntryAmount(r);
    if (jsTruthy(r['isDebtPayment'])) {
      // Already included in the debt's paidAmount.
    } else if (jsTruthy(r['isDebt'])) {
      visitCount++;
      grossTotal += gross;
      total += debt != null ? jsNumOr0(debt['paidAmount']) : gross;
    } else if (!jsTruthy(r['isAnalysis'])) {
      visitCount++;
      grossTotal += gross;
      total += gross;
    }
  }

  void foldDebtMoney(PatientFields d, {required bool matched}) {
    debtTotal += jsNumOr0(jsOr(d['totalAmount'], d['total']));
    debtRemaining += jsNumOr0(d['remaining']);
    if (d['type'] == 'prosthetic') {
      labTotal += jsNumOr0(d['labValue']);
      labPaid += jsNumOr0(d['labPaid']);
    }
    if (!matched) {
      visitCount++;
      grossTotal += jsNumOr0(jsOr(d['totalAmount'], d['total']));
      total += jsNumOr0(d['paidAmount']);
    }
  }
}

/// Used by both treatmentCards and the summary-only fold. The entry amount has
/// already undergone the legacy entries conversion before this call.
num patientTreatmentPaid(
  PatientFields row,
  PatientFields? debt, {
  required bool prosthetic,
  required num amount,
}) => debt != null
    ? jsNumOr0(debt['paidAmount'])
    : (prosthetic && jsTruthy(row['isDebt']) ? 0 : amount);
