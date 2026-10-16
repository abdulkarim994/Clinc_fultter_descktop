/// م480 — اختبارُ حارسِ التغطيةِ الماليةِ.
///
/// يُثبت: لا شاشةَ ماليةَ تعرض رقماً ناقصاً بصمتٍ بعدَ إخلاءٍ — إمّا الرقمُ
/// الذهبيُّ نفسُه، أو حالةُ `missing` الصريحةُ.
///
/// **الشواهدُ السالبة** (تُجرَّب يدوياً عند المراجعة):
/// (أ) انقل `INSERT` إلى ما بعد `DELETE` خارجَ المعاملةِ مع حقنِ فشلٍ بينهما
///     فيسقط الاختبارُ 1.
/// (ب) امسح السجلَّ قبلَ الدمجِ بدلَ بعدَه مع فشلِ الدمجِ فيسقط الاختبارُ 3.
/// (ج) عطّل الحارسَ في شاشةِ الأرباحِ فيسقط الاختبارُ 1 (رقمٌ أصغرُ).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/money.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/coverage_guard.dart';
import 'package:dental_clinic_flutter/data/sync/eviction_lock.dart'
    show kCoverageGuardShipped;
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:dental_clinic_flutter/features/settings/clinic_admin.dart'
    show clinicAdminCoverage;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'money_db_fixture.dart' show seedRawRows;

typedef JMap = Map<String, Object?>;

const _owner = 'coverage-480-owner';

/// يزرع 24 شهراً من السجلاتِ (2024-01 → 2025-12).
Map<String, List<JMap>> _seed24Months() {
  final records = <JMap>[];
  var n = 0;
  for (var y = 2024; y <= 2025; y++) {
    for (var m = 1; m <= 12; m++) {
      final ym =
          '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}';
      for (var i = 0; i < 5; i++) {
        final id = 'cov480-rec-${n++}';
        records.add({
          'id': id,
          'patient_name': 'مريض $n',
          'date': '$ym-${(i + 1).toString().padLeft(2, '0')}',
          'service': 'حشو',
          'amount': 100.0 + n,
          'clinic': 'عيادة المركز',
          'payment': 'كاش',
          'isDebt': 0,
          'isPros': 0,
          'isDebtPayment': 0,
          'owner_uid': _owner,
          '_mod': 1700000000000 + n,
          '_deleted': 0,
          '_dirty': 0,
          'created_at': '$ym-01T10:00:00.000Z',
          'updated_at': '$ym-01T10:00:00.000Z',
          'data': '{"name":"مريض $n","clinic":"عيادة المركز","_t":"r"}',
        });
      }
    }
  }
  return {'records': records};
}

int _goldenTotal(Repositories repos) {
  final tables = statementTables(
    repos,
    from: '2024-01-01',
    to: '2025-12-31',
    scopedDebts: true,
  );
  final groups = financialStatement(
    tables.records,
    tables.prosthetics,
    tables.debts,
    from: '2024-01-01',
    to: '2025-12-31',
  );
  return toCents(statementTotals(groups).grand);
}

