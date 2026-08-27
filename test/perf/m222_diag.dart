/// م222 — تشخيصُ الفرق المالي: **أيُّ صنفِ صفوفٍ يدخل مجموعَ التطبيق**
/// ولا يدخل المرجع (أو العكس). لا تخمين — تفكيكٌ بالأرقام.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm222_benchmark.dart' show seedRaw;
import 'm222_data.dart' hide JMap;

void main() {
  test('م222 — تفكيكُ الفرق المالي', () {
    final tmp = Directory.systemTemp.createTempSync('m222_diag_');
    final db = LocalDb.open(p.join(tmp.path, 'd.db'));
    db.setOwnerUid('u');
    final repos = Repositories(db);
    final gen = M222Generator(total: 1000).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = 'u';
      }
      seedRaw(db, e.key, e.value);
    }

    const ym = '2026-05';
    final t = gen.truth.months[ym]!;
    final got = repos.records.getMonthlyTotals(ym)!;

    // تفكيكٌ بـSQL: كلُّ صنفٍ ومجموعُه داخل الشهر.
    List<Row> q(String where) => db.query(
        "SELECT COUNT(*) n, ROUND(COALESCE(SUM(amount),0),2) s "
        "FROM records WHERE _deleted = 0 AND date LIKE '$ym%' AND $where");

    final buckets = <String, String>{
      'زيارةٌ مدفوعة': "COALESCE(isDebt,0)=0 AND COALESCE(isPros,0)=0 "
          "AND COALESCE(isDebtPayment,0)=0 AND payment <> 'دين' "
          "AND COALESCE(json_extract(data,'\$.isAnalysis'),0)=0",
      'تحاليل': "COALESCE(json_extract(data,'\$.isAnalysis'),0)=1",
      'زيارةُ دين': "COALESCE(isDebt,0)=1",
      'دفعةُ دينٍ عادية': "COALESCE(isDebtPayment,0)=1 AND NOT EXISTS "
          "(SELECT 1 FROM debts d WHERE d.id = records.debtId "
          " AND json_extract(d.data,'\$.type')='prosthetic')",
      'دفعةُ دينِ تركيبات': "COALESCE(isDebtPayment,0)=1 AND EXISTS "
          "(SELECT 1 FROM debts d WHERE d.id = records.debtId "
          " AND json_extract(d.data,'\$.type')='prosthetic')",
      'debtId معلّق (لا دَينَ مقابل)': "COALESCE(isDebtPayment,0)=1 AND "
          "NOT EXISTS (SELECT 1 FROM debts d WHERE d.id = records.debtId)",
    };

    final lines = <String>[
      'الشهر $ym — تطبيق: كاش=${got.cash} تحويل=${got.xfer} '
          'إجمالي=${got.total}',
      'المرجع:  كاش=${t.recCash} تحويل=${t.recXfer} إجمالي=${t.recTotal} '
          '· تحاليل=${t.analyses}',
      'الفرق:   ${(got.total - t.recTotal).toStringAsFixed(2)}',
      '',
    ];
    for (final e in buckets.entries) {
      final r = q(e.value).first;
      lines.add('${e.key}: عدد=${r['n']} مجموع=${r['s']}');
    }
    // وهل التحاليلُ داخلةٌ في المجموع؟ نفحص بمقارنةِ فرقٍ محدَّد.
    final ana = q(buckets['تحاليل']!).first['s'] as num;
    lines.add('');
    lines.add('فحصٌ: الفرق - مجموعُ التحاليل = '
        '${(got.total - t.recTotal - ana).toStringAsFixed(2)}');
    final pdp = q(buckets['دفعةُ دينِ تركيبات']!).first['s'] as num;
    lines.add('فحصٌ: الفرق - دفعاتُ دينِ التركيبات = '
        '${(got.total - t.recTotal - pdp).toStringAsFixed(2)}');
    lines.add('فحصٌ: الفرق - (تحاليل + دفعاتُ تركيبات) = '
        '${(got.total - t.recTotal - ana - pdp).toStringAsFixed(2)}');

    // عيّنةُ صفِّ تحليلٍ كما هو في القاعدة.
    final sample = db.query(
        "SELECT id, amount, payment, isDebt, isPros, isDebtPayment, "
        "json_extract(data,'\$.isAnalysis') ana FROM records "
        "WHERE _deleted=0 AND json_extract(data,'\$.isAnalysis')=1 LIMIT 2");
    lines.add('');
    lines.add('عيّنةُ تحليل: ${jsonEncode(sample)}');

    stdout.writeln('\n${lines.join('\n')}\n');
    File('/agent/workspace/m222_diag.txt').writeAsStringSync(lines.join('\n'));
    db.close();
    tmp.deleteSync(recursive: true);
  });
}
