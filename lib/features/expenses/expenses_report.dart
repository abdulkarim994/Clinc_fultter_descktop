/// بناء تقرير «استهلاك العيادة اليوم» — منطقٌ نقيّ مستقل عن حزمة pdf وعن
/// الواجهة، كي يُختبر بسهولة. الواجهة تمرّر صفوفه إلى `simpleTablePdf`.
library;

import '../../core/finance/cash_payment.dart' show isCashExpensePayment;
import '../../core/money.dart' show fromCents, toCents;
import '../../core/utils/js_compat.dart' show jsNumOr0;

/// تسميات الفئات العربية المعروضة/المطبوعة.
const Map<String, String> kExpenseCategoryLabels = {
  'salary_withdrawal': 'رواتب',
  'cleaning': 'مواد التنظيف',
  'dental': 'مواد سنية',
  'other': 'أخرى',
};

String expenseCategoryLabel(Object? c) =>
    kExpenseCategoryLabels['${c ?? ''}'] ?? 'أخرى';

/// م-مرحلة5 — 🔴 **كان `double.tryParse` يُسقط الأرقام العربية‑الهندية
/// صامتاً**: مبلغٌ نصّيٌّ `'١٥٠٠'` (لوحةُ مفاتيح عربية) يصير **صفراً** في
/// تقرير استهلاك اليوم المطبوع وفي `expensesTotals`. الآن عبر [jsNumOr0] —
/// نقطةُ التحويل الرقمية الوحيدة في المشروع (تطوي `٠–٩`/`۰–۹` والفاصلةَ
/// العشرية العربية، م84). وللقيم ASCII النتيجةُ هي هي.
double expenseAmount(Object? v) => jsNumOr0(v);

/// هل نوع الدفع نقديّ؟ (الغياب **والفراغ** يُعامَلان كاش — الافتراض المثبَّت.)
/// م-مرحلة5 — عبر المصنِّف الموحّد: كاش = نقد = نقدي بعد قصّ المسافات.
bool expenseIsCash(Object? payment) => isCashExpensePayment(payment);

/// إجماليات مصروفات من صفوف: كلي/كاش/تحويل (نسخة نقيّة قابلة للاختبار،
/// توأم repo.monthExpenseTotals). أساس صافي الخزينة والأرباح.
({double total, double cash, double xfer}) expensesTotals(
    List<Map<String, Object?>> rows) {
  // م-مرحلة5 — جمعٌ بالقروش الصحيحة (م85) بدل `double` فلا غبارَ تقريب.
  var total = 0, cash = 0, xfer = 0;
  for (final e in rows) {
    final c = toCents(expenseAmount(e['amount']));
    total += c;
    if (expenseIsCash(e['payment'])) {
      cash += c;
    } else {
      xfer += c;
    }
  }
  return (
    total: fromCents(total).toDouble(),
    cash: fromCents(cash).toDouble(),
    xfer: fromCents(xfer).toDouble(),
  );
}

/// جدول استهلاك اليوم الجاهز للطباعة.
class DailyConsumption {
  const DailyConsumption({
    required this.headers,
    required this.rows,
    required this.totRow,
    required this.total,
    required this.count,
  });

  final List<String> headers;
  final List<List<String>> rows;
  final List<String> totRow;
  final double total;
  final int count;
}

/// يبني صفوف تقرير استهلاك اليوم من بنود [items] (كل الفئات، شاملاً سحوبات
/// الرواتب). تُلحق [currency] بالمبالغ. الترتيب: الفئة ثم المبلغ تنازلياً.
DailyConsumption buildDailyConsumption(
  List<Map<String, Object?>> items, {
  String currency = '',
}) {
  final sorted = [...items]..sort((a, b) {
      final byCat =
          expenseCategoryLabel(a['category']).compareTo(expenseCategoryLabel(b['category']));
      if (byCat != 0) return byCat;
      return expenseAmount(b['amount']).compareTo(expenseAmount(a['amount']));
    });
  final cur = currency.trim().isEmpty ? '' : ' ${currency.trim()}';
  // م-مرحلة5 — المجموعُ بالقروش الصحيحة (م85)؛ والمبلغُ عبر [expenseAmount]
  // الذي يفهم الأرقام العربية — كان مسارُ الطباعة يطبع صفراً لها.
  var totalC = 0;
  final rows = <List<String>>[];
  for (final e in sorted) {
    final amt = expenseAmount(e['amount']);
    totalC += toCents(amt);
    final title = '${e['title'] ?? ''}'.trim();
    final isDraw = '${e['category'] ?? ''}' == 'salary_withdrawal';
    rows.add([
      '${e['date'] ?? ''}', // تاريخ الصرف
      title.isEmpty ? expenseCategoryLabel(e['category']) : title,
      expenseCategoryLabel(e['category']),
      isDraw ? 'سحب' : 'مصروف', // النوع: سحب راتب أم مصروف عادي
      '${amt.toStringAsFixed(2)}$cur',
    ]);
  }
  final total = fromCents(totalC).toDouble();
  return DailyConsumption(
    headers: const ['التاريخ', 'البند', 'الفئة', 'النوع', 'المبلغ'],
    rows: rows,
    totRow: ['', 'المجموع', '', '', '${total.toStringAsFixed(2)}$cur'],
    total: total,
    count: sorted.length,
  );
}
