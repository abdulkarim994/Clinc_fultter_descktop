/// اختبارات المرحلة 2 (م-خروج آمن) — قرار المالك 2026-10-22:
/// **الخروج وتبديل الحساب ممنوعان ما دامت على الجهاز تغييرات لم تُرفع.**
///
///   أ) المسح الكامل يزيل كل جداول الحساب (مكتشفةً من المخطط الحيّ) وفهارس
///      البحث وملفات الصور والصادرات والمؤقتات — ويُبقي هوية الجهاز.
///   ب) معلّقٌ واحد يمنع المسح ولا يُحذف شيء (شاهدٌ سالب: بلا البوابة يُحذف).
///   ج) تبديل الحساب فوق معلّقٍ لحسابٍ سابق يُرفض بلا مسح.
///   د) مسحٌ انقطع يُستأنف بالعلامة — مباشرةً وعند الإقلاع التالي.
///   هـ) إقرار دفعٍ/صفحة سحبٍ متأخرة بعد تغيّر حقبة الحساب تُسقَط.
library;

import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart' show LocalDb;
import 'package:dental_clinic_flutter/data/db/schema_sql.dart'
    show expectedTables;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/account_epoch.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart'
    show getMetaValue, setMetaJson, setMetaValue;
import 'package:dental_clinic_flutter/data/sync/entities.dart'
    show syncEntities;
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show cursorKey, pullOnce;
import 'package:dental_clinic_flutter/data/sync/push.dart'
    show attemptsKey, pushOnce, quarantineKey;
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:dental_clinic_flutter/features/auth/onboarding_service.dart'
    show lastUid, setLastUid;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// ختم HLC ثابت (قيمةٌ لا ساعة حائط — لا يعتمد الاختبار على الزمن).
const _hlc = '1700000000000:0:dtest';

int _count(LocalDb db, String table) =>
    ((db.queryFirst('SELECT COUNT(*) AS n FROM "$table"')?['n'] as num?) ?? 0)
        .toInt();

String? _meta(LocalDb db, String key) =>
    db.queryFirst('SELECT value FROM metadata WHERE key = ?', [key])?['value']
        as String?;

void _setMeta(LocalDb db, String key, String value) => db.execute(
    'INSERT OR REPLACE INTO metadata(key, value) VALUES (?, ?)', [key, value]);

bool _tableExists(LocalDb db, String name) =>
    db.queryFirst(
        "SELECT 1 AS x FROM sqlite_master WHERE type = 'table' AND name = ?",
        [name]) !=
    null;

/// حسابٌ **نظيف** (كل شيء مرفوع) في كل جداول الحساب + مفاتيح metadata.
void _seedCleanAccount(LocalDb db) {
  db.execute("INSERT INTO patients(id, name, _dirty) VALUES ('p1', 'أحمد علي', 0)");
  db.execute("INSERT INTO records(id, patient_name, amount, data, _dirty, "
      "owner_uid) VALUES ('r1', 'أحمد علي', 100, '{}', 0, 'acc-A')");
  db.execute("INSERT INTO appointments(id, patient_name, _dirty) "
      "VALUES ('a1', 'أحمد علي', 0)");
  db.execute("INSERT INTO debts(id, patient_name, _dirty) "
      "VALUES ('d1', 'أحمد علي', 0)");
  db.execute("INSERT INTO xrays(id, patient_name, file_key, upload_status, "
      "_dirty) VALUES ('x1', 'أحمد علي', 'k1', 'uploaded', 0)");
  db.execute("INSERT INTO prosthetics(id, patient_name, _dirty) "
      "VALUES ('pr1', 'أحمد علي', 0)");
  db.execute("INSERT INTO settings(id, value, _dirty) "
      "VALUES ('app.config', '{}', 0)");
  db.execute("INSERT INTO queue_patients(id, patient_name, _dirty) "
      "VALUES ('q1', 'أحمد علي', 0)");
  db.execute("INSERT INTO employees(id, name, _dirty) VALUES ('e1', 'موظف', 0)");
  db.execute("INSERT INTO expenses(id, amount, _dirty) VALUES ('ex1', 50, 0)");
  db.execute("INSERT INTO sync_queue(action, table_name) "
      "VALUES ('upsert', 'records')");
  db.execute("INSERT INTO pending_uploads(id, file_key, status) "
      "VALUES ('u1', 'k1', 'uploaded')");
  db.execute("INSERT OR REPLACE INTO sync_meta(key, value) "
      "VALUES ('sync.cursor.txid', '42')");
  db.execute("INSERT INTO conflict_log(entity, entity_id) "
      "VALUES ('records', 'r1')");
  db.execute("INSERT INTO audit_events(id, at, action) "
      "VALUES ('ev1', 1, 'login')");
  db.execute("INSERT INTO merge_log(id, from_name, into_name) "
      "VALUES ('m1', 'أ', 'ب')");
  _setMeta(db, 'dental_theme', 'dark');
  _setMeta(db, 'dental_font_size', '1.2');
  _setMeta(db, 'dental_lang', 'ar');
  _setMeta(db, 'dental_last_uid', 'acc-A');
  _setMeta(db, 'license.cache', '{}');
  _setMeta(db, 'dental_setup_complete:acc-A', '1');
  _setMeta(db, 'local_auth_session', 'x');
}