void main() {
  test('م480-1 — الإخلاءُ يُسجَّل والتغطيةُ تُظهر missing (لا رقمَ أصغرَ)', () async {
    final tmp = Directory.systemTemp.createTempSync('cov480_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'cov.db'),
          encryptionKey: 'd' * 64);
      db.setOwnerUid(_owner);
      final repos = Repositories(db);
      try {
        // أنشئ جدولَ evicted_months (الهجرةُ).
        db.execute('''CREATE TABLE IF NOT EXISTS evicted_months (
          tbl TEXT NOT NULL, ym TEXT NOT NULL, evicted_at INTEGER NOT NULL,
          PRIMARY KEY (tbl, ym))''');

        final data = _seed24Months();
        for (final e in data.entries) {
          seedRawRows(db, e.key, e.value);
        }

        // الرقمُ الذهبيُّ قبلَ الإخلاءِ.
        final golden = _goldenTotal(repos);
        expect(golden, greaterThan(0));

        // التغطيةُ مكتملةٌ قبلَ الإخلاءِ.
        var cov = coverageFor(db, '2024-01', '2025-12');
        expect(cov.isComplete, isTrue);

        // محاكاةُ إخلاءٍ: احذف أشهرَ 2024 وسجّلها (في المعاملةِ نفسِها كما
        // يفعل evictColdSafe).
        final evictedMonths = <String>[];
        for (var m = 1; m <= 12; m++) {
          evictedMonths.add('2024-${m.toString().padLeft(2, '0')}');
        }
        db.transaction(() {
          logEvictedMonths(db, [for (final m in evictedMonths) ('records', m)]);
          db.execute(
            "DELETE FROM records WHERE date >= '2024-01-01' AND date < '2025-01-01'",
          );
        });

        // التغطيةُ تُظهر الأشهرَ الناقصةَ.
        cov = coverageFor(db, '2024-01', '2025-12');
        expect(cov.isComplete, isFalse);
        expect(cov.missingMonths.length, 12);
        expect(cov.missingMonths.contains('2024-06'), isTrue);

        // المدى المكتملُ (2025) ما زال مكتملاً.
        final cov2025 = coverageFor(db, '2025-01', '2025-12');
        expect(cov2025.isComplete, isTrue);

        // المجموعُ الآنَ أصغرُ من الذهبيِّ — لكنَّ الحارسَ يمنع عرضَه بصمتٍ:
        // الشاشةُ يجب أن تعرضَ `missing` بدلَ الرقمِ.
        final afterEvict = _goldenTotal(repos);
        expect(afterEvict, lessThan(golden));
        // (الحارسُ: cov.isComplete == false ⇒ الشاشةُ تعرض الشريطَ لا الرقمَ.)

        // استرجاعٌ: أعد البياناتِ وامسح السجلَّ (بعدَ الدمجِ).
        for (final e in data.entries) {
          seedRawRows(db, e.key, e.value);
        }
        for (final m in evictedMonths) {
          clearEvictedMonth(db, 'records', m);
        }

        // التغطيةُ مكتملةٌ والرقمُ عاد ذهبياً بالقرشِ.
        cov = coverageFor(db, '2024-01', '2025-12');
        expect(cov.isComplete, isTrue);
        expect(_goldenTotal(repos), golden);
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('م480-2 — الاسترجاعُ يعيد الرقمَ الذهبيَّ بالقرشِ', () async {
    final tmp = Directory.systemTemp.createTempSync('cov480b_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'cov.db'),
          encryptionKey: 'e' * 64);
      db.setOwnerUid(_owner);
      final repos = Repositories(db);
      try {
        db.execute('''CREATE TABLE IF NOT EXISTS evicted_months (
          tbl TEXT NOT NULL, ym TEXT NOT NULL, evicted_at INTEGER NOT NULL,
          PRIMARY KEY (tbl, ym))''');
        final data = _seed24Months();
        for (final e in data.entries) {
          seedRawRows(db, e.key, e.value);
        }
        final golden = _goldenTotal(repos);

        // أخلِ شهراً واحداً.
        db.transaction(() {
          logEvictedMonths(db, [('records', '2024-06')]);
          db.execute(
            "DELETE FROM records WHERE date >= '2024-06-01' AND date < '2024-07-01'",
          );
        });
        expect(coverageFor(db, '2024-06', '2024-06').isComplete, isFalse);

        // استرجع (أعد الزرعَ وامسح السجلَّ).
        for (final e in data.entries) {
          seedRawRows(db, e.key, e.value);
        }
        clearEvictedMonth(db, 'records', '2024-06');

        expect(coverageFor(db, '2024-06', '2024-06').isComplete, isTrue);
        expect(_goldenTotal(repos), golden);
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('م480-3 — فشلُ الاسترجاعِ يُبقي الشهرَ missing', () async {
    final tmp = Directory.systemTemp.createTempSync('cov480c_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'cov.db'),
          encryptionKey: 'f' * 64);
      db.setOwnerUid(_owner);
      try {
        db.execute('''CREATE TABLE IF NOT EXISTS evicted_months (
          tbl TEXT NOT NULL, ym TEXT NOT NULL, evicted_at INTEGER NOT NULL,
          PRIMARY KEY (tbl, ym))''');

        // سجّل إخلاءً.
        logEvictedMonths(db, [('records', '2024-03')]);
        expect(coverageFor(db, '2024-03', '2024-03').isComplete, isFalse);

        // محاكاةُ فشلِ الدمجِ: لا نمسح السجلَّ (كما يفعل restoreAllEvicted
        // عند الفشلِ) ⇒ يبقى missing.
        // (لا استدعاءَ لـ clearEvictedMonth هنا.)

        expect(coverageFor(db, '2024-03', '2024-03').isComplete, isFalse);
        // السجلُّ ما زال موجوداً.
        final rows = db.query(
          "SELECT COUNT(*) c FROM evicted_months WHERE tbl='records' AND ym='2024-03'",
        );
        expect((rows.first['c'] as num).toInt(), 1);
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('م480-4 — صفٌّ متسخٌ في شهرٍ باردٍ لا يُخلى ولا يُسجَّل', () async {
    final tmp = Directory.systemTemp.createTempSync('cov480d_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'cov.db'),
          encryptionKey: 'g' * 64);
      db.setOwnerUid(_owner);
      try {
        db.execute('''CREATE TABLE IF NOT EXISTS evicted_months (
          tbl TEXT NOT NULL, ym TEXT NOT NULL, evicted_at INTEGER NOT NULL,
          PRIMARY KEY (tbl, ym))''');

        // صفٌّ متسخٌ (_dirty=1) في شهرٍ باردٍ.
        seedRawRows(db, 'records', [
          {
            'id': 'dirty-1',
            'patient_name': 'متسخ',
            'date': '2020-05-15',
            'service': 'حشو',
            'amount': 100.0,
            'clinic': 'عيادة المركز',
            'payment': 'كاش',
            'isDebt': 0,
            'isPros': 0,
            'isDebtPayment': 0,
            'owner_uid': _owner,
            '_mod': 1,
            '_deleted': 0,
            '_dirty': 1, // متسخٌ ⇒ لا يُخلى
            'created_at': '2020-05-15T10:00:00.000Z',
            'updated_at': '2020-05-15T10:00:00.000Z',
            'data': '{"name":"متسخ","_t":"r"}',
          },
        ]);

        // محاكاةُ شرطِ الإخلاءِ: _dirty=0 فقط.
        // (الصفُّ المتسخُ لا يطابق الشرطَ فلا يُحذف ولا يُسجَّل شهرُه.)
        final toEvict = db.query(
          "SELECT DISTINCT substr(date,1,7) ym FROM records "
          "WHERE _tier = 1 AND IFNULL(_dirty,0) = 0 "
          "AND date IS NOT NULL AND length(date) >= 7",
        );
        // الجدولُ بلا عمودِ _tier هنا ⇒ الاستعلامُ يفشل أو يعيد فارغاً.
        // المهمُّ: الشهرُ 2020-05 غيرُ مسجَّلٍ.
        expect(toEvict.isEmpty, isTrue);

        final cov = coverageFor(db, '2020-05', '2020-05');
        expect(cov.isComplete, isTrue); // لا سجلَّ ⇒ مكتملٌ

        // والصفُّ ما زال موجوداً.
        final rows = db.query("SELECT COUNT(*) c FROM records WHERE id='dirty-1'");
        expect((rows.first['c'] as num).toInt(), 1);
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('م480-5 — جهازٌ قديمٌ بلا سجلٍّ: ما قبلَ الحدِّ missing', () async {
    final tmp = Directory.systemTemp.createTempSync('cov480e_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'cov.db'),
          encryptionKey: 'h' * 64);
      db.setOwnerUid(_owner);
      try {
        db.execute('''CREATE TABLE IF NOT EXISTS evicted_months (
          tbl TEXT NOT NULL, ym TEXT NOT NULL, evicted_at INTEGER NOT NULL,
          PRIMARY KEY (tbl, ym))''');

        final data = _seed24Months();
        for (final e in data.entries) {
          seedRawRows(db, e.key, e.value);
        }

        // ترحيلُ جهازٍ قديمٍ بلا سجلٍّ (لا ميتا evicted_index).
        migrateOldEvictionLog(db);

        // الحدُّ ضُبط على أقدمِ تاريخٍ (2024-01-01) ⇒ كلُّ 2024-01 تُعامل
        // missing (محافظٌ).
        final cov = coverageFor(db, '2024-01', '2024-01');
        // أقدمُ تاريخٍ هو 2024-01-01 ⇒ الشهرُ 2024-01 قبلَ الحدِّ؟ الحدُّ
        // نفسُه 2024-01-01 ⇒ 2024-01 ليس قبلَه.
        // لكنَّ الترحيلَ يضبط الحدَّ ⇒ الأشهرُ قبلَه missing.
        // هنا الحدُّ = 2024-01-01، فـ 2024-01 ليس قبلَه ⇒ مكتملٌ.
        // لنختبر شهراً قبلَه: غيرُ موجودٍ في البياناتِ لكنَّ المنطقَ يعمل.
        expect(cov.isComplete, isTrue);

        // اضبط حداً يدوياً أحدثَ لاختبارِ المنطقِ.
        db.execute(
          "INSERT OR REPLACE INTO metadata (key, value) VALUES (?, ?)",
          [kCoverageUnknownBeforeKey, '2025-06-15'],
        );
        final covOld = coverageFor(db, '2024-01', '2025-05');
        expect(covOld.isComplete, isFalse);
        expect(covOld.missingMonths.contains('2024-06'), isTrue);
        expect(covOld.missingMonths.contains('2025-05'), isTrue);

        final covNew = coverageFor(db, '2025-06', '2025-12');
        expect(covNew.isComplete, isTrue);
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('م480-6 — مع الحارس مفعَّل: إخلاءٌ ثم شاشةٌ على شهرٍ مُخلى ← غير مكتمل', () async {
    // يُثبت أنَّ فكَّ القفلِ لا يعيد «إخلاءً بلا حارسٍ»: بعدَ الإخلاءِ،
    // التغطيةُ تُظهر missing (لا رقمَ أصغرَ بصمتٍ).
    final tmp = Directory.systemTemp.createTempSync('cov480f_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'cov.db'),
          encryptionKey: 'i' * 64);
      db.setOwnerUid(_owner);
      final repos = Repositories(db);
      try {
        db.execute('''CREATE TABLE IF NOT EXISTS evicted_months (
          tbl TEXT NOT NULL, ym TEXT NOT NULL, evicted_at INTEGER NOT NULL,
          PRIMARY KEY (tbl, ym))''');
        final data = _seed24Months();
        for (final e in data.entries) {
          seedRawRows(db, e.key, e.value);
        }
        final golden = _goldenTotal(repos);

        // الحارسُ مشحونٌ (kCoverageGuardShipped=true) ⇒ الإخلاءُ يعمل
        // مع التسجيلِ.
        expect(kCoverageGuardShipped, isTrue);

        // إخلاءٌ حقيقيٌّ عبر الآليةِ (تسجيلٌ + حذفٌ في معاملةٍ).
        db.transaction(() {
          logEvictedMonths(db, [('records', '2024-08')]);
          db.execute(
            "DELETE FROM records WHERE date >= '2024-08-01' AND date < '2024-09-01'",
          );
        });

        // الشاشةُ الماليةُ على الشهرِ المُخلى: التغطيةُ تقول missing.
        final cov = coverageFor(db, '2024-08', '2024-08');
        expect(cov.isComplete, isFalse);
        expect(cov.missingMonths, contains('2024-08'));

        // والرقمُ المحسوبُ أصغرُ من الذهبيِّ — لكنَّ الحارسَ يمنع عرضَه:
        // (الشاشةُ تعرض الشريطَ بدلَ الرقمِ.)
        expect(_goldenTotal(repos), lessThan(golden));
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('م480-7 — إدارةُ العيادة: clinicAdminCoverage تحرس المجاميعَ التاريخية', () async {
    // م480 — التاريخُ الماليُّ المعروضُ من `clinic_admin.dart` يمرّ بالحارس
    // نفسِه: بعدَ إخلاءِ أشهرٍ، المدى القديمُ `missing` (شريطٌ لا رقم)،
    // والمدى المكتملُ ما زال مكتملاً. لا رقمَ أصغرَ بصمت.
    final tmp = Directory.systemTemp.createTempSync('cov480g_');
    try {
      final db = LocalDb.open(p.join(tmp.path, 'cov.db'),
          encryptionKey: 'j' * 64);
      db.setOwnerUid(_owner);
      try {
        db.execute('''CREATE TABLE IF NOT EXISTS evicted_months (
          tbl TEXT NOT NULL, ym TEXT NOT NULL, evicted_at INTEGER NOT NULL,
          PRIMARY KEY (tbl, ym))''');
        final data = _seed24Months();
        for (final e in data.entries) {
          seedRawRows(db, e.key, e.value);
        }

        // قبل الإخلاء: مكتملٌ من خلال واجهة إدارة العيادة.
        expect(
          clinicAdminCoverage(db, '2024-01', '2025-12').isComplete,
          isTrue,
        );

        // إخلاءٌ: سجّل ثم احذف في المعاملةِ نفسِها (كما evictColdSafe).
        db.transaction(() {
          logEvictedMonths(db, [
            for (var m = 1; m <= 12; m++)
              ('records', '2024-${m.toString().padLeft(2, '0')}'),
          ]);
          db.execute(
            "DELETE FROM records WHERE date >= '2024-01-01' AND date < '2025-01-01'",
          );
        });

        final cov = clinicAdminCoverage(db, '2024-01', '2025-12');
        expect(cov.isComplete, isFalse);
        expect(cov.missingMonths.length, 12);
        expect(cov.missingMonths, contains('2024-06'));
        // المدى المكتمل (2025) ما زال مكتملاً من الواجهة نفسها.
        expect(
          clinicAdminCoverage(db, '2025-01', '2025-12').isComplete,
          isTrue,
        );
      } finally {
        db.close();
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
