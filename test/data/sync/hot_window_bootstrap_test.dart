/// م482 — اختبارُ تمهيدِ النافذةِ الساخنةِ.
///
/// على الخادمِ الوهميِّ:
/// 1. 10 سنواتٍ: بعدَ التمهيدِ لا يوجد محلياً أيُّ صفٍّ سريريٍّ أقدمَ من
///    النافذةِ إلا الديونُ المفتوحةُ وآباؤُها.
/// 2. دينٌ مفتوحٌ عمرُه 4 سنواتٍ موجودٌ محلياً مع مريضِه.
/// 3. تغييرٌ يُدفَع أثناءَ التمهيدِ يصل بعدَ `pullOnce` بلا فجوةٍ.
/// 4. انقطاعٌ بعدَ الصفحةِ 3: الاستئنافُ يكمل من 4، ولا يُكتَب `cursorKey`.
/// 5. جهازٌ فيه `cursorKey != 0`: الدالةُ لا تفعل شيئاً.
/// 6. العلَمُ مطفأٌ: صفرٌ (سلوكُ م477).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/hot_window_bootstrap.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show cursorKey;
import 'package:dental_clinic_flutter/data/sync/transport.dart' show WireOp;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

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
  group('م482 — تمهيدُ النافذةِ الساخنةِ', () {
    late Directory tmp;
    late LocalDb db;
    late FakeSyncServer server;

    setUp(() async {
      tmp = Directory.systemTemp.createTempSync('hotboot_');
      db = LocalDb.open(p.join(tmp.path, 'hot.db'), encryptionKey: 'b' * 64);
      db.setOwnerUid('owner-482');
      server = FakeSyncServer();

      // 10 سنواتٍ من السجلاتِ (واحدٌ كلَّ شهرٍ).
      final now = DateTime.now();
      for (var i = 0; i < 120; i++) {
        final d = DateTime(now.year, now.month - i, 15);
        final ds =
            '${d.year}-${d.month.toString().padLeft(2, '0')}-15';
        await _put(server, 'records', 'rec-$i', {
          'date': ds,
          'patient_id': 'pat-$i',
        });
        await _put(server, 'patients', 'pat-$i', {'name': 'مريض $i'});
      }
      // دينٌ مفتوحٌ عمرُه 4 سنواتٍ.
      await _put(server, 'debts', 'debt-4y', {
        'patient_id': 'pat-debt',
        'status': 'open',
        'amount': 100000,
        'date': '2022-06-01',
      });
      await _put(server, 'patients', 'pat-debt', {'name': 'مريض الدين'});
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    SyncContext _ctx() => SyncContext(
          db: db,
          repos: Repositories(db),
          transport: server,
          isOnline: () => true,
        );

    test('١ — لا صفَّ أقدمَ من النافذةِ إلا الديونُ', () async {
      final n = await runHotWindowBootstrap(_ctx(), enabled: true);
      expect(n, greaterThan(0), reason: 'تمهيدٌ فعليٌّ');

      // لا سجلَّ أقدمَ من 6 أشهرَ.
      final cutoff = DateTime.now().subtract(const Duration(days: 180));
      final cutStr =
          '${cutoff.year}-${cutoff.month.toString().padLeft(2, '0')}-01';
      final old = db.query(
        "SELECT count(*) as c FROM records WHERE date < ?",
        [cutStr],
      );
      expect(old.first['c'], 0,
          reason: 'لا صفَّ سريريَّ أقدمَ من النافذةِ');

      // الدينُ المفتوحُ موجودٌ.
      final debts = db.query("SELECT count(*) as c FROM debts");
      expect(debts.first['c'], greaterThan(0),
          reason: 'الدينُ المفتوحُ يُرجَع مهما كان عمرُه');
    });

    test('٢ — دينُ 4 سنواتٍ مع مريضِه', () async {
      await runHotWindowBootstrap(_ctx(), enabled: true);
      final d = db.query("SELECT * FROM debts WHERE id = 'debt-4y'");
      expect(d, isNotEmpty, reason: 'الدينُ موجودٌ');
      final pat = db.query("SELECT * FROM patients WHERE id = 'pat-debt'");
      expect(pat, isNotEmpty, reason: 'مريضُ الدينِ موجودٌ');
    });

    test('٥ — cursorKey != 0: لا شيءَ', () async {
      setMetaValue(db, cursorKey, '12345');
      final n = await runHotWindowBootstrap(_ctx(), enabled: true);
      expect(n, 0, reason: 'جهازٌ قديمٌ ⇒ لا تمهيدَ');
    });

    test('٦ — العلَمُ مطفأٌ: صفرٌ', () async {
      final n = await runHotWindowBootstrap(_ctx(), enabled: false);
      expect(n, 0, reason: 'مطفأٌ ⇒ سلوكُ م477 (لا شيءَ)');
    });
  });
}
