/// منطق الرواتب — دوالٌّ نقيّة قابلة للاختبار بلا واجهة ولا قاعدة.
library;

import '../../core/money.dart';

/// المتبقّي من راتب موظفٍ في شهر = الراتب الأساسي − مجموع سحوبات الشهر.
/// القيمة السالبة تمثّل دين الموظف عند تفعيل السحب الزائد.
double salaryRemaining({
  required double baseSalary,
  required double withdrawnThisMonth,
}) => fromCents(toCents(baseSalary) - toCents(withdrawnThisMonth)).toDouble();

/// نتيجة التحقّق من سحبٍ مقترح.
typedef WithdrawalCheck = ({bool ok, String? error});

/// هل يُسمح بسحب [amount] من راتبٍ متبقّيه هذا الشهر [remaining]؟
WithdrawalCheck validateWithdrawal({
  required double amount,
  required double remaining,
  bool allowDebt = false,
}) {
  if (!amount.isFinite || amount <= 0) {
    return (ok: false, error: 'أدخل مبلغاً أكبر من صفر');
  }
  if (!allowDebt && toCents(amount) > toCents(remaining)) {
    return (
      ok: false,
      error: remaining <= 0
          ? 'تم سحب الراتب بالكامل'
          : 'المبلغ يتجاوز المتبقّي من الراتب',
    );
  }
  return (ok: true, error: null);
}

/// عدد الأشهر الشاملة من [start] إلى [end] (كلاهما `YYYY-MM`)، بحدٍّ أدنى 1.
/// (يُستعمل في سياسة الترحيل لحساب الراتب المستحقّ منذ شهر انضمام الموظف.)
int monthsInclusive(String start, String end) {
  int idx(String m) {
    final p = m.split('-');
    return int.parse(p[0]) * 12 + (int.parse(p[1]) - 1);
  }

  final d = idx(end) - idx(start) + 1;
  return d < 1 ? 1 : d;
}

/// المتبقّي وفق سياسة الرواتب المختارة:
///   • التصفير الشهري ([carryover] = false، الافتراضي): `base − مسحوب الشهر`.
///   • الترحيل ([carryover] = true): `base × أشهر − المسحوب التراكمي حتى الشهر`
///     — فالمتبقّي غير المسحوب يتراكم من شهرٍ لآخر منذ شهر الانضمام.
double salaryRemainingPolicy({
  required bool carryover,
  required double baseSalary,
  required double withdrawnThisMonth,
  required int monthsElapsed,
  required double cumulativeWithdrawn,
}) => fromCents(
  toCents(baseSalary) * (carryover ? monthsElapsed : 1) -
      toCents(carryover ? cumulativeWithdrawn : withdrawnThisMonth),
).toDouble();
