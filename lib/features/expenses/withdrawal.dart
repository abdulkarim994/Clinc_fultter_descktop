import 'package:flutter/material.dart';
import '../../core/money.dart';
import '../../core/utils/js_compat.dart';
import '../../core/utils/uid.dart';
import '../../data/audit/audit_trail.dart';
import '../../data/repositories/repositories.dart';
import '../staff/staff_session.dart';
import 'salaries_logic.dart';

const salaryCategory = 'salary_withdrawal';
const salaryDebtWarning = 'تم السحب. أصبح المبلغ الزائد دينًا على الموظف.';

class WithdrawalDenied implements Exception {
  const WithdrawalDenied(this.message);
  final String message;
}

class SalaryView {
  const SalaryView({
    required this.base,
    required this.accrued,
    required this.withdrawnThisMonth,
    required this.shownWithdrawn,
    required this.remaining,
    required this.months,
    required this.startMonth,
  });

  final double base; // الراتب الشهري الأساسي
  final double accrued; // المستحقّ (base في التصفير، base×أشهر في الترحيل)
  final double withdrawnThisMonth; // مسحوب الشهر الحالي
  final double shownWithdrawn; // المعروض (شهري/تراكمي حسب السياسة)
  final double remaining; // المتبقّي وفق السياسة
  final int months; // أشهر الاستحقاق منذ الانضمام
  final String startMonth; // شهر انضمام الموظف (YYYY-MM)
}

/// يحسب لقطة راتب موظفٍ للشهر [month] وفق سياسة [carryover].
SalaryView salaryView(
  Repositories repos,
  bool carryover,
  String month,
  Map<String, Object?> e,
) {
  final base = jsNumOr0(e['base_salary']);
  final id = '${e['id']}';
  final created = '${e['created_at'] ?? ''}';
  final startMonth = created.length >= 7 ? created.substring(0, 7) : month;
  final months = monthsInclusive(startMonth, month);
  final withdrawnThisMonth = repos.expenses.salaryWithdrawn(month, id);
  final cumulative = repos.expenses.salaryWithdrawnThrough(month, id);
  final remaining = salaryRemainingPolicy(
    carryover: carryover,
    baseSalary: base,
    withdrawnThisMonth: withdrawnThisMonth,
    monthsElapsed: months,
    cumulativeWithdrawn: cumulative,
  );
  return SalaryView(
    base: base,
    accrued: carryover ? base * months : base,
    withdrawnThisMonth: withdrawnThisMonth,
    shownWithdrawn: carryover ? cumulative : withdrawnThisMonth,
    remaining: remaining,
    months: months,
    startMonth: startMonth,
  );
}

enum WithdrawalLimit { below, full, debt }

WithdrawalLimit withdrawalLimit(double amount, double balance) {
  final diff = toCents(amount) - toCents(balance);
  return diff < 0
      ? WithdrawalLimit.below
      : diff == 0
      ? WithdrawalLimit.full
      : WithdrawalLimit.debt;
}

Future<WithdrawalLimit?> confirmSalaryLimit(
  BuildContext context,
  Repositories repos,
  String employeeId,
  String date,
  double amount,
) async {
  final emp = repos.employees.getById(employeeId);
  if (emp == null) throw const WithdrawalDenied('اختر موظفًا نشطًا');
  final cfg = repos.settings.get('app.config') as Map?;
  final balance = salaryView(
    repos,
    cfg?['salaryCarryover'] == true,
    date.substring(0, 7),
    emp,
  ).remaining;
  final level = withdrawalLimit(amount, balance);
  if (level == WithdrawalLimit.below) return level;
  final debt = level == WithdrawalLimit.debt;
  final allowed = !debt || cfg?['salaryOverdraft'] == true;
  final ok = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      key: const Key('salary-limit-dialog'),
      icon: const Icon(Icons.account_balance_wallet_outlined),
      title: Text(debt ? 'تجاوز حد الراتب' : 'سحب كامل الراتب المتبقي'),
      content: Text(
        !allowed
            ? (balance <= 0
                  ? 'تم سحب الراتب بالكامل'
                  : 'المبلغ يتجاوز المتبقّي من الراتب')
            : debt
            ? 'سيُسجّل المبلغ الزائد دينًا على الموظف. هل توافق على السحب؟'
            : 'لن يتبقّى رصيد من الراتب بعد هذه العملية. هل توافق على السحب؟',
      ),
      actions: [
        if (allowed)
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, allowed),
          child: const Text('موافق'),
        ),
      ],
    ),
  );
  return ok == true ? level : null;
}

/// The expense IS the withdrawal. Validate inside the same write transaction,
/// including on a second save after the closed-day prompt.
bool saveWithdrawal(
  Repositories repos, {
  required String employeeId,
  required String date,
  required double amount,
  required String payment,
  required String note,
  WithdrawalLimit? approved,
}) {
  var debt = false;
  repos.db.transaction(() {
    final emp = repos.employees.getById(employeeId);
    if (emp == null || emp['active'] == 0 || emp['active'] == false)
      throw const WithdrawalDenied('اختر موظفًا نشطًا');
    if (!isLedgerAmount(amount) ||
        amount <= 0 ||
        DateTime.tryParse(date)?.toIso8601String().split('T').first != date ||
        date.length != 10)
      throw const WithdrawalDenied('راجع المبلغ وتاريخ السحب');
    final month = date.substring(0, 7);
    final cfg = repos.settings.get('app.config') as Map?;
    final balance = salaryView(
      repos,
      cfg?['salaryCarryover'] == true,
      month,
      emp,
    ).remaining;
    final check = validateWithdrawal(
      amount: amount,
      remaining: balance,
      allowDebt: cfg?['salaryOverdraft'] == true,
    );
    if (!check.ok) throw WithdrawalDenied(check.error!);
    if (approved != null && approved != withdrawalLimit(amount, balance)) {
      throw const WithdrawalDenied('تغيّر الرصيد. راجع السحب مرة أخرى');
    }
    debt = toCents(amount) > toCents(balance);
    final id = genId();
    repos.expenses.upsertLocal({
      'id': id,
      'createdBy': ?staffCreatedBy(),
      'category': salaryCategory,
      'employee_id': employeeId,
      'title': emp['name'],
      'amount': amount,
      'date': date,
      'payment': payment,
      'note': note.trim(),
    });
    recordAudit(
      repos.db,
      action: 'salary.withdraw',
      entity: 'expenses',
      entityId: id,
      detail: {
        'employee_id': employeeId,
        'amount': amount,
        'month': month,
        'debt': debt,
      },
    );
  });
  return debt;
}
