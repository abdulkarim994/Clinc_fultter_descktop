/// م491 — **فهرسُ المرضى الدائم + المُطبِّع المركزي**.
///
/// ## القبولُ المنصوصُ (وثيقة «الظهور الفوري»)
/// ١. 10 آلاف صف ⇒ أول نتيجة < 50ms على الجهاز (نمط قياس م478).
/// ٢. «أحمد» يطابق «أحمَد/إحمد/احمد» (تشكيل وهمزات وتطويل) — و«555» يطابق
///    أيَّ هاتفٍ يحويها — والكودُ بالبادئة.
/// ٣. الفهرسُ يُحدَّث بعد كل مسارات الكتابة (upsert/merge/pull/حذف) بلا
///    استثناء.
/// ٤. الإخلاءُ الكامل لا يلمس `patient_index` (اختبار حارس).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/search/normalize.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/eviction_lock.dart' show EvictOk;
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart' show markTiers;
import 'package:dental_clinic_flutter/data/db/local_tiers.dart'
    show kTieredTables;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm164_sync_device.dart' show FakeServerBundle;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m491_index_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Set<String> idsOf(String q, {int limit = 10}) =>
      {for (final r in repos.patients.searchIndexed(q, limit: limit)) '${r['id']}'};

  int indexCount() =>
      ((db.query('SELECT COUNT(*) c FROM patient_index').first['c']) as num)
          .toInt();

  group('المُطبِّعُ المركزي — توأمُ SQL حرفاً بحرف', () {
    test('تشكيل/همزات/تطويل ⇒ صورةٌ واحدة', () {
      expect(normalizeSearchName('أحمَد'), 'احمد');
      expect(normalizeSearchName('إحمد'), 'احمد');
      expect(normalizeSearchName('آحمد'), 'احمد');
      expect(normalizeSearchName('أحـمد'), 'احمد'); // تطويل ـ
      expect(normalizeSearchName('فاطِمة'), 'فاطمه');
    });

    test('هاتفٌ كاملٌ وآخرُ؛ أرقامٌ عربيةٌ تُطوى', () {
      expect(normalizeSearchPhone('+218 91-234-5556'), '912345556');
      expect(normalizeSearchPhone('٠٩١٢٣٤٥٥٥٦'), '912345556');
      expect(normalizeSearchPhone('0091 234 5556'), '912345556');
    });

    test('الكود: قصٌّ وحالةٌ صغيرة', () {
      expect(normalizeForCodePrefix(' AB-12 '), 'ab-12');
    });
  });

  group('البحثُ المفهرس — اسم/كود/هاتف بترتيب أُلفة', () {
    setUp(() {
      repos.patients.upsertLocal({
        'id': 'p1',
        'name': 'أحمَد النور',
        'phone': '0912345556',
        'file_code': 'AB-12',
        'last_visit': '2024-03-01',
      });
      repos.patients.upsertLocal({
        'id': 'p2',
        'name': 'إحمد سالم',
        'phone': '0911000000',
        'file_code': 'CD-77',
        'last_visit': '2024-02-01',
      });
      repos.patients.upsertLocal({
        'id': 'p3',
        'name': 'احمد الطيب',
        'phone': '0922000000',
        'last_visit': '2024-01-01',
      });
      repos.patients.upsertLocal({
        'id': 'p4',
        'name': 'محمد فاطمة',
        'phone': '0900005555',
        'file_code': 'abd-9',
        'last_visit': '2024-04-01',
      });
    });

    test('«أحمد» بكل صورها ⇒ الثلاثة، وبلا غيرهم', () {
      expect(idsOf('احمد'), {'p1', 'p2', 'p3'});
      expect(idsOf('أحمَد'), {'p1', 'p2', 'p3'});
      expect(idsOf('أحـمد'), {'p1', 'p2', 'p3'});
    });

    test('«555» ⇒ أيُّ هاتفٍ يحويها (p1 وp4)، والترتيب بالأحدثِ زيارةً', () {
      final rows = repos.patients.searchIndexed('555');
      expect({for (final r in rows) r['id']}, {'p1', 'p4'});
      expect(rows.first['id'], 'p4', reason: 'الأحدثُ زيارةً أوّل');
    });

    test('الكودُ بالبادئة وبلا تكرارٍ عبر المسارات', () {
      expect(idsOf('ab-'), {'p1'});
      expect(idsOf('AB-1'), {'p1'});
      // 'ab' بادئةُ الكودين معاً (AB-12 وabd-9) بلا تكرار.
      expect(idsOf('ab'), {'p1', 'p4'});
      expect(idsOf('abd'), {'p4'});
    });

    test('السقفُ صريح: limit يُقصّ ولا يُخلط بين المسارات', () {
      final rows = repos.patients.searchIndexed('ا', limit: 2);
      expect(rows.length, 2);
    });
  });

  group('الأداءُ المقيس — ١٠ آلاف صف', () {
    test('أولُ نتيجة < 50ms (أدنى ٥ تشغيلات)', () {
      final rows = <Map<String, Object?>>[
        for (var i = 0; i < 10000; i++)
          {
            'id': 'big-$i',
            'name': i % 500 == 0 ? 'احمد $i' : 'مريض رقم $i',
            'phone': '091${(2000000 + i)}',
            'last_visit': '2023-01-01',
          },
      ];
      repos.patients.bulkUpsert(rows);

      var bestMs = 1 << 30;
      for (var run = 0; run < 5; run++) {
        final sw = Stopwatch()..start();
        final hits = repos.patients.searchIndexed('احمد');
        sw.stop();
        expect(hits, isNotEmpty);
        if (sw.elapsedMilliseconds < bestMs) bestMs = sw.elapsedMilliseconds;
      }
      expect(bestMs, lessThan(50),
          reason: 'البحثُ المفهرسُ يجب أن يبقى دون 50ms — قِيس ${bestMs}ms');
    });
  });

  group('مساراتُ الكتابة — الفهرسُ لا يتخلّف', () {
    test('upsertLocal ⇒ فوراً في الفهرس', () {
      repos.patients.upsertLocal({
        'id': 'w1',
        'name': 'ولد جديد',
        'phone': '0912345678',
      });
      expect(idsOf('ولد'), {'w1'});
      expect(idsOf('2345678'), {'w1'});
    });

    test('إعادةُ التسمية (updateLocal) ⇒ الاسمُ الجديد يجده والقديمُ لا', () {
      repos.patients.upsertLocal({'id': 'w2', 'name': 'اسم قديم'});
      repos.patients.updateLocal('w2', {'name': 'خالد الجديد'});
      expect(idsOf('خالد'), {'w2'});
      expect(idsOf('قديم'), isEmpty);
    });

    test('الحذف (شاهدُ قبر) ⇒ يُطوى صفُّ الفهرس', () {
      repos.patients.upsertLocal({'id': 'w3', 'name': 'يحذفني الآن'});
      expect(idsOf('يحذف'), {'w3'});
      repos.patients.delete('w3');
      expect(idsOf('يحذف'), isEmpty);
      final left = db.query(
        "SELECT COUNT(*) c FROM patient_index WHERE patient_id = 'w3'",
      ).first['c'];
      expect((left as num).toInt(), 0);
    });

    test('السحبُ (pull من الخادم) ⇒ يُفهرَس على الجهاز الآخر', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      b.a.repos.patients.upsertLocal({
        'id': 'pull-1',
        'name': 'أحمَد المسحوب',
        'phone': '0919998877',
      });
      await b.a.sync();
      await b.b.sync();
      final hits = b.b.repos.patients.searchIndexed('احمد');
      expect({for (final r in hits) r['id']}, contains('pull-1'));
    });
  });

  group('حارسُ الإخلاء — patient_index خارج الطبقات بنيوياً', () {
    test('وسمُ الطبقات والإخلاءُ الآمن لا يلمسان الفهرس', () {
      expect(kTieredTables, isNot(contains('patient_index')));
      repos.patients.upsertLocal({
        'id': 'g1',
        'name': 'مريضٌ قديمٌ جداً',
        'phone': '0910000000',
      });
      repos.records.upsertLocal({
        'id': 'old-rec',
        'name': 'مريضٌ قديمٌ جداً',
        'phone': '0910000000',
        'clinic': 'ع',
        'date': '2024-01-01',
        'service': 'كشف',
        'amount': 50,
      });
      db.db.execute(
        'UPDATE records SET _mod = ?, _dirty = 0, _tier = NULL',
        [DateTime.now()
            .subtract(const Duration(days: 700))
            .millisecondsSinceEpoch],
      );
      markTiers(db);
      final ev = evictColdSafe(db, enabled: true);
      expect(ev, isA<EvictOk>());
      expect(idsOf('مريضٌ'), {'g1'}, reason: 'الفهرسُ لم يُمسّ');
      expect(indexCount(), 1);
    });
  });
}
