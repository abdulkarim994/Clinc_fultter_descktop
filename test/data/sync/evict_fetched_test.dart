/// م483 — اختبارُ تنظيفِ الطبقةِ 2.
///
/// 1. صفوفُ `_tier=2` بعدَ 8 أيامَ تُحذَف، وبعدَ 6 أيامَ تبقى.
/// 2. الصفُّ المتسخُ لا يُحذَف أبداً.
/// 3. مريضٌ في الطبقةِ 2 له دينٌ مفتوحٌ لا يُحذَف.
/// 4. مريضٌ في الطبقةِ 2 له موعدٌ قادمٌ لا يُحذَف.
/// 5. القفلُ الصلبُ (م478-ب/1-ج) يمنع الإخلاءَ بلا حذف.
/// 6. تعديلٌ يرقّي الطبقة 2 إلى ساخنة فلا تُخلى (بند 4).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/tier_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('م483 — تنظيفُ الطبقةِ 2', () {
    late Directory tmp;
    late LocalDb db;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('evict2_');
      db = LocalDb.open(p.join(tmp.path, 't2.db'), encryptionKey: 'c' * 64);
      db.setOwnerUid('owner-483');
      // أعمدةُ الطبقةِ (الهجرةُ).
      for (final t in ['records', 'patients', 'debts', 'appointments']) {
        try {
          db.execute('ALTER TABLE $t ADD COLUMN _tier INTEGER DEFAULT 0');
        } catch (_) {}
        try {
          db.execute('ALTER TABLE $t ADD COLUMN _tier_at INTEGER');
        } catch (_) {}
      }
      // عمودُ ربطِ الدينِ بالمريضِ (المرحلة 4.1).
      try {
        db.execute('ALTER TABLE debts ADD COLUMN patient_id TEXT');
      } catch (_) {}
      // عمودُ ربطِ الموعدِ بالمريضِ.
      try {
        db.execute('ALTER TABLE appointments ADD COLUMN patient_id TEXT');
      } catch (_) {}
    });

    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    int _ms(DateTime d) => d.millisecondsSinceEpoch;

    test('١ — بعدَ 8 أيامَ تُحذَف، وبعدَ 6 تبقى', () {
      final now = DateTime.now();
      final old = _ms(now.subtract(const Duration(days: 8)));
      final recent = _ms(now.subtract(const Duration(days: 6)));

      db.execute(
        "INSERT INTO records (id, date, _tier, _tier_at) VALUES ('r-old', '2020-01-01', 2, ?)",
        [old],
      );
      db.execute(
        "INSERT INTO records (id, date, _tier, _tier_at) VALUES ('r-new', '2020-01-02', 2, ?)",
        [recent],
      );

      final n = evictFetched(db, enabled: true, ttlDays: 7, now: now);
      expect(n, 1, reason: 'واحدٌ فقط (القديمُ)');

      final remaining = db.query("SELECT id FROM records");
      expect(remaining.map((r) => r['id']), contains('r-new'));
      expect(remaining.map((r) => r['id']), isNot(contains('r-old')));
    });

    test('٢ — المتسخُ لا يُحذَف', () {
      final now = DateTime.now();
      final old = _ms(now.subtract(const Duration(days: 30)));
      db.execute(
        "INSERT INTO records (id, date, _tier, _tier_at, _dirty) VALUES ('r-dirty', '2020-01-01', 2, ?, 1)",
        [old],
      );

      final n = evictFetched(db, enabled: true, ttlDays: 7, now: now);
      expect(n, 0, reason: 'المتسخُ محميٌّ');

      final remaining = db.query("SELECT id FROM records");
      expect(remaining.map((r) => r['id']), contains('r-dirty'));
    });

    test('٣ — دينٌ مفتوحٌ يحمي المريضَ', () {
      final now = DateTime.now();
      final old = _ms(now.subtract(const Duration(days: 30)));

      db.execute(
        "INSERT INTO patients (id, name, _tier, _tier_at) VALUES ('pat-debt', 'مريض', 2, ?)",
        [old],
      );
      db.execute(
        "INSERT INTO debts (id, patient_id, status) VALUES ('d1', 'pat-debt', 'open')",
      );

      final n = evictFetched(db, enabled: true, ttlDays: 7, now: now);
      expect(n, 0, reason: 'الدينُ المفتوحُ يستثني المريضَ');

      final remaining = db.query("SELECT id FROM patients");
      expect(remaining.map((r) => r['id']), contains('pat-debt'));
    });

    test('٤ — موعدٌ قادمٌ يحمي المريضَ', () {
      final now = DateTime.now();
      final old = _ms(now.subtract(const Duration(days: 30)));
      final future =
          '${now.add(const Duration(days: 3)).year}-${(now.add(const Duration(days: 3)).month).toString().padLeft(2, '0')}-${now.add(const Duration(days: 3)).day.toString().padLeft(2, '0')}';

      db.execute(
        "INSERT INTO patients (id, name, _tier, _tier_at) VALUES ('pat-appt', 'مريض موعد', 2, ?)",
        [old],
      );
      db.execute(
        "INSERT INTO appointments (id, patient_id, date) VALUES ('a1', 'pat-appt', ?)",
        [future],
      );

      final n = evictFetched(db, enabled: true, ttlDays: 7, now: now);
      expect(n, 0, reason: 'الموعدُ القادمُ يستثني المريضَ');

      final remaining = db.query("SELECT id FROM patients");
      expect(remaining.map((r) => r['id']), contains('pat-appt'));
    });

    test('٥ — القفلُ الصلبُ يمنع الإخلاءَ بلا حذف (م478-ب/1-ج)', () {
      final now = DateTime.now();
      final old = _ms(now.subtract(const Duration(days: 30)));
      db.execute(
        "INSERT INTO records (id, date, _tier, _tier_at) VALUES ('r-locked', '2020-01-01', 2, ?)",
        [old],
      );

      // إطفاءُ علَمِ حارسِ التغطيةِ صريحاً ⇒ القفلُ مطبَّق.
      final n = evictFetched(db, enabled: true, ttlDays: 7, now: now,
          cfg: const {'sync.coverage_guard.enabled': false});
      expect(n, 0, reason: 'القفلُ مطبَّقٌ ⇒ صفرٌ بلا DELETE');

      final remaining = db.query("SELECT id FROM records");
      expect(remaining.map((r) => r['id']), contains('r-locked'));
    });

    test('٦ — التعديلُ يرقّي الطبقة 2 إلى ساخنة فلا تُخلى', () {
      final now = DateTime.now();
      final old = _ms(now.subtract(const Duration(days: 30)));
      db.execute(
        "INSERT INTO records (id, patient_id, date, _tier, _tier_at) "
        "VALUES ('r-edit', 'pat-edit', '2020-01-01', 2, ?)",
        [old],
      );

      final promoted = promoteFetchedPatient(db, patientKeys: {'pat-edit'});
      expect(promoted, 1, reason: 'صفٌّ واحدٌ رُقّي');

      final n = evictFetched(db, enabled: true, ttlDays: 7, now: now);
      expect(n, 0, reason: 'الساخنُ لا يُخلى');
      final row = db.query("SELECT _tier FROM records WHERE id = 'r-edit'");
      expect(row.first['_tier'], 0);
    });
  });
}
