/// م222 — إخراجُ الحقيقة المرجعية للمقارنة مع الخادم.
library;
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'm222_data.dart';
void main() {
  test('م222 — طبعُ الحقيقة المرجعية عند 20 ألفاً', () {
    final g = M222Generator(total: 20000).build();
    final out = <String, Object?>{};
    for (final e in (g.truth.months.keys.toList()..sort())) {
      final t = g.truth.months[e]!;
      out[e] = {
        'recCash': t.recCash, 'recXfer': t.recXfer, 'recTotal': t.recTotal,
        'analyses': t.analyses, 'prosRevenue': t.prosRevenue,
        'prosLab': t.prosLab, 'expTotal': t.expTotal, 'expCash': t.expCash,
        'debtOpenRemaining': t.debtOpenRemaining,
        'debtOpenCount': t.debtOpenCount,
      };
    }
    File('/agent/workspace/m222_truth.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(out));
    stdout.writeln(jsonEncode(out));
  });
}