void _seedAccountDirs(String dir) {
  for (final sub in kAccountDirs) {
    File(p.join(dir, sub, 'أحمد علي.bin'))
      ..createSync(recursive: true)
      ..writeAsStringSync('x');
  }
}

/// خادمٌ مزيّف يحبس الردّ حتى يُفتح البوّاب — لمحاكاة «ردٍّ متأخر».
class _GatedServer extends FakeSyncServer {
  int uploads = 0;
  int pulls = 0;
  bool skipAck = false;
  PullPage? concurrentPage;
  Completer<void>? pushStarted;
  Completer<void>? pushGate;
  Completer<void>? pullGate;

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    uploads++;
    if (pushStarted?.isCompleted == false) pushStarted!.complete();
    final g = pushGate;
    if (g != null) await g.future;
    if (skipAck) return [];
    return super.applyChanges(ops);
  }

  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    pulls++;
    if (concurrentPage != null) return concurrentPage!;
    final g = pullGate;
    if (g != null) await g.future;
    return super.pullChanges(
      lower: lower,
      pageTxid: pageTxid,
      pageSeq: pageSeq,
      upto: upto,
      limit: limit,
    );
  }
}

void _insertDirtyRecord(LocalDb db, String id, {String? owner}) {
  db.execute(
    'INSERT INTO records(id, patient_name, amount, date, data, _dirty, _hlc, '
    '_mod, owner_uid) VALUES (?, ?, 250, ?, ?, 1, ?, 1, ?)',
    [id, 'سالم', '2026-01-10', '{}', _hlc, owner],
  );
}

/// «كل شيء رُفع»: يمسح علم الاتساخ في كل الكيانات المتزامنة (يُحاكي دورة
/// مزامنةٍ ناجحة بلا شبكة).
void _markAllClean(LocalDb db) {
  for (final t in syncEntities) {
    try {
      db.execute('UPDATE "$t" SET _dirty = 0');
    } catch (_) {/* جدول بلا العمود */}
  }
}

