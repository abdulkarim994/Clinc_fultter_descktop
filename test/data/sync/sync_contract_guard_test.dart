/// م478-ب — حارسُ عقدِ المزامنة (من لقطةِ م478-أ).
///
/// يجمّدُ الشكلَ السلكيَّ لـ`buildOp` وقيمةَ مؤشّرِ السحبِ بعدَ سيناريو
/// ثابتٍ تماماً — فأيُّ تغييرٍ لاحقٍ في دلالاتِ البناءِ أو المؤشّرِ
/// (م478-ب وما بعدها) يسقط هذا الاختبارَ فوراً.
///
/// العقدُ المُجمَّد (القسم 1-أ — لا يُكسر):
///   • `buildOp` حتميٌّ: نفسُ الصفِّ يعطي نفسَ العمليةِ السلكية.
///   • `data` و`server_seq` و`_dirty` تُجرَّد من السلك.
///   • سحبُ جهازٍ جديدٍ يقدّم المؤشّرَ إلى القيمةِ المتوقعة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart' show getCursor;
import 'package:dental_clinic_flutter/data/sync/push.dart' show buildOp;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// صفٌّ ثابتُ الحقولِ تماماً — لا ساعةَ ولا deviceId.
Map<String, Object?> _fixedRow(String id, String hlc, String origin,
    Map<String, Object?> fields) {
  return {
    'id': id,
    '_hlc': hlc,
    '_origin': origin,
    '_deleted': 0,
    ...fields,
  };
}

void main() {
  test('م478-ب — حارسُ عقدِ المزامنة: buildOp والمؤشّرُ ثابتان', () async {
    final tmp = Directory.systemTemp.createTempSync('sync_guard_');
    try {
      final server = FakeSyncServer();

      // ── ١) جهازُ البذر ──
      final seedDir = Directory(p.join(tmp.path, 'seed'))..createSync();
      final seedDb = LocalDb.open(p.join(seedDir.path, 'db.db'));
      final seedRepos = Repositories(seedDb);
      final seedCtx =
          SyncContext(db: seedDb, repos: seedRepos, transport: server);
      final seedEngine = SyncEngine(seedCtx);

      seedRepos.settings.set('app.config', {
        'centerName': 'عيادة اللقطة',
        'doctorPct': 40,
      });
      seedRepos.patients.upsertLocal({
        'id': 'p1',
        'name': 'مريض اللقطة الأول',
        'clinic': 'الصفوة',
      });
      seedRepos.patients.upsertLocal({
        'id': 'p2',
        'name': 'مريض اللقطة الثاني',
        'clinic': 'الصفوة',
      });
      for (var i = 1; i <= 3; i++) {
        seedRepos.records.upsertLocal({
          'id': 'r$i',
          'name': 'مريض اللقطة الأول',
          'patient_name': 'مريض اللقطة الأول',
          'date': '2026-05-0$i',
          'amount': 100 * i,
          'clinic': 'الصفوة',
          'service': 'حشو',
          'payment': 'كاش',
        });
      }
      final pushRes = await seedEngine.runCycle('guard-seed');
      expect(pushRes.pushed, 7, reason: 'دفعُ البذر: 7 عمليات');
      expect(server.maxTxid, 7, reason: 'txid الخادم بعد الدفع');

      // ── ٢) buildOp حتميٌّ ومُجرَّد ──
      final opRows = [
        _fixedRow('r1', '1000:0:devA', 'devA', {
          'name': 'مريض اللقطة الأول',
          'date': '2026-05-01',
          'amount': 100,
          'clinic': 'الصفوة',
          'service': 'حشو',
          'payment': 'كاش',
          'data': '{"note":"يُحذف من السلك"}',
          'server_seq': 999,
          '_dirty': 1,
        }),
        _fixedRow('p1', '1001:0:devA', 'devA', {
          'name': 'مريض اللقطة الأول',
          'clinic': 'الصفوة',
          'phone': '0910000001',
        }),
        _fixedRow('cfg1', '1002:0:devA', 'devA', {
          'value': '{"centerName":"عيادة اللقطة"}',
          'clinic_id': '',
        }),
      ];
      final entities = ['records', 'patients', 'settings'];
      for (var i = 0; i < opRows.length; i++) {
        final op = buildOp(seedCtx, entities[i], opRows[i]);
        // الحتمية: نفسُ المدخلاتِ ⇒ نفسُ المعرّفِ السلكي.
        expect(op.opId, '${entities[i]}:${opRows[i]['id']}:${opRows[i]['_hlc']}',
            reason: 'معرّفُ العمليةِ السلكيِّ حتميّ');
        // التجريد: لا بياناتَ محليةَ في السلك.
        expect(op.row.containsKey('data'), isFalse,
            reason: 'كتلةُ data لا تُبثُّ في السلك');
        expect(op.row.containsKey('server_seq'), isFalse,
            reason: 'server_seq لا تُبثُّ في السلك');
        expect(op.row.containsKey('_dirty'), isFalse,
            reason: '_dirty لا تُبثُّ في السلك');
        // الحقولُ الماليةُ تصل كاملة.
        if (entities[i] == 'records') {
          expect(op.row['amount'], 100);
          expect(op.row['payment'], 'كاش');
        }
      }

      // ── ٣) سحبُ جهازٍ جديد — المؤشّرُ يتقدّم حتمياً ──
      final devDir = Directory(p.join(tmp.path, 'dev'))..createSync();
      final devDb = LocalDb.open(p.join(devDir.path, 'db.db'));
      final devRepos = Repositories(devDb);
      final devCtx = SyncContext(db: devDb, repos: devRepos, transport: server);
      final devEngine = SyncEngine(devCtx);
      final syncRes = await devEngine.syncNow();
      expect(syncRes.merged, 14, reason: 'سحبُ الجهازِ الجديد: 14 صفاً');
      expect(getCursor(devCtx), 8, reason: 'المؤشّرُ بعد السحب: 8');
      expect(server.maxTxid, 7, reason: 'txid الخادم ثابت');

      seedDb.close();
      devDb.close();
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 15)));
}
