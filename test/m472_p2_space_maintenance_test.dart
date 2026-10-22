/// م472/P2-وصل → P7 — **الإخلاءُ الآمنُ والاسترجاع** (الضمانُ الذي يمنع اختفاءَ مريض).
///
/// ## الجذرُ المقيس
/// الإخلاءُ يمحو صفوفاً باردة، وقائمةُ العيادة تُبنى من `clinicOrderRows`
/// (كلِّ الصفوف). فمريضٌ كلُّ سجلّه قديمٌ بلا دَين **يختفي من القائمة** —
/// قِيس فعلاً في مِسبارٍ تشخيصيّ. فهذا الملفُّ يثبت أن **الحرس** يمنع ذلك.
///
/// P7: الإخلاءُ صار `evictLocalWindow` (البرودةُ بتاريخ السجل · المفتاحُ من
/// `app.config` الحقيقي · بعد مزامنةٍ مكتملة). الشواهدُ هنا هي شواهدُ م472
/// نفسُها مُنقولةً إلى المسار الجديد؛ وقواعدُ P7 الكاملة في
/// `p7_local_window_eviction_test.dart`.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show archiveHorizonKey;
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm164_sync_device.dart' show FakeServerBundle;

/// «اليوم» ثابتٌ للاختبار (لا حساسيةَ لانقلاب اليوم/الشهر): النافذةُ 6 أشهر
/// ⇒ البدايةُ 2026-04-01، وكلُّ ما قبلها بارد.
final DateTime _now = DateTime(2026, 10, 15, 12);

void _rec(
  Repositories r,
  LocalDb db, {
  required String id,
  required String name,
  String clinic = 'ع',
  String phone = '0900',
  String date = '2024-01-10',
  Object? activityAt,
  int dirty = 0,
}) {
  r.records.upsertLocal({
    'id': id,
    'name': name,
    'phone': phone,
    'clinic': clinic,
    'date': date,
    'service': 'كشف',
    'amount': 100,
    '_activityAt': ?activityAt,
  });
  // نظيفٌ ويملكه الخادم (`server_seq`) — شرطا الأهلية.
  db.db.execute(
    'UPDATE records SET _dirty = ?, server_seq = 1 WHERE id = ?',
    [dirty, id],
  );
}