void main() {
  group('أ/ب/د — المنظّف المحايد (قاعدة + مجلد)', () {
    late LocalDb db;
    late Directory dir;

    setUp(() {
      db = LocalDb.open(':memory:');
      dir = Directory.systemTemp.createTempSync('p2_wipe_');
    });
    tearDown(() {
      db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('المسح يزيل كل جداول الحساب وفهارس البحث وملفاته، ويُبقي هوية الجهاز',
        () {
      _seedCleanAccount(db);
      _seedAccountDirs(dir.path);
      File(p.join(dir.path, 'device_id')).writeAsStringSync(db.deviceId);
      File(p.join(dir.path, 'cloud_config.json')).writeAsStringSync('{}');
      final deviceBefore = _meta(db, 'device_id');
      expect(deviceBefore, isNotNull);
      expect(countAccountPending(db).isClean, isTrue);

      final tables = accountTablesOf(db);
      // التغطية: كل جداول المخطط (عدا metadata) + الجداول التي فاتت المسح
      // القديم مكتشفةٌ تلقائياً.
      for (final t in [
        ...expectedTables.where((t) => t != 'metadata'),
        'audit_events',
        'merge_log',
      ]) {
        expect(tables, contains(t), reason: 'جدول حساب غير مشمول: $t');
      }
      expect(tables, isNot(contains('metadata')));
      final hasFts = _tableExists(db, 'patients_fts');
      if (hasFts) {
        expect(tables, contains('patients_fts'));
        expect(tables.any((t) => t.startsWith('patients_fts_')), isFalse,
            reason: 'جداول الظلّ لا تُحذف مباشرةً (تُفسد الفهرس)');
        expect(_count(db, 'patients_fts'), greaterThan(0));
      }

      final r = wipeAccountLocalData(db, dataDir: dir.path);

      expect(r.blocked, isFalse);
      expect(r.clean, isTrue, reason: '${r.errors}');
      for (final t in tables) {
        expect(_count(db, t), 0, reason: 'بقيت صفوف في $t');
      }
      if (hasFts) expect(_count(db, 'patients_fts'), 0);
      if (_tableExists(db, 'patients_tri')) {
        expect(_count(db, 'patients_tri'), 0);
      }
      // هوية الجهاز وتفضيلات العرض تبقى؛ كل ما يخص الحساب يزول.
      expect(_meta(db, 'device_id'), deviceBefore);
      expect(db.deviceId, deviceBefore);
      expect(_meta(db, 'dental_theme'), 'dark');
      expect(_meta(db, 'dental_font_size'), '1.2');
      expect(_meta(db, 'dental_lang'), 'ar');
      expect(_meta(db, 'dental_last_uid'), isNull);
      expect(_meta(db, 'license.cache'), isNull);
      expect(_meta(db, 'dental_setup_complete:acc-A'), isNull);
      expect(_meta(db, 'local_auth_session'), isNull);
      expect(hasPendingAccountWipe(db), isFalse, reason: 'العلامة أُزيلت');
      // الملفات: مجلدات الحساب زالت، والملف الجانبي وإعداد السحابة باقيان.
      for (final sub in kAccountDirs) {
        expect(Directory(p.join(dir.path, sub)).existsSync(), isFalse,
            reason: 'بقي مجلد $sub');
      }
      expect(File(p.join(dir.path, 'device_id')).existsSync(), isTrue);
      expect(File(p.join(dir.path, 'cloud_config.json')).existsSync(), isTrue);
    });

    test('تعديلٌ لم يُرفع يمنع المسح ولا يُحذف شيء — '
        'وشاهدٌ سالب: بلا البوابة يضيع التعديل', () {
      _seedCleanAccount(db);
      _seedAccountDirs(dir.path);
      _insertDirtyRecord(db, 'r_dirty', owner: 'acc-A');

      final pending = countAccountPending(db);
      expect(pending.dirty, 1);
      expect(pending.isClean, isFalse);

      final r = wipeAccountLocalData(db, dataDir: dir.path);
      expect(r.blocked, isTrue);
      expect(r.pending.dirty, 1);
      expect(_count(db, 'records'), 2, reason: 'لم يُحذف أي سجل');
      expect(_count(db, 'patients'), 1);
      expect(_meta(db, 'dental_last_uid'), 'acc-A');
      expect(hasPendingAccountWipe(db), isFalse,
          reason: 'لا علامة مسح لمسحٍ مرفوض');
      expect(Directory(p.join(dir.path, 'xray_images')).existsSync(), isTrue);

      // الشاهد السالب: الدالة نفسها بلا البوابة تمحو التعديل غير المرفوع —
      // أي أن البوابة وحدها هي ما يحميه.
      final unguarded =
          wipeAccountLocalData(db, dataDir: dir.path, requireClean: false);
      expect(unguarded.blocked, isFalse);
      expect(_count(db, 'records'), 0);
    });

    test('العدّ يميّز المحجور والصور غير المرفوعة، والرسالة تحمل الأعداد', () {
      _insertDirtyRecord(db, 'r_q');
      _insertDirtyRecord(db, 'r_live');
      setMetaJson(db, quarantineKey, ['records:r_q']);
      db.execute("INSERT INTO xrays(id, patient_name, file_key, upload_status, "
          "_dirty) VALUES ('x_pending', 'سالم', 'k9', 'pending', 0)");

      final pc = countAccountPending(db);
      expect(pc.dirty, 1);
      expect(pc.quarantined, 1);
      expect(pc.uploads, 1);
      expect(pc.total, 3);
      final msg = logoutBlockedMessageAr(pc);
      expect(msg, contains('لم يتم تسجيل الخروج'));
      expect(msg, contains('1 تعديل'));
      expect(msg, contains('متوقفة'));
      expect(msg, contains('صورة أشعة'));
      expect(wipeAccountLocalData(db, dataDir: dir.path).blocked, isTrue);
    });

    test('مسحٌ انقطع (العلامة كُتبت ولم يُمسح شيء) يُستأنف بالعلامة', () {
      _seedCleanAccount(db);
      _seedAccountDirs(dir.path);
      // محاكاة الانقطاع: العلامة كُتبت ثم «قُتلت العملية» قبل أي حذف.
      markAccountWipePending(db);
      expect(hasPendingAccountWipe(db), isTrue);
      expect(_count(db, 'records'), 1);

      final r = resumePendingAccountWipe(db, dataDir: dir.path);
      expect(r, isNotNull);
      expect(r!.clean, isTrue, reason: '${r.errors}');
      expect(_count(db, 'records'), 0);
      expect(_count(db, 'audit_events'), 0);
      expect(Directory(p.join(dir.path, 'xray_images')).existsSync(), isFalse);
      expect(hasPendingAccountWipe(db), isFalse);
      // لا علامة ⇒ لا عمل.
      expect(resumePendingAccountWipe(db, dataDir: dir.path), isNull);
    });

    test('علامةٌ فوق تعديلٍ غير مرفوع: لا يُحذف شيء وتُزال العلامة', () {
      _insertDirtyRecord(db, 'r_dirty');
      markAccountWipePending(db);
      final r = resumePendingAccountWipe(db, dataDir: dir.path);
      expect(r!.blocked, isTrue);
      expect(_count(db, 'records'), 1, reason: 'البيانات أولى من الإتمام');
      expect(hasPendingAccountWipe(db), isFalse);
    });
  });

  group('هـ — حقبة الحساب: الردود المتأخرة تُسقَط', () {
    test('إقرار دفعٍ متأخر بعد تغيّر الحقبة لا يكتب شيئاً '
        '(شاهد: بلا تغيّرها يُمسح _dirty)', () async {
      Future<int> runPush({required bool bumpMidway}) async {
        final db = LocalDb.open(':memory:');
        try {
          final server = _GatedServer()..pushGate = Completer<void>();
          final ctx =
              SyncContext(db: db, repos: Repositories(db), transport: server);
          _insertDirtyRecord(db, 'r1');
          final f = pushOnce(ctx);
          await Future<void>.delayed(Duration.zero);
          if (bumpMidway) bumpAccountEpoch(); // خروج/تبديل أثناء الانتظار
          server.pushGate!.complete();
          final res = await f;
          expect(server.rows['records']?.containsKey('r1'), isTrue,
              reason: 'الخادم استلم الدفعة في الحالتين');
          if (bumpMidway) {
            expect(res.pushed, 0);
            expect(getMetaValue(db, attemptsKey), isNull,
                reason: 'لا كتابة في sync_meta بعد انتهاء الحقبة');
          }
          final row =
              db.queryFirst("SELECT _dirty FROM records WHERE id = 'r1'");
          return ((row?['_dirty'] as num?) ?? -1).toInt();
        } finally {
          db.close();
        }
      }

      expect(await runPush(bumpMidway: false), 0,
          reason: 'الشاهد: الإقرار في حقبته يمسح علم الاتساخ');
      expect(await runPush(bumpMidway: true), 1,
          reason: 'الإقرار المتأخر أُسقط — لا كتابة على القاعدة');
    });

    test('صفحة سحبٍ متأخرة بعد تغيّر الحقبة لا تُدمج ولا تقدّم المؤشر', () async {
      final server = _GatedServer();
      final dbA = LocalDb.open(':memory:');
      final dbB = LocalDb.open(':memory:');
      addTearDown(dbA.close);
      addTearDown(dbB.close);
      // جهازٌ آخر يدفع صفّاً إلى الخادم.
      final ctxA =
          SyncContext(db: dbA, repos: Repositories(dbA), transport: server);
      _insertDirtyRecord(dbA, 'r9');
      await pushOnce(ctxA);
      expect(server.rows['records']?.containsKey('r9'), isTrue);

      final ctxB =
          SyncContext(db: dbB, repos: Repositories(dbB), transport: server);
      server.pullGate = Completer<void>();
      final f = pullOnce(ctxB);
      await Future<void>.delayed(Duration.zero);
      bumpAccountEpoch(); // الحساب خرج والصفحة في الطريق
      server.pullGate!.complete();
      final res = await f;
      expect(res.merged, 0);
      expect(_count(dbB, 'records'), 0, reason: 'لا صفّ لحسابٍ منتهٍ');
      expect(getMetaValue(dbB, cursorKey), isNull, reason: 'المؤشر لم يتقدّم');

      // الشاهد: سياقٌ من الحقبة الحاضرة يسحب الصفّ نفسه فعلاً.
      server.pullGate = null;
      final ctxB2 =
          SyncContext(db: dbB, repos: Repositories(dbB), transport: server);
      final res2 = await pullOnce(ctxB2);
      expect(res2.merged, 1);
      expect(_count(dbB, 'records'), 1);
    });
  });

  group('ج — المتحكّم (بوابة الوضع السحابي مفعّلة)', () {
    late Directory tmp;
    late ProviderContainer c;

    ProviderContainer makeContainer() => ProviderContainer(
          overrides: [
            dbDirProvider.overrideWithValue(tmp.path),
            accountPendingGateProvider.overrideWithValue(true),
          ],
        );

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('p2_ctl_');
      c = makeContainer();
    });
    tearDown(() {
      c.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('failed cleanup rolls back search and files and blocks the new account', () {
      final db = c.read(localDbProvider);
      final auth = c.read(authProvider.notifier);
      setLastUid(db, 'acc-A');
      _seedCleanAccount(db);
      final dir = Directory('${tmp.path}/xray_images')..createSync(recursive: true);
      final file = File('${dir.path}/test')..writeAsStringSync('synthetic');
      db.execute("""CREATE TRIGGER fail_cleanup BEFORE DELETE ON records
        BEGIN SELECT RAISE(ABORT, 'simulated storage failure'); END""");
      expect(() => auth.handleAccountSwitchForTest('acc-B'),
          throwsA(isA<AccountSwitchBlocked>()));
      expect(lastUid(db), 'acc-A');
      expect(hasPendingAccountWipe(db), isTrue);
      expect(file.existsSync(), isTrue);
      expect(_count(db, 'patients'), 1);
      for (final t in ['patients_fts', 'patients_tri']) {
        if (_tableExists(db, t)) expect(_count(db, t), 1);
      }
      db.execute('DROP TRIGGER fail_cleanup');
      auth.handleAccountSwitchForTest('acc-B');
      expect(lastUid(db), 'acc-B');
      expect(hasPendingAccountWipe(db), isFalse);
      expect(file.existsSync(), isFalse);
      expect(_count(db, 'patients'), 0);
      db.execute("INSERT INTO patients(id,name,_dirty) VALUES ('new','سارة',0)");
      for (final t in ['patients_fts', 'patients_tri']) {
        if (_tableExists(db, t)) {
          expect(db.queryFirst('SELECT pid FROM $t')!['pid'], 'new');
        }
      }
    });

    test('تبديل الحساب فوق تعديلٍ لم يُرفع: يُرفض بلا مسح؛ '
        'وبعد رفعه يمرّ ويمسح', () {
      final db = c.read(localDbProvider);
      setLastUid(db, 'acc-A');
      _insertDirtyRecord(db, 'r_a', owner: 'acc-A');

      expect(
        () => c.read(authProvider.notifier).handleAccountSwitchForTest('acc-B'),
        throwsA(isA<AccountSwitchBlocked>()
            .having((e) => e.pending.dirty, 'dirty', 1)
            .having((e) => '$e', 'message', contains('الحساب السابق'))),
      );
      expect(_count(db, 'records'), 1, reason: 'لم يُمسح شيء');
      expect(lastUid(db), 'acc-A');
      expect(hasPendingAccountWipe(db), isFalse);

      // الشاهد: الحالة نفسها بعد اكتمال الرفع ⇒ تبديلٌ ومسحٌ كامل.
      db.execute('UPDATE records SET _dirty = 0');
      c.read(authProvider.notifier).handleAccountSwitchForTest('acc-B');
      expect(_count(db, 'records'), 0);
      expect(lastUid(db), 'acc-B');
      expect(hasPendingAccountWipe(db), isFalse);
    });

    test('دخولٌ جديد فوق متسخةٍ مجهولة المصدر يُرفض ولا يُحذف شيء', () {
      final db = c.read(localDbProvider);
      expect(lastUid(db), isNull);
      _insertDirtyRecord(db, 'r_orphan');
      expect(
        () => c.read(authProvider.notifier).handleAccountSwitchForTest('acc-B'),
        throwsA(isA<AccountSwitchBlocked>()),
      );
      expect(_count(db, 'records'), 1);
      expect(lastUid(db), isNull);
    });

    test('clean logout skips sync and outstanding requests cannot authorize cleanup', () async {
      final server = _GatedServer()
        ..skipAck = true
        ..pushStarted = Completer<void>()
        ..pushGate = Completer<void>();
      c.dispose();
      c = ProviderContainer(overrides: [
        dbDirProvider.overrideWithValue(tmp.path),
        accountPendingGateProvider.overrideWithValue(true),
        transportProvider.overrideWithValue(server),
      ]);
      await c.read(authServiceProvider).register('a@clinic.ly', 'secret12');
      final auth = c.read(authProvider.notifier);
      await auth.login('a@clinic.ly', 'secret12', true);
      final db = c.read(localDbProvider);
      _markAllClean(db);
      expect((await auth.syncThenCountPending()).isClean, isTrue);
      expect(server.pulls, 0);
      expect(server.uploads, 0);

      _insertDirtyRecord(db, 'local', owner: db.getOwnerUid());
      c.read(onlineProvider.notifier).state = false;
      expect((await auth.syncThenCountPending()).dirty, 1);
      expect(server.uploads, 0);
      c.read(onlineProvider.notifier).state = true;
      // An unknown baseline must not trigger an unbounded pull or a blind write.
      expect((await auth.syncThenCountPending()).dirty, 1);
      expect(server.pulls, 0);
      expect(server.uploads, 0);
      setMetaValue(db, cursorKey, '1');
      server.concurrentPage = const PullPage(safe: 2, rows: [
        PullRow(entity: 'records', id: 'local', payload: {'amount': 350},
            deleted: false, txid: 1, serverSeq: 1),
      ]);
      expect((await auth.syncThenCountPending()).dirty, 1);
      expect(server.uploads, 0);
      expect(db.queryFirst("SELECT amount FROM records WHERE id='local'")?['amount'], 250);
      expect(getMetaValue(db, cursorKey), '1');
      server.concurrentPage = null;
      final attempt = auth.syncThenCountPending();
      await server.pushStarted!.future.timeout(const Duration(seconds: 2));
      expect((await auth.logoutAndWipe()).dirty, 1);
      expect(c.read(authProvider), isA<SignedIn>());
      server.pushGate!.complete();
      expect((await attempt).dirty, 1, reason: 'no server acknowledgment');
      expect(_count(db, 'records'), 1);
      expect(server.pulls, 2);
      server.skipAck = false;
      expect((await auth.syncThenCountPending()).isClean, isTrue);
      expect(server.uploads, 2);
      expect(server.pulls, 3);
      final exit = auth.logoutAndWipe();
      expect(identical(exit, auth.logoutAndWipe()), isTrue);
      expect((await exit).isClean, isTrue);
      expect(c.read(authProvider), isA<SignedOut>());
    });

    test('unconfirmed queued deletes and images independently prevent a wipe', () async {
      final db = c.read(localDbProvider);
      db.execute("INSERT INTO sync_queue(action,table_name,record_id) VALUES('delete','records','r')");
      db.execute("INSERT INTO pending_uploads(id,file_key) VALUES('p','file')");
      final controller = c.read(authProvider.notifier);
      final pending = await controller.logoutAndWipe();
      expect(pending.dirty, 1);
      expect(pending.uploads, 1);
      db.execute("UPDATE sync_queue SET status='done'");
      expect((await controller.logoutAndWipe()).uploads, 1);
      expect(_count(db, 'pending_uploads'), 1);
    });

    test('explicit offline logout isolates two accounts and restores only the returning actor', () async {
      const a = 'a@clinic.ly', b = 'b@clinic.ly';
      final service = c.read(authServiceProvider);
      await service.register(a, 'secret12');
      await service.register(b, 'secret12');
      final auth = c.read(authProvider.notifier);
      await auth.login(a, 'secret12', true);
      final uid = (c.read(authProvider) as SignedIn).user.uid;
      final db = c.read(localDbProvider);
      final fixtures = _meta(db, 'local_auth_accounts')!;
      _markAllClean(db);
      _insertDirtyRecord(db, 'first', owner: uid);
      setMetaJson(db, quarantineKey, ['records:first']);
      expect(await auth.signOutKeepingPending(c.read(authProvider)), isTrue);
      expect(c.read(authProvider), isA<SignedOut>());
      expect(db.getOwnerUid(), isNull);
      await auth.login(b, 'secret12', true);
      final other = (c.read(authProvider) as SignedIn).user.uid;
      expect(other, isNot(uid));
      expect(_count(db,'records'), 0);
      _markAllClean(db);
      _insertDirtyRecord(db, 'second', owner: other);
      expect(await auth.signOutKeepingPending(c.read(authProvider)), isTrue);
      // Local fake only. Cloud credentials are held outside the account DB.
      _setMeta(db, 'local_auth_accounts', fixtures);
      await auth.login(a, 'secret12', true);
      expect(db.getOwnerUid(), uid);
      expect(_count(db,'records'), 1);
      final r = db.queryFirst('SELECT * FROM records')!;
      expect(r['id'], 'first');
      expect(r['_dirty'], 1);
      expect(r['owner_uid'], uid);
      expect(getMetaValue(db,quarantineKey),'[]');
    });

    test('الخروج مع تعديلٍ معلّق ممنوع؛ ونظيفاً يمسح كل شيء ويُبقي device_id',
        () async {
      await c.read(authServiceProvider).register('a@clinic.ly', 'secret12');
      await c.read(authProvider.notifier).login('a@clinic.ly', 'secret12', true);
      final signed = c.read(authProvider);
      expect(signed, isA<SignedIn>());
      final uid = (signed as SignedIn).user.uid;
      final db = c.read(localDbProvider);
      final device = db.deviceId;
      _markAllClean(db);
      _insertDirtyRecord(db, 'r_live', owner: uid);
      _seedAccountDirs(tmp.path);

      final blocked = await c.read(authProvider.notifier).logoutAndWipe();
      expect(blocked.dirty, 1);
      expect(c.read(authProvider), isA<SignedIn>(), reason: 'لم يُخرَج');
      expect(_count(db, 'records'), 1, reason: 'لم يُحذف شيء');
      expect(Directory(p.join(tmp.path, 'xray_images')).existsSync(), isTrue);

      _markAllClean(db); // المزامنة أكملت الرفع
      final done = await c.read(authProvider.notifier).logoutAndWipe();
      expect(done.isClean, isTrue);
      expect(c.read(authProvider), isA<SignedOut>());
      expect(_count(db, 'records'), 0);
      expect(Directory(p.join(tmp.path, 'xray_images')).existsSync(), isFalse);
      expect(db.deviceId, device);
      expect(_meta(db, 'device_id'), device);
      expect(hasPendingAccountWipe(db), isFalse);
    });

    test('الإقلاع التالي يُتمّ المسح المنقطع قبل فتح بيانات الحساب', () async {
      await c.read(authServiceProvider).register('a@clinic.ly', 'secret12');
      await c.read(authProvider.notifier).login('a@clinic.ly', 'secret12', true);
      final db = c.read(localDbProvider);
      final device = db.deviceId;
      db.execute("INSERT INTO records(id, patient_name, amount, data, _dirty) "
          "VALUES ('r_old', 'سالم', 10, '{}', 0)");
      _seedAccountDirs(tmp.path);
      _markAllClean(db); // البوابة كانت نظيفة لحظة كتابة العلامة
      markAccountWipePending(db); // «قُتلت العملية» بعد كتابة العلامة
      c.dispose();

      c = makeContainer(); // إقلاعٌ جديد على المجلد نفسه
      expect(c.read(authProvider), isA<SignedOut>(),
          reason: 'لا تُستعاد جلسةٌ قصد صاحبها الخروج');
      final db2 = c.read(localDbProvider);
      expect(_count(db2, 'records'), 0);
      expect(hasPendingAccountWipe(db2), isFalse);
      expect(Directory(p.join(tmp.path, 'xray_images')).existsSync(), isFalse);
      expect(db2.deviceId, device, reason: 'هوية الجهاز نجت من المسح');
      // يُترك إغلاقُ جلسة المزوّد (غير المنتظَر) يكتمل قبل التفكيك.
      await Future<void>.delayed(Duration.zero);
    });
  });
}
