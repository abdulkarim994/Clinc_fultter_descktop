/// م395 — حراس صقل الجدول المختصر الاختياري للهاتف.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((line) => !line.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  const screen = 'lib/features/records/daily_income_screen.dart';
  const settings = 'lib/features/settings/settings_screen.dart';

  test('م395 — حُذفت البطاقات ومفتاحها، والغياب يبقي الجدول القديم', () {
    final code = _live(screen);
    final settingsCode = _live(settings);
    expect(code, isNot(contains('_LedgerCardList')));
    expect(code, isNot(contains('_LedgerCardTile')));
    expect(code, isNot(contains('mobileDailyCards')));
    expect(settingsCode, isNot(contains('mobileDailyCards')));
    expect(settingsCode, isNot(contains('تصميم إدخال اليوم الجديد (الهاتف)')));
    expect(code, contains("config['mobileDailyCompactTable'] == true"));
    expect(code, contains("Key(compact ? 'daily-table-compact' : 'daily-table-old')"));
  });

  test('م395 — الإعداد الهاتفي الدقيق يحفظ خيار الجدول المختصر', () {
    final code = _live(settings);
    expect(code, contains('الجدول المختصر لإدخال اليوم (الهاتف)'));
    expect(code, contains('فعّله لتقليل الأعمدة؛ الجدول القديم هو الافتراضي.'));
    expect(code, contains("cfg['mobileDailyCompactTable'] == true"));
    expect(code, contains("'mobileDailyCompactTable': v"));
  });

  test('م395 — الأعمدة الموحدة: المختصر سبعة والمتبقي مشروط فقط فيه', () {
    final code = _live(screen);
    final columns = code.substring(code.indexOf('List<_LedgerColumn> _ledgerColumns'), code.indexOf('int _ledgerFlex'));
    expect(columns, contains('if (!compact || showRemaining) _LedgerColumn.remaining'));
    for (final column in const ['number', 'time', 'name', 'clinic', 'payment', 'value', 'paid']) {
      expect(columns, contains('_LedgerColumn.$column'));
    }
    expect(columns.indexOf('_LedgerColumn.name'), lessThan(columns.indexOf('_LedgerColumn.clinic')));
    expect(code, contains("compact ? 'الإجمالي' : 'القيمة'"));
    expect(code, contains('_HeaderRow(columns: columns, compact: compact)'));
    expect(code, contains('children: [for (final column in columns) cell(column)]'));
  });

  test('م396 — زر المتبقي لا يغيّر الفلاتر ويظهر للمختصر فقط', () {
    final code = _live(screen);
    final period = code.substring(code.indexOf('Widget _periodBar'), code.indexOf('Widget _toolbar'));
    expect(period, contains('if (compact)'));
    expect(period, contains("Key('daily-remaining-column')"));
    expect(period, contains("label: 'المتبقي'"));
    expect(period, contains("label: 'المصروفات'"));
    expect(period, contains('() => _showRemainingColumn = !_showRemainingColumn'));
    expect(code, contains('bool _showRemainingColumn = false;'));
  });

  test('م395 — قيم الجدول والإجراءات تبقى كاملة وبوزن موحد', () {
    final code = _live(screen);
    final row = code.substring(code.indexOf('class _LedgerRowTile'), code.indexOf('class _PayChip'));
    expect(row, contains('MixedPayCell(row: row)'));
    expect(row, contains("row.remaining <= 0 ? 'دفعة نهائية' : 'دفعة دين'"));
    expect(row, contains(r"exp ? '- ${n(row.value)}' : n(row.value)"));
    expect(row, contains(r"exp ? '—' : n(row.paid)"));
    expect(row, contains(r"exp ? '—' : n(row.remaining)"));
    expect(row, contains('onLongPress: onMenu == null ? null : () => onMenu!(row)'));
    expect(row, contains('onSecondaryTapUp: onMenu == null ? null : (_) => onMenu!(row)'));
    expect(row, contains('textAlign: TextAlign.center'));
    expect(row, contains('fontWeight: FontWeight.w700'));
    expect(code, contains('fontWeight: FontWeight.w700, color: fg'));
  });

  test('م395 — الاسم المختصر كلمتان ويُكشف كاملاً بالنقر في المختصر فقط', () {
    final code = _live(screen);
    final preview = code.substring(code.indexOf('String _compactNamePreview'), code.indexOf('class _LedgerRowTile'));
    final row = code.substring(code.indexOf('class _LedgerRowTile'), code.indexOf('class _PayChip'));
    expect(preview, contains("words.take(2).join(' ')"));
    expect(preview, contains(r"'${words.take(2).join(' ')}…'"));
    expect(row, contains('final shownName = compact ? _compactNamePreview(row.name) : row.name;'));
    expect(row, contains('onTap: compact && onCompactNameTap != null'));
    // م444 — 🔴 الكشف بالنقر صار إشعاراً داكناً صغيراً (showAppToast) لا
    // توسيعَ صفٍّ أبيض كامل العرض داخل الجدول (بلاغ المالك: «مابدي صف
    // كامل — بدي مربع اشعار صغير تحت المربع»). فالتوسيعُ الداخلي أُزيل
    // نهائياً: لا daily-compact-full-name ولا expandedName في الصف.
    expect(row, isNot(contains(r"Key('daily-compact-full-name-${row.id}')")),
        reason: '🔴 م444 — التوسيع الداخلي عاد: يجب أن يبقى مُزالاً');
    expect(row, isNot(contains('if (compact && expandedName)')),
        reason: '🔴 م444 — كتلة expandedName عادت: الإشعار يغني عنها');
    // والنداء يعرض الاسم الكامل بإشعارٍ داكن **يلاصق الصف** (م444/ج —
    // بلاغ المالك: «مابدي إياه إشعار أسفل الشاشة»): showInlineToast
    // الموضعي لا showAppToast الثابت أسفل الشاشة.
    expect(code, contains('onCompactNameTap: (row) => showInlineToast('),
        reason: '🔴 م444/ج — الضغط يجب أن يعرض showInlineToast الملاصق');
    expect(code, isNot(contains('onCompactNameTap: (row) => showAppToast(')),
        reason: '🔴 م444/ج — showAppToast عاد: الإشعار أسفل الشاشة مرفوض');
  });

  test('م396 — شريط الفترة ثابت بأزرار موحدة ويضم كل أدواته عند المختصر', () {
    final code = _live(screen);
    final period = code.substring(code.indexOf('Widget _periodBar'), code.indexOf('Widget _toolbar'));
    final button = code.substring(code.indexOf('class _PeriodActionButton'), code.indexOf('class _ToolBtnShell'));
    expect(period, isNot(contains('SingleChildScrollView')));
    expect(period, isNot(contains('Axis.horizontal')));
    expect(period, isNot(contains('ChoiceChip')));
    expect(period, isNot(contains('FilterChip')));
    expect(period, contains('padding: const EdgeInsets.symmetric(horizontal: 8)'));
    expect(period, contains("periodButton('كل اليوم', null)"));
    expect(period, contains("periodButton('صباحي', LedgerPeriod.morning)"));
    expect(period, contains("periodButton('مسائي', LedgerPeriod.evening)"));
    expect(period, contains('onTap: () => setState(() => _period = period)'));
    expect(period, contains('() => _showExpenses = !_showExpenses'));
    expect(period, contains('if (compact)'));
    expect(period, contains("Key('daily-remaining-column')"));
    expect(period, contains("Key('daily-expenses-toggle')"));
    expect(button, contains('height: 36'));
    expect(button, contains('width: 16'));
    expect(button, contains('selected ? selectedColor : GlassColors.of(context).surface'));
    // The scoped surface is tested against the classic value in m397.
    expect(File('lib/core/theme/phone_glass_theme.dart').readAsStringSync(),
        contains('Color get surface => _enabled ? surfaceDark : BrandColors.surface;'));
    expect(button, contains('textAlign: TextAlign.center'));
    expect(button, contains('Icons.check_rounded'));
  });

  test('م395 — بطاقة الرأس بهامش هاتف صغير وفواصل مريحة للمقاييس', () {
    final code = _live(screen);
    final header = code.substring(code.indexOf('class _Header'), code.indexOf('enum _LedgerColumn'));
    expect(header, contains('margin: const EdgeInsets.fromLTRB(8, 10, 8, 6)'));
    expect(header, contains('padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12)'));
    expect(header, contains('const SizedBox(width: 8)'));
  });
}
