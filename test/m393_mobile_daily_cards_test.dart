/// م393 — تصميم إدخال اليوم الجديد للهاتف: قائمة بطاقات قابلة للرجوع.
///
/// يحرس أن العرض الجديد لا يبدّل حساب الصفوف ولا يفقد القيمة أو المدفوع
/// أو المتبقي، وأن التصميم القديم يبقى الافتراضي حتى يفعّل المالك البطاقات.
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

  test('م393 — الغياب يبقي الجدول القديم وtrue وحدها تشغّل بطاقات الهاتف', () {
    final code = _live(screen);
    expect(code, contains("config['mobileDailyCards'] == true"));
    expect(code, contains('mobileDailyCards\n                          ? _LedgerCardList'));
    expect(code, contains(': _LedgerTable(rows: rows, onRowMenu: _openRowMenu)'));
    expect(code, contains("Key('daily-card-list')"));
    expect(code, contains("Key('daily-table-old')"));
  });

  test('م393 — البطاقة تعرض كل قيم السجل ولا تقص الاسم إلى سطر واحد', () {
    final code = _live(screen);
    final card = code.substring(
      code.indexOf('class _LedgerCardTile'),
      code.indexOf('class _LedgerTable'),
    );
    final nameBlock = card.substring(
      card.indexOf('row.name'),
      card.indexOf("const SizedBox(width: 8),", card.indexOf('row.name')),
    );
    expect(nameBlock, contains('maxLines: 2'));
    expect(nameBlock, isNot(contains('overflow: TextOverflow.ellipsis')),
        reason: '🔴 الاسم في بطاقة الهاتف لا يعود مقصوصاً كسطر الجدول القديم');
    expect(card, contains("'القيمة'"));
    expect(card, contains("'المدفوع'"));
    expect(card, contains("'المتبقي'"));
    expect(card, contains('row.value'));
    expect(card, contains('row.paid'));
    expect(card, contains('row.remaining'));
    expect(card, contains('onLongPress: onMenu == null ? null : () => onMenu!(row)'));
  });

  test('م393 — مفتاح تجربة ظاهر في الإعدادات ويحفظ false أو true فقط', () {
    final code = _live(settings);
    expect(code, contains('تصميم إدخال اليوم الجديد (الهاتف)'));
    expect(code, contains('فعّله لتجربة بطاقات الهاتف الجديدة؛ الجدول السابق هو الافتراضي.'));
    expect(code, contains("cfg['mobileDailyCards'] == true"));
    expect(code, contains("'mobileDailyCards': v"));
  });
}
