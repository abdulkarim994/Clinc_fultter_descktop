/// م481 — اختبارُ قناةِ النافذةِ الساخنةِ (الخادمُ الوهميُّ).
///
/// يتحقق من عقدِ `pull_hot_window`:
// 1. الدينُ المفتوحُ القديمُ يُرجَع مع مريضِه.
// 2. السجلُّ الذي عمرُه 7 أشهرَ لا يُرجَع (خارجَ النافذةِ).
// 3. keyset pagination: بلا تكرارٍ ولا نقصٍ.
library;

import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart' show WireOp;
import 'package:flutter_test/flutter_test.dart';

/// مساعدٌ لإدخالِ صفٍّ في الخادمِ الوهميِّ.
Future<void> _put(FakeSyncServer server, String entity, String id,
    Map<String, Object?> payload) async {
  await server.applyChanges([
    WireOp(
      opId: 'op-$entity-$id',
      entity: entity,
      action: 'upsert',
      row: {'id': id, ...payload},
      pushedHlc: 'hlc-1',
    ),
  ]);
}

void main() {
  group('م481 — النافذةُ الساخنةُ', () {
    late FakeSyncServer server;

    setUp(() async {
      server = FakeSyncServer();
      // دينٌ مفتوحٌ عمرُه 3 سنواتٍ + مريضُه.
      await _put(server, 'patients', 'pat-old-debt', {'name': 'مريض دين قديم'});
      await _put(server, 'debts', 'debt-3y', {
        'patient_id': 'pat-old-debt',
        'status': 'open',
        'amount': 50000,
        'date': '2023-01-15',
      });
      // سجلٌّ عمرُه 7 أشهرَ (خارجَ النافذةِ).
      final sevenMonthsAgo = DateTime.now().subtract(const Duration(days: 210));
      final dateStr =
          '${sevenMonthsAgo.year}-${sevenMonthsAgo.month.toString().padLeft(2, '0')}-15';
      await _put(server, 'records', 'rec-7m',
          {'date': dateStr, 'patient_id': 'pat-other'});
      // سجلٌّ حديثٌ داخلَ النافذةِ.
      await _put(server, 'records', 'rec-new',
          {'date': '2026-10-10', 'patient_id': 'pat-new'});
      await _put(server, 'patients', 'pat-new', {'name': 'مريض جديد'});
    });

    test('١ — الدينُ المفتوحُ القديمُ يُرجَع مع مريضِه', () async {
      final rows = await server.pullHotWindow(months: 6);
      final ids = rows.map((r) => r.id).toSet();
      expect(ids, contains('debt-3y'),
          reason: 'الدينُ المفتوحُ يُرجَع مهما كان عمرُه');
      expect(ids, contains('pat-old-debt'),
          reason: 'مريضُ الدينِ يُرجَع معه');
    });

    test('٢ — سجلُّ 7 أشهرَ لا يُرجَع', () async {
      final rows = await server.pullHotWindow(months: 6);
      final ids = rows.map((r) => r.id).toSet();
      expect(ids, isNot(contains('rec-7m')),
          reason: 'خارجَ النافذةِ (6 أشهرَ) ⇒ لا يُرجَع');
    });

    test('٣ — keyset بلا تكرارٍ ولا نقصٍ', () async {
      // الصفحةُ الأولى.
      final page1 = await server.pullHotWindow(months: 6, limit: 2);
      expect(page1.length, 2);

      // الصفحةُ الثانيةُ تبدأ بعدَ الأخيرةِ من الأولى.
      final last = page1.last;
      final page2 = await server.pullHotWindow(
        months: 6,
        afterEntity: last.entity,
        afterId: last.id,
        limit: 500,
      );

      // بلا تكرارٍ.
      final ids1 = page1.map((r) => '${r.entity}|${r.id}').toSet();
      final ids2 = page2.map((r) => '${r.entity}|${r.id}').toSet();
      expect(ids1.intersection(ids2), isEmpty,
          reason: 'لا تكرارَ بين الصفحتين');

      // المجموعُ = الكلُّ.
      final all = await server.pullHotWindow(months: 6, limit: 500);
      expect(ids1.union(ids2).length, all.length,
          reason: 'لا نقصَ: الصفحتان تغطيان الكلَّ');
    });

    test('٤ — العلامةُ المائيةُ تُقرأ', () async {
      final wm = await server.hotWindowWatermark();
      expect(wm, greaterThan(0), reason: 'بعدَ إدخالِ صفوفٍ ⇒ txid > 0');
    });
  });
}
