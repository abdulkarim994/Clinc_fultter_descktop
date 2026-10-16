/// م483 — وسمُ الطبقةِ 2 عندَ الجلبِ + التجديدُ عندَ الفتح + الترقيةُ عندَ
/// التعديل، والبحثُ الذي لا يكتبُ في جدولِ المرضى.
///
/// ١. الجلبُ (fetch_patient_history ثمّ mergePage) ثمّ وسمٌ ⇒ صفوفُ المريض
///    كلُّها `_tier=2` و`_tier_at` مضبوط.
/// ٢. الصفُّ الساخنُ المصنَّفُ (`_tier=0` مع طابع) لا يُخفَّض، والمتسخُ لا يُلمس.
/// ٣. إعادةُ الفتحِ تجدّد `_tier_at` لصفوفِ الطبقةِ 2 وحدَها.
/// ٤. التعديلُ يرقّي الطبقة 2 إلى `_tier=0`.
/// ٥. البحثُ الخادميُّ المقسَّمُ لا يُضيف صفوفاً إلى `patients` قبلَ الضغط.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart' show syncFlags;
import 'package:dental_clinic_flutter/data/sync/server_search.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../m164_sync_device.dart' show FakeServerBundle;

void main() {
  group('م483 — وسمُ الطبقةِ 2 ودورتُها', () {
    late Directory tmp;
    late LocalDb db;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('tier2_');
      db = LocalDb.open(p.join(tmp.path, 't2.db'), encryptionKey: 'c' * 64);
      db.setOwnerUid('owner-tier2');
      for (final t in ['records', 'patients', 'appointments', 'xrays']) {
        try {
          db.execute('ALTER TABLE $t ADD COLUMN _tier INTEGER DEFAULT 0');
        } catch (_) {}
        try {
          db.execute('ALTER TABLE $t ADD COLUMN _tier_at INTEGER');
        } catch (_) {}
      }
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    int tierOf(String table, String id) =>
        (db.query("SELECT _tier FROM $table WHERE id = ?", [id]).first['_tier']
                as num?)
            ?.toInt() ??
        -1;

    int? stampOf(String table, String id) {
      final v = db
          .query("SELECT _tier_at FROM $table WHERE id = ?", [id])
          .first['_tier_at'];
      if (v == null) return null;
      return v is int ? v : int.tryParse('$v');
    }

    test('١ — الوسمُ يرفع الجديدَ لطبقة 2 ولا يخفّضُ الساخنَ ولا يلمسُ المتسخ', () {
      final now = DateTime.now();
      final oldStamp = now
          .subtract(const Duration(days: 40))
          .millisecondsSinceEpoch;

      db.execute(
        "INSERT INTO patients (id, name, patient_id) VALUES ('p1', 'مريض', 'p1')",
      );
      // صفٌّ حديثُ الدمج: `_tier` افتراضيٌّ (0) و`_tier_at` NULL ⇒ يُوسَم.
      db.execute(
        "INSERT INTO records (id, patient_id, date) "
        "VALUES ('r-fresh', 'p1', '2015-01-01')",
      );
      // صفٌّ مصنَّفٌ ساخناً (طابعٌ سابق) ⇒ لا يُخفَّض.
      db.execute(
        "INSERT INTO records (id, patient_id, date, _tier, _tier_at) "
        "VALUES ('r-hot', 'p1', '2015-01-02', 0, ?)",
        [oldStamp],
      );
      // صفٌّ متسخٌ ⇒ لا يُلمس مهما كان.
      db.execute(
        "INSERT INTO records (id, patient_id, date, _dirty) "
        "VALUES ('r-dirty', 'p1', '2015-01-03', 1)",
      );

      final n = markFetchedPatient(db, patientKeys: {'p1'}, now: now);
      expect(n, 2, reason: 'المريضُ + الصفُّ الحديثُ فقط');

      expect(tierOf('patients', 'p1'), 2);
      expect(tierOf('records', 'r-fresh'), 2);
      expect(tierOf('records', 'r-hot'), 0, reason: 'الساخنُ لا يُخفَّض');
      expect(tierOf('records', 'r-dirty'), 0, reason: 'المتسخُ لا يُلمس');
    });

    test('٢ — إعادةُ الفتحِ تجدّد `_tier_at` لصفوفِ الطبقة 2 وحدَها', () {
      final t0 = DateTime.now().subtract(const Duration(days: 5));
      db.execute(
        "INSERT INTO records (id, patient_id, date, _tier, _tier_at) "
        "VALUES ('r-2', 'p2', '2015-01-01', 2, ?)",
        [t0.millisecondsSinceEpoch],
      );
      db.execute(
        "INSERT INTO records (id, patient_id, date, _tier, _tier_at) "
        "VALUES ('r-other', 'p2', '2015-01-02', 0, ?)",
        [t0.millisecondsSinceEpoch],
      );

      final fresh = DateTime.now();
      final n = renewFetchedTier(db, patientKeys: {'p2'}, now: fresh);

      expect(n, 1, reason: 'الطبقةُ 2 وحدَها');
      expect(stampOf('records', 'r-2'), fresh.millisecondsSinceEpoch);
      expect(stampOf('records', 'r-other'), t0.millisecondsSinceEpoch,
          reason: 'الساخنُ لا يُجدَّد');
    });

    test('٣ — التعديلُ يرقّي الطبقة 2 إلى ساخنة', () {
      db.execute(
        "INSERT INTO records (id, patient_id, date, _tier) "
        "VALUES ('r-3', 'p3', '2015-01-01', 2)",
      );
      final n = promoteFetchedPatient(db, patientKeys: {'p3'});
      expect(n, 1);
      expect(tierOf('records', 'r-3'), 0);
    });
  });

  group('م483 — الجلبُ الحقيقيُّ والبحث', () {
    setUp(() => syncFlags.resetForTest());
    tearDown(() => syncFlags.resetForTest());

    test('٤ — جلبُ ملفٍّ قديمٍ ثمّ وسمٌ ⇒ صفوفُه `_tier=2`', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      // تُضبط الأعلامُ بعدَ الإنشاء: بانيةُ الحزمةِ تُعيد الضبطَ للاختبار.
      syncFlags.historyOnOpen = true;
      b.a.repos.patients.upsertLocal(<String, Object?>{
        'id': 'pat-1', 'name': 'مريض قديم', 'patient_id': 'pat-1',
      });
      b.a.repos.records.upsertLocal(<String, Object?>{
        'id': 'rec-1', 'patient_id': 'pat-1', 'patient_name': 'مريض قديم',
        'date': '2015-01-01', 'amount': 1,
      });
      for (var i = 0; i < 200; i++) {
        await b.a.engine.runCycle('push');
        if (b.a.engine.getEngineStatus().pending == 0) break;
      }

      final merged = await b.b.engine.fetchPatientHistoryNow(
          key: 'pat-1', name: 'مريض قديم');
      expect(merged, greaterThan(0), reason: 'جلبٌ فعليٌّ من الخادم');

      markFetchedPatient(b.b.db, patientKeys: {'pat-1'});

      final rec =
          b.b.db.query("SELECT _tier FROM records WHERE id = 'rec-1'").first;
      expect((rec['_tier'] as num?)?.toInt(), 2);
      final pat =
          b.b.db.query("SELECT _tier FROM patients WHERE id = 'pat-1'").first;
      expect((pat['_tier'] as num?)?.toInt(), 2);
    });

    test('٥ — البحثُ الخادميُّ المقسَّمُ لا يكتبُ في `patients`', () async {
      final b = FakeServerBundle();
      addTearDown(b.dispose);
      syncFlags.coldNameSearch = true;
      b.a.repos.patients.upsertLocal(<String, Object?>{
        'id': 'sp-1', 'name': 'أحمد الأرشيف', 'patient_id': 'sp-1',
        'phone': '09550000001',
      });
      for (var i = 0; i < 200; i++) {
        await b.a.engine.runCycle('push');
        if (b.a.engine.getEngineStatus().pending == 0) break;
      }

      expect(b.b.db.query('SELECT COUNT(*) c FROM patients').first['c'], 0);
      final page = await fetchServerSearchPage(b.b.ctx, query: 'أحمد');
      expect(page.rows.map((r) => r.id), contains('sp-1'),
          reason: 'النتيجةُ تُسلَّم كبطاقةٍ خفيفة');
      expect(page.merged, 0, reason: 'لا دمجَ محليّاً');
      expect(b.b.db.query('SELECT COUNT(*) c FROM patients').first['c'], 0,
          reason: 'لم يُكتبْ صفٌّ في patients قبلَ الضغط');
    });
  });
}