void _enable(Repositories r) =>
    r.settings.set('app.config', {...r.settings.assembledConfig(), 'localEvict': true});

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m472_space_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
    ctx = SyncContext(db: db, repos: repos, transport: FakeSyncServer());
    _enable(repos);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<EvictReport> evict() =>
      evictLocalWindow(ctx, syncedThisSession: true, now: _now);

  Set<String> namesOf(String clinic) =>
      repos.patients.clinicOrderRows(clinic).map((r) => r.name).toSet();

  group('🔴 حرسُ البقاء — مريضٌ قديمٌ لا يختفي من القائمة', () {
    test('سجلٌّ وحيدٌ قديمٌ بلا دَين ⇒ يبقى في القائمة', () async {
      _rec(repos, db, id: 'a1', name: 'مريض قديم', phone: '0900');
      _rec(repos, db, id: 'n1', name: 'مريض حديث', phone: '0901',
          date: '2026-09-01');
      expect(namesOf('ع'), {'مريض قديم', 'مريض حديث'});

      final rep = await evict();
      expect(rep.stopped, '');
      expect(namesOf('ع'), {'مريض قديم', 'مريض حديث'},
          reason: '🔴 اختفى مريضٌ من القائمة — عطلُ عرضٍ صامت');
      expect(rep.perTable['records'], 0, reason: 'الوحيدُ محفوظ');
    });

    test('ثلاثةُ سجلاتٍ قديمةٍ لنفس (اسم،عيادة،هاتف) ⇒ يبقى الأحدثُ فقط',
        () async {
      _rec(repos, db, id: 'r1', name: 'س', date: '2023-01-01', activityAt: 1000);
      _rec(repos, db, id: 'r2', name: 'س', date: '2023-06-01', activityAt: 2000);
      _rec(repos, db, id: 'r3', name: 'س', date: '2023-12-01', activityAt: 3000);
      final rep = await evict();
      expect(rep.perTable['records'], 2, reason: 'أُخلي الأقدمُ وحدَه');
      expect(namesOf('ع'), {'س'});
      final left = db
          .query("SELECT json_extract(data,'\$._activityAt') a FROM records "
              "WHERE _deleted=0")
          .map((r) => r['a'])
          .toList();
      expect(left, [3000]);
    });
  });

  group('🔴 الهويةُ (مجموعةُ الهواتف) محفوظة', () {
    test('هاتفان قديمان لنفس الاسم ⇒ يبقى لكلِّ هاتفٍ صفٌّ', () async {
      _rec(repos, db, id: 'p1', name: 'توأم', phone: '0900');
      _rec(repos, db, id: 'p2', name: 'توأم', phone: '0901');
      await evict();
      final phones = db
          .query("SELECT DISTINCT json_extract(data,'\$.phone') ph FROM records "
              'WHERE _deleted=0')
          .map((r) => '${r['ph']}')
          .toSet();
      expect(phones, {'0900', '0901'},
          reason: '🔴 ضاع هاتفٌ ⇒ ينقلب قرارُ انقسام الهوية (م90)');
    });
  });

  group('الأمانُ — المالُ والهويةُ لا تُمسّان', () {
    test('دَينٌ ومريضٌ قديمان نظيفان ⇒ كاملان', () async {
      repos.debts.upsertLocal({
        'id': 'd1',
        'name': 'مدين',
        'phone': '0900',
        'date': '2023-01-01',
        'total_amount': 500,
        'paid_amount': 0,
      });
      repos.patients.upsertLocal({
        'id': 'pt1',
        'patient_id': 'pt1',
        'name': 'مريض م',
        'phone': '0900',
      });
      db.db.execute('UPDATE debts SET _mod = 1, _dirty = 0, server_seq = 1');
      db.db.execute('UPDATE patients SET _mod = 1, _dirty = 0, server_seq = 1');
      await evict();
      expect(
          (db
                  .query("SELECT COUNT(*) c FROM debts WHERE _deleted=0")
                  .first['c'] as num)
              .toInt(),
          1);
      expect(
          (db
                  .query("SELECT COUNT(*) c FROM patients WHERE _deleted=0")
                  .first['c'] as num)
              .toInt(),
          1);
    });
  });

  group('التوقّفُ الذاتيُّ والمعاينة', () {
    test('أفقُ الأرشيف تقدّم ⇒ صفرٌ وتوقّفٌ ذاتيّ', () async {
      _rec(repos, db, id: 'x0', name: 'س', date: '2023-01-01');
      _rec(repos, db, id: 'x1', name: 'س', date: '2023-02-01', activityAt: 9);
      db.db.execute(
          "INSERT OR REPLACE INTO sync_meta(key,value) VALUES ('$archiveHorizonKey','999')");
      final rep = await evict();
      expect(rep.freed, 0);
      expect(rep.stopped, 'horizon');
    });

    test('المفتاحُ مطفأٌ ⇒ صفر', () async {
      _rec(repos, db, id: 'x0', name: 'س', date: '2023-01-01');
      _rec(repos, db, id: 'x2', name: 'س', date: '2023-02-01', activityAt: 9);
      repos.settings.set('app.config',
          {...repos.settings.assembledConfig(), 'localEvict': false});
      final rep = await evict();
      expect(rep.freed, 0);
      expect(rep.stopped, 'disabled');
    });

    test('المعاينةُ غيرُ مُدمِّرة', () {
      _rec(repos, db, id: 'x0', name: 'س', date: '2023-01-01');
      _rec(repos, db, id: 'x3', name: 'س', date: '2023-02-01', activityAt: 9);
      final before =
          (db.query('SELECT COUNT(*) c FROM records').first['c'] as num).toInt();
      final pv = previewLocalWindow(db, now: _now);
      expect(pv['records'], greaterThan(0));
      final after =
          (db.query('SELECT COUNT(*) c FROM records').first['c'] as num).toInt();
      expect(after, before, reason: 'المعاينةُ قراءةٌ لا حذف');
    });
  });

  group('الاسترجاع — ما أُخلي يعود', () {
    test('إخلاءٌ ثم استرجاعٌ من الخادم يُعيد الصفوف', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // نزرع على الجهاز A ونرفع للخادم (نظيفةٌ بعد الرفع ⇒ قابلةٌ للإخلاء).
      for (final (id, d, a) in [
        ('k1', '2023-02-05', 10),
        ('k2', '2023-02-20', 20),
        ('k3', '2023-02-25', 30),
      ]) {
        b.a.repos.records.upsertLocal({
          'id': id,
          'name': 'م',
          'phone': '0900',
          'clinic': 'ع',
          'date': d,
          'service': 'كشف',
          'amount': 100,
          '_activityAt': a,
        });
      }
      _enable(b.a.repos);
      for (var i = 0; i < 200; i++) {
        await b.a.engine.runCycle('push');
        if (b.a.engine.getEngineStatus().pending == 0) break;
      }
      final before = (b.a.db.query('SELECT COUNT(*) c FROM records').first['c']
              as num)
          .toInt();

      final rep =
          await evictLocalWindow(b.a.ctx, syncedThisSession: true, now: _now);
      expect(rep.freed, greaterThan(0));
      final idx = evictedIndex(b.a.db);
      expect(idx, isNotEmpty, reason: 'سُجّل شهرٌ للاسترجاع');
      final evicted = (b.a.db.query('SELECT COUNT(*) c FROM records').first['c']
              as num)
          .toInt();
      expect(evicted, lessThan(before));

      final n = await restoreAllEvicted(
        ctx: b.a.ctx,
        transport: b.server,
      );
      expect(n, greaterThan(0), reason: 'استُرجع شيءٌ فعلاً');
      final restored = (b.a.db.query('SELECT COUNT(*) c FROM records').first['c']
              as num)
          .toInt();
      expect(restored, before, reason: '🔴 عاد كلُّ ما أُخلي — صفرُ ضياع');
      expect(evictedIndex(b.a.db), isEmpty, reason: 'الفهرسُ أُفرغ بعد النجاح');
    });
  });
}
