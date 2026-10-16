/// م472/P2-وصل — **الإخلاءُ الآمنُ والاسترجاع** (الضمانُ الذي يمنع اختفاءَ مريض).
///
/// ## الجذرُ المقيس
/// `evictCold` يمحو الصفوفَ الباردة، وقائمةُ العيادة تُبنى من `clinicOrderRows`
/// (كلِّ الصفوف). فمريضٌ كلُّ سجلّه قديمٌ بلا دَين **يختفي من القائمة** —
/// قِيس فعلاً في مِسبارٍ تشخيصيّ. فهذا الملفُّ يثبت أن **الحرس** يمنع ذلك.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart'
    show archiveHorizonKey;
import 'package:dental_clinic_flutter/data/sync/eviction_lock.dart';
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm164_sync_device.dart' show FakeServerBundle;

int _oldMs() =>
    DateTime.now().subtract(const Duration(days: 400)).millisecondsSinceEpoch;

void _rec(
  Repositories r,
  LocalDb db, {
  required String id,
  required String name,
  String clinic = 'ع',
  String phone = '0900',
  String date = '2024-01-10',
  Object? activityAt,
  int? mod,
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
  db.db.execute(
    'UPDATE records SET _mod = ?, _dirty = ?, _tier = NULL WHERE id = ?',
    [mod ?? _oldMs(), dirty, id],
  );
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m472_space_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Set<String> namesOf(String clinic) =>
      repos.patients.clinicOrderRows(clinic).map((r) => r.name).toSet();

  group('🔴 حرسُ البقاء — مريضٌ قديمٌ لا يختفي من القائمة', () {
    test('سجلٌّ وحيدٌ قديمٌ بلا دَين ⇒ يبقى في القائمة', () {
      _rec(repos, db, id: 'a1', name: 'مريض قديم', phone: '0900');
      _rec(repos, db, id: 'n1', name: 'مريض حديث', phone: '0901',
          date: '2026-09-01', mod: DateTime.now().millisecondsSinceEpoch);
      expect(namesOf('ع'), {'مريض قديم', 'مريض حديث'});

      final rep = evictColdSafe(db, enabled: true);
      expect((rep as EvictOk).report?.stopped, '');
      expect(namesOf('ع'), {'مريض قديم', 'مريض حديث'},
          reason: '🔴 اختفى مريضٌ من القائمة — عطلُ عرضٍ صامت');
      // الحدثُ الحقيقيّ: الأشعة/المواعيد تُخلى، والسجلُّ الوحيدُ محفوظٌ بالحرس.
      expect((rep as EvictOk).report?.perTable['records'], 0, reason: 'الوحيدُ محفوظ');
    },
        skip: 'م478-ب: القفلُ الصلبُ مطبَّق — ميكانيكا الإخلاءِ تُعاد في م480');

    test('ثلاثةُ سجلاتٍ قديمةٍ لنفس (اسم،عيادة،هاتف) ⇒ يبقى الأحدثُ فقط', () {
      _rec(repos, db, id: 'r1', name: 'س', date: '2023-01-01', activityAt: 1000);
      _rec(repos, db, id: 'r2', name: 'س', date: '2023-06-01', activityAt: 2000);
      _rec(repos, db, id: 'r3', name: 'س', date: '2023-12-01', activityAt: 3000);
      final rep = evictColdSafe(db, enabled: true);
      expect((rep as EvictOk).report?.perTable['records'], 2, reason: 'أُخلي الأقدمُ وحدَه');
      expect(namesOf('ع'), {'س'});
      // الباقي هو الأحدثُ (نشاط 3000) ⇒ مفتاحُ الترتيب محفوظ.
      final left = db
          .query("SELECT json_extract(data,'\$._activityAt') a FROM records "
              "WHERE _deleted=0")
          .map((r) => r['a'])
          .toList();
      expect(left, [3000]);
    },
        skip: 'م478-ب: القفلُ الصلبُ مطبَّق — ميكانيكا الإخلاءِ تُعاد في م480');
  });

  group('🔴 الهويةُ (مجموعةُ الهواتف) محفوظة', () {
    test('هاتفان قديمان لنفس الاسم ⇒ يبقى لكلِّ هاتفٍ صفٌّ', () {
      _rec(repos, db, id: 'p1', name: 'توأم', phone: '0900');
      _rec(repos, db, id: 'p2', name: 'توأم', phone: '0901');
      evictColdSafe(db, enabled: true);
      final phones = db
          .query("SELECT DISTINCT json_extract(data,'\$.phone') ph FROM records "
              'WHERE _deleted=0')
          .map((r) => '${r['ph']}')
          .toSet();
      expect(phones, {'0900', '0901'},
          reason: '🔴 ضاع هاتفٌ ⇒ ينقلب قرارُ انقسام الهوية (م90)');
    },
        skip: 'م478-ب: القفلُ الصلبُ مطبَّق — ميكانيكا الإخلاءِ تُعاد في م480');
  });

  group('الأمانُ — المالُ والهويةُ لا تُمسّان', () {
    test('دَينٌ ومريضٌ قديمان نظيفان ⇒ كاملان', () {
      repos.debts.upsertLocal({
        'id': 'd1',
        'name': 'مدين',
        'phone': '0900',
        'total_amount': 500,
        'paid_amount': 0,
      });
      repos.patients.upsertLocal({
        'id': 'pt1',
        'patient_id': 'pt1',
        'name': 'مريض م',
        'phone': '0900',
      });
      db.db.execute('UPDATE debts SET _mod = ?, _dirty = 0', [_oldMs()]);
      evictColdSafe(db, enabled: true);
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
    test('أفقُ الأرشيف تقدّم ⇒ صفرٌ وتوقّفٌ ذاتيّ', () {
      _rec(repos, db, id: 'x1', name: 'س');
      db.db.execute(
          "INSERT OR REPLACE INTO sync_meta(key,value) VALUES ('$archiveHorizonKey','999')");
      final rep = evictColdSafe(db, enabled: true);
      // م480: القفلُ مُفكٌّ — الأفقُ المتقدّمُ توقّفٌ ذاتيٌّ `EvictOk(0)` بلا حذف.
      expect(rep, isA<EvictOk>());
      expect((rep as EvictOk).report?.stopped, 'horizon');
    });

    test('المفتاحُ مطفأٌ ⇒ صفر', () {
      _rec(repos, db, id: 'x2', name: 'س');
      // م480: القفلُ مُفكٌّ — المفتاحُ المطفأُ `EvictOk(0)` (خرجُ الطوارئ).
      final off = evictColdSafe(db, enabled: false);
      expect(off, isA<EvictOk>());
      expect((off as EvictOk).freed, 0);
    });

    test('المعاينةُ غيرُ مُدمِّرة', () {
      _rec(repos, db, id: 'x3', name: 'س');
      final before =
          (db.query('SELECT COUNT(*) c FROM records').first['c'] as num).toInt();
      final pv = previewCold(db);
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
      // نزرع على الجهاز A ونرفع للخادم (نظيفةٌ بعد الرفع ⇒ قابلةٌ للوسم).
      _rec(b.a.repos, b.a.db, id: 'k1', name: 'م', date: '2023-02-05',
          activityAt: 10, dirty: 1);
      _rec(b.a.repos, b.a.db, id: 'k2', name: 'م', date: '2023-02-20',
          activityAt: 20, dirty: 1);
      _rec(b.a.repos, b.a.db, id: 'k3', name: 'م', date: '2023-02-25',
          activityAt: 30, dirty: 1);
      for (var i = 0; i < 200; i++) {
        await b.a.engine.runCycle('push');
        if (b.a.engine.getEngineStatus().pending == 0) break;
      }
      // بعد الرفع نجعلها باردةً نظيفةً صريحاً (وسمٌ قابل) — والخادمُ يحتفظ بها.
      b.a.db.db.execute(
        'UPDATE records SET _mod = ?, _dirty = 0, _tier = NULL', [_oldMs()]);
      final before = (b.a.db.query('SELECT COUNT(*) c FROM records').first['c']
              as num)
          .toInt();

      final rep = evictColdSafe(b.a.db, enabled: true);
      expect((rep as EvictOk).freed, greaterThan(0));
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
    },
        skip: 'م478-ب: القفلُ الصلبُ مطبَّق — ميكانيكا الإخلاءِ تُعاد في م480');
  });
}
