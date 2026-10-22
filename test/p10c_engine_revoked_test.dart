/// المرحلة 10 — المحرّك عند «membership_revoked»: يوقف المزامنة، يُعلم المضيف
/// مرةً، لا يمسح شيئاً، ويستأنف بعد إعادة التفعيل. شاهدٌ سالب: بلا الإيقاف
/// تعمل الدورة كالمعتاد.
library;

import 'package:dental_clinic_flutter/data/db/local_db.dart' show LocalDb;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart' show syncFlags;
import 'package:flutter_test/flutter_test.dart';

const _hlc = '1700000000000:0:dtest';

void main() {
  late LocalDb db;
  late FakeSyncServer server;
  late SyncEngine engine;

  setUp(() {
    syncFlags.resetForTest();
    db = LocalDb.open(':memory:');
    server = FakeSyncServer();
    engine = SyncEngine(
        SyncContext(db: db, repos: Repositories(db), transport: server));
  });
  tearDown(() {
    engine.stopEngine();
    db.close();
  });

  int dirty() => ((db.queryFirst(
              'SELECT COUNT(*) AS n FROM records WHERE _dirty = 1')?['n']
          as num?) ??
          0)
      .toInt();

  test('شاهدٌ سالب: بلا إيقاف الدورة تنجح والمحرّك لا يدّعي الإيقاف', () async {
    var hooks = 0;
    engine.onMembershipRevoked = () async => hooks++;
    final r = await engine.runCycle('t');
    expect(r.status, 'ok');
    expect(engine.membershipRevoked, isFalse);
    expect(hooks, 0);
  });

  test('إيقاف الخادم: status=revoked، الخطّاف مرةً واحدة، التعديل المحلي باقٍ '
      'وغير مرفوع، والدورات التالية لا تعمل', () async {
    db.execute(
        'INSERT INTO records(id, patient_name, amount, date, data, _dirty, '
        '_hlc, _mod) VALUES (?, ?, 100, ?, ?, 1, ?, 1)',
        ['r1', 'سالم', '2026-01-10', '{}', _hlc]);
    var hooks = 0;
    engine.onMembershipRevoked = () async => hooks++;
    server.membershipRevoked = true;

    final r = await engine.runCycle('t');
    expect(r.ok, isFalse);
    expect(r.status, 'revoked');
    expect(engine.membershipRevoked, isTrue);
    expect(hooks, 1);
    expect(dirty(), 1, reason: 'لا مسح ولا رفع بعد الإيقاف');
    expect(server.rows['records']?.containsKey('r1') ?? false, isFalse,
        reason: 'لم يُرفع شيء إلى الخادم');

    final again = await engine.runCycle('t2', force: true);
    expect(again.status, 'revoked');
    expect(hooks, 1, reason: 'الإعلام مرةً واحدة');
  });

  test('إعادة التفعيل: resumeAfterReactivation يستأنف الدورات ويرفع المعلّق',
      () async {
    db.execute(
        'INSERT INTO records(id, patient_name, amount, date, data, _dirty, '
        '_hlc, _mod) VALUES (?, ?, 100, ?, ?, 1, ?, 1)',
        ['r1', 'سالم', '2026-01-10', '{}', _hlc]);
    server.membershipRevoked = true;
    await engine.runCycle('t');
    expect(engine.membershipRevoked, isTrue);

    server.membershipRevoked = false;
    engine.resumeAfterReactivation();
    final r = await engine.runCycle('t3', force: true);
    expect(r.status, 'ok');
    expect(engine.membershipRevoked, isFalse);
    expect(dirty(), 0, reason: 'رُفع المعلّق بعد التفعيل');
    expect(server.rows['records']?.containsKey('r1'), isTrue);
  });
}
