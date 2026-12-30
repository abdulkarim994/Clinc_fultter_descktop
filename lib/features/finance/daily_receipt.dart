import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/money.dart';
import '../../core/utils/js_compat.dart';
import '../patients/patients_tab.dart' show patientsRevProvider;
import '../staff/staff_clinics.dart';
import '../staff/staff_gate.dart';
import '../staff/staff_session.dart' show currentStaffProvider;
import '../settings/analyses3.dart';
import 'extra_revenue.dart';
import 'finance_screen.dart' show financeRevProvider;
import 'revenue_editor.dart';
import 'revenue_history.dart';

/// A ledger receipt must never use the visit editor, patient resolver or
/// visit deletion path, even when the row references a historical visit.
Future<void> showDailyReceipt(
  BuildContext context,
  WidgetRef ref,
  String id,
) async {
  if (!ref.read(revenueAccessProvider) ||
      !gateStaff(context, 'treasury.details')) {
    return;
  }
  final row = ref.read(reposProvider).records.getById(id);
  if (row == null || !jsTruthy(row['isAnalysis'])) return;
  final assigned = staffClinicsOf(ref.read(currentStaffProvider));
  if (assigned.isNotEmpty && !assigned.contains(revenueClinic(row))) return;
  final epoch = ref.read(accountEpochProvider);
  final name = revenuePatient(row);
  final canEdit =
      ref.read(clinicMutationAllowedProvider) &&
      staffAllowed('records.edit') &&
      (centerReceipt(row) ||
          ref.read(writableClinicsProvider).contains(revenueClinic(row))) &&
      (revenueId(row) != triRevenueId ||
          triAnalysesEnabled(ref.read(appConfigProvider)));
  final edit = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      title: Text(receiptDescription(row)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (name.isNotEmpty) Text(name),
          Text(revenueDay(row)),
          const Divider(),
          Text(
            '${formatEditableAmount(jsNumOr0(row['amount']))} ${ref.read(currencyProvider)} · ${row['payment'] ?? ''}',
          ),
          if (jsTruthy(row['extraRevenueNote']))
            Text('${row['extraRevenueNote']}'),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('إغلاق'),
        ),
        if (canEdit)
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تعديل الإيراد'),
          ),
      ],
    ),
  );
  if (edit != true ||
      !context.mounted ||
      epoch != ref.read(accountEpochProvider) ||
      !staffAllowed('records.edit')) {
    return;
  }
  final saved = await showDialog<bool>(
    context: context,
    builder: (_) => RevenueEditor(original: row),
  );
  if (saved == true &&
      context.mounted &&
      epoch == ref.read(accountEpochProvider)) {
    ref.read(financeRevProvider.notifier).state++;
    ref.read(patientsRevProvider.notifier).state++;
  }
}
