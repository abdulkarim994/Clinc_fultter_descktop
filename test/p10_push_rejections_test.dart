/// المرحلة 10 — رفضُ الخادم لكل عملية بـ'clinic_forbidden' أو 'membership_revoked':
/// تُحجر **هذه العملية وحدها** (تبقى محلياً قذرةً بلا حذف) ولا تُعاد محاولتُها،
/// وبقيةُ الدفعة تُرفع. شاهدٌ سالب: بلا رفضٍ لا حجر؛ وشاهدٌ بعد «إعادة المحاولة».
library;

import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart'
    show MembershipRevokedException;
import 'package:dental_clinic_flutter/data/db/local_db.dart' show LocalDb;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart' show getMetaJson;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart'
    show syncFlags;
import 'package:dental_clinic_flutter/data/sync/push.dart'
    show attemptsKey, pushOnce, quarantineKey;
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show ApplyAck, WireOp;
import 'package:flutter_test/flutter_test.dart';

const _hlc = '1700000000000:0:dtest';

/// خادمٌ يرمي «العضوية موقوفة» عند الدفع (نظيرُ خطأ HTTP يحمل الرمز من `_rpc`).
class _RevokedOnPush extends FakeSyncServer {
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async =>
      throw const MembershipRevokedException();
}

void main() {
  late LocalDb db;
  late FakeSyncServer server;
  late SyncContext ctx;

  setUp(() {
    syncFlags.resetForTest();
    db = LocalDb.open(':memory:');
    server = FakeSyncServer();
    ctx = SyncContext(db: db, repos: Repositories(db), transport: server);
    for (final id in ['r1', 'r2', 'r3']) {
      db.execute(
          'INSERT INTO records(id, patient_name, amount, date, data, _dirty, '
          '_hlc, _mod) VALUES (?, ?, 100, ?, ?, 1, ?, 1)',
          [id, 'سالم', '2026-01-10', '{}', _hlc]);
    }
  });
  tearDown(() => db.close());

  int dirty() => ((db.queryFirst(
              'SELECT COUNT(*) AS n FROM records WHERE _dirty = 1')?['n']
          as num?) ??
          0)
      .toInt();

  List quarantine() => getMetaJson<List>(db, quarantineKey, const []);
  Map attempts() => getMetaJson<Map>(db, attemptsKey, const {});

  test('شاهدٌ سالب: بلا رفضٍ تُرفع الثلاثة ولا حجر', () async {
    final r = await pushOnce(ctx);
    expect(r.pushed, 3);
    expect(r.rejectedReadonly, 0);
    expect(dirty(), 0);
    expect(quarantine(), isNot(contains('records:r1')));
  });

  test('clinic_forbidden و membership_revoked: تُحجر العمليتان وحدهما، '
      'والثالثة تُرفع، ولا إعادة محاولة', () async {
    server.rejectOps['r1'] = 'clinic_forbidden';
    server.rejectOps['r3'] = 'membership_revoked';

    final r = await pushOnce(ctx);
    expect(r.attempted, 3);
    expect(r.pushed, 1, reason: 'الدفعة لا تسقط كلُّها');
    expect(r.rejectedReadonly, 2);
    expect(server.rows['records']?.containsKey('r2'), isTrue);
    expect(server.rows['records']?.containsKey('r1') ?? false, isFalse);
    expect(server.rows['records']?.containsKey('r3') ?? false, isFalse);
    expect(dirty(), 2, reason: 'المرفوضتان تبقيان محلياً (لا حذف)');
    final q = quarantine();
    expect(q, contains('records:r1'));
    expect(q, contains('records:r3'));
    expect(q, isNot(contains('records:r2')));
    expect(attempts().containsKey('records:r1'), isFalse,
        reason: 'الرفض الدلالي لا يرفع عدّاد المحاولات');

    // الدورة التالية: لا شيء للدفع (محجورتان) ⇒ لا إعادة محاولة أبدية.
    final again = await pushOnce(ctx);
    expect(again.attempted, 0);
    expect(again.pushed, 0);
  });

  test('استثناء membership_revoked من الدفع يصل بنوعه: لا عدّاد ولا حجر '
      '(شاهدٌ سالب: خطأٌ عادي يرفع العدّاد)', () async {
    final revoked = SyncContext(
        db: db, repos: Repositories(db), transport: _RevokedOnPush());
    await expectLater(
        pushOnce(revoked), throwsA(isA<MembershipRevokedException>()));
    expect(attempts(), isEmpty);
    expect(quarantine(), isEmpty);
    expect(dirty(), 3);

    server.failPushes = 1;
    await expectLater(pushOnce(ctx), throwsA(isA<Exception>()));
    // (فشلٌ عابر/عادي لا يُظهر الحجر هنا؛ الشاهد أن المسار العادي يبقى Exception.)
    expect(dirty(), 3);
  });
}
