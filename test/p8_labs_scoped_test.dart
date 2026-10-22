/// المرحلة 8 — المختبرات بفترةٍ مقصورة: **تكافؤٌ بالقرش** مع المنطق القديم
/// (تاريخُ المختبرات كلُّه ثم ترشيحٌ بالفترة)، والمستحقُّ المفتوح عبر الفترات.
///
/// المرجعُ هنا **مستقلٌّ عن كود التطبيق المقصور**: `labCases` على
/// `getAll()` كاملةً ثم `startsWith(period)` — حرفياً ما كانت الشاشةُ تفعله.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/money.dart' show toCents;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/labs/labs_logic.dart';
import 'package:dental_clinic_flutter/features/labs/labs_scoped.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _owner = 'p8-owner';
const _labs = ['نور', 'أمل'];

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('p8_labs_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'c' * 64);
    db.setOwnerUid(_owner);
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  List<JMap> all(dynamic r) => (r.getAll() as List).cast<JMap>();

  void pros(String id, String lab, String date, num value,
      {String clinic = 'ع١', bool isDebt = false, num units = 1}) {
    repos.prosthetics.upsert({
      'id': id,
      'name': 'مريض $id',
      'clinic': clinic,
      'date': date,
      'labName': lab,
      'labValue': value,
      'prosUnits': units,
      'prosType': 'تاج',
      if (isDebt) 'isDebt': true,
    });
  }

  void debt(String id, String prosId, String status, num remaining,
      {num labPaid = 0, String date = '2026-01-01'}) {
    repos.debts.upsert({
      'id': id,
      'name': 'مريض $prosId',
      'prostheticId': prosId,
      'date': date,
      'status': status,
      'remaining': remaining,
      'labPaid': labPaid,
    });
  }

  void seed() {
    // ── آب 2026 (الفترة) ──
    pros('a1', 'نور', '2026-08-05', 200, units: 2); // محصّلة: بلا دين
    pros('a2', 'نور', '2026-08-10', 300, clinic: 'ع٢', isDebt: true);
    debt('da2', 'a2', 'open', 300); // دين
    pros('a3', 'أمل', '2026-08-12', 150, isDebt: true);
    debt('da3', 'a3', 'paid', 0); // محصّلة (status paid)
    repos.records.upsert({
      'id': 'pay3', 'name': 'x', 'date': '2026-09-02', 'amount': 150,
      'isDebtPayment': true, 'debtId': 'da3',
    });
    pros('a4', 'أمل', '2026-08-15', 80, isDebt: true); // دين بلا صفّ دين
    pros('a5', 'نور', '2026-08-20', 60, isDebt: true);
    debt('da5', 'a5', 'open', 0); // محصّلة: remaining ≤ 0
    pros('a6', 'نور', '2026-08-21', 70, isDebt: true);
    debt('da6', 'a6', 'open', 70, labPaid: 70); // محصّلة: labPaid ≥ labValue
    // ── خارج الفترة ──
    pros('jul1', 'نور', '2026-07-30', 500, isDebt: true);
    debt('dj1', 'jul1', 'open', 500); // دين مفتوح من شهرٍ سابق
    pros('y2025', 'أمل', '2025-03-01', 900, isDebt: true); // دين بلا صفّ دين
    pros('sep1', 'نور', '2026-09-01', 40);
    pros('old-paid', 'نور', '2024-01-01', 1000, isDebt: true);
    debt('d-old', 'old-paid', 'paid', 0); // مسدَّد قديمٌ — لا يُعدّ مفتوحاً
    // ── لا تدخل أبداً ──
    pros('other', 'مختبر غريب', '2026-08-05', 999, isDebt: true);
    debt('d-other', 'other', 'open', 999);
    pros('del', 'نور', '2026-08-06', 123);
    db.execute("UPDATE prosthetics SET _deleted = 1 WHERE id = 'del'");
    // دفعةٌ على دَين a2 (تدخل جداول الدفعات لا المجاميع)
    repos.records.upsert({
      'id': 'pay2', 'name': 'x', 'date': '2026-08-11', 'amount': 100,
      'isDebtPayment': true, 'debtId': 'da2',
    });
  }

  // ── المرجعُ القديم: التاريخُ كلُّه ثم الترشيح ──────────────────────────
  List<LabCase> refCases(String lab, String period, String? clinic) => [
        for (final c in labCases(lab,
            prosthetics: all(repos.prosthetics),
            debts: all(repos.debts),
            records: all(repos.records),
            sortOrder: 'newest'))
          if ('${c.row['date'] ?? ''}'.startsWith(period) &&
              (clinic == null || '${c.row['clinic'] ?? ''}' == clinic))
            c,
      ];
  List<LabCase> refOpen(String lab, String? clinic) => [
        for (final c in labCases(lab,
            prosthetics: all(repos.prosthetics),
            debts: all(repos.debts),
            records: all(repos.records),
            sortOrder: 'newest'))
          if (c.financialStatus == 'دين' &&
              (clinic == null || '${c.row['clinic'] ?? ''}' == clinic))
            c,
      ];

  String fp(List<LabCase> cs) {
    final ids = [for (final c in cs) '${c.row['id']}']..sort();
    return 'n=${cs.length} ids=$ids units=${labTotalUnits(cs)} '
        'val=${toCents(labTotalAll(cs))} col=${toCents(labTotalCollected(cs))} '
        'debt=${toCents(labTotalDebt(cs))}';
  }

  // ════════════════════════════════════════════════════════════════════
  group('تكافؤ الفترة بالقرش مع المنطق القديم', () {
    test('كلُّ مختبرٍ × فترةٍ (شهر/سنة) × عيادة', () {
      seed();
      for (final period in [
        '2026-08', '2026-07', '2026-09', '2025', '2026', '2024', '2023-05',
      ]) {
        for (final clinic in <String?>[null, 'ع١', 'ع٢']) {
          final views = labsDeskViews(
            _labs,
            labsDeskDataScoped(repos, _labs, period),
            period: period,
            clinic: clinic,
          );
          for (final lab in _labs) {
            expect(fp(views[lab]!.cases), fp(refCases(lab, period, clinic)),
                reason: '$lab/$period/$clinic');
          }
        }
      }
    });

    test('مخرجُ الطوارئ (الجداولُ الكاملة) يعطي النتيجةَ نفسَها', () {
      seed();
      final full = (
        records: all(repos.records),
        prosthetics: all(repos.prosthetics),
        debts: all(repos.debts),
      );
      for (final period in ['2026-08', '2025', '2026-09']) {
        final a = labsDeskViews(_labs, labsDeskDataFromFull(full, _labs, period),
            period: period);
        final b = labsDeskViews(_labs, labsDeskDataScoped(repos, _labs, period),
            period: period);
        for (final lab in _labs) {
          expect(fp(a[lab]!.cases), fp(b[lab]!.cases), reason: '$lab/$period');
          expect(fp(a[lab]!.openCases), fp(b[lab]!.openCases),
              reason: '$lab/$period/open');
          expect(a[lab]!.monthValue, b[lab]!.monthValue);
        }
      }
    });

    test('قيمُ آب المعروفة بالقرش (مرساةٌ ضدّ مرجعٍ خاطئ)', () {
      seed();
      final v = labsDeskViews(
              _labs, labsDeskDataScoped(repos, _labs, '2026-08'),
              period: '2026-08')['نور']!;
      // a1 200 + a2 300 + a5 60 + a6 70 (del محذوفة)
      expect(toCents(labTotalAll(v.cases)), 63000);
      // محصّل: a1 + a5 + a6 = 330 · دين: a2 = 300
      expect(toCents(labTotalCollected(v.cases)), 33000);
      expect(toCents(labTotalDebt(v.cases)), 30000);
      expect(v.monthValue, 630);
    });

    test('🔴 شاهدٌ سالب: حالةٌ خارج الفترة مستبعَدة، والتاريخُ الكاملُ يختلف', () {
      seed();
      final v = labsDeskViews(
              _labs, labsDeskDataScoped(repos, _labs, '2026-08'),
              period: '2026-08')['نور']!;
      final ids = {for (final c in v.cases) '${c.row['id']}'};
      expect(ids, {'a1', 'a2', 'a5', 'a6'});
      for (final out in ['jul1', 'sep1', 'old-paid', 'del', 'other']) {
        expect(ids.contains(out), isFalse, reason: out);
      }
      // لو سقط الترشيحُ بالفترة لاختلف المجموعُ (التاريخُ الكامل).
      final everything = labCases('نور',
          prosthetics: all(repos.prosthetics),
          debts: all(repos.debts),
          records: all(repos.records));
      expect(toCents(labTotalAll(everything)),
          isNot(toCents(labTotalAll(v.cases))));
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('المستحقُّ المفتوح يعبر الفترات', () {
    test('= حالاتُ «دين» في التاريخ الكامل (قبل/بعد/داخل الفترة)', () {
      seed();
      for (final period in ['2026-08', '2026-09', '2019-01', '2025']) {
        final views = labsDeskViews(
            _labs, labsDeskDataScoped(repos, _labs, period),
            period: period);
        for (final lab in _labs) {
          expect(fp(views[lab]!.openCases), fp(refOpen(lab, null)),
              reason: '$lab/$period');
        }
      }
    });

    test('أيلول: دينُ تمّوز وآذار-2025 ظاهران وبلا دَين مسدَّد قديم', () {
      seed();
      final views = labsDeskViews(
          _labs, labsDeskDataScoped(repos, _labs, '2026-09'),
          period: '2026-09');
      final nour = {for (final c in views['نور']!.openCases) '${c.row['id']}'};
      final amal = {for (final c in views['أمل']!.openCases) '${c.row['id']}'};
      expect(nour, {'a2', 'jul1'});
      expect(amal, {'a4', 'y2025'}); // y2025: دين بلا صفّ دين (isDebt فقط)
      expect(nour.contains('old-paid'), isFalse, reason: 'مسدَّد');
      expect(nour.contains('other'), isFalse, reason: 'مختبرٌ غير معرَّف');
      // وحالةُ الفترة نفسُها لا تحمل شيئاً منها (فترةٌ بلا بياناتِ نور سوى sep1).
      expect({for (final c in views['نور']!.cases) '${c.row['id']}'},
          {'sep1'});
      // خارجَ الفترة المعروضة:
      expect(
          {
            for (final c in views['نور']!.openOutsidePeriod('2026-09'))
              '${c.row['id']}'
          },
          {'a2', 'jul1'});
    });

    test('🔴 شاهدٌ سالب: جداولُ الفترة وحدَها لا تحمل المفتوحَ القديم', () {
      seed();
      final d = labsDeskDataScoped(repos, _labs, '2026-09');
      expect(d.period.prosthetics.map((e) => e['id']), ['sep1']);
      final open = d.open.prosthetics.map((e) => e['id']).toSet();
      expect(open, containsAll(['jul1', 'y2025', 'a2', 'a4']));
      // حدٌّ: التركيباتُ المحصَّلةُ القديمةُ لا تُحضَر ضمن «المفتوح».
      expect(open.contains('old-paid'), isFalse);
      expect(open.contains('a1'), isFalse);
    });

    test('فلترُ العيادة يطبَّق على المفتوح أيضاً', () {
      seed();
      final views = labsDeskViews(
          _labs, labsDeskDataScoped(repos, _labs, '2026-09'),
          period: '2026-09', clinic: 'ع٢');
      expect({for (final c in views['نور']!.openCases) '${c.row['id']}'},
          {'a2'});
      expect(fp(views['نور']!.openCases), fp(refOpen('نور', 'ع٢')));
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('الفهارس', () {
    test('الفهرسان موجودان بعد الإقلاع', () {
      for (final name in ['idx_pros_jlabname', 'idx_records_debtid']) {
        final r = db.query(
            "SELECT name FROM sqlite_master WHERE type='index' AND name=?",
            [name]);
        expect(r, isNotEmpty, reason: name);
      }
    });

    test('الاستعلامان يستعملان الفهرسَ (INDEXED BY يفشل لو لم يتطابق التعبير)', () {
      final a = db
          .query(
              'EXPLAIN QUERY PLAN SELECT id FROM prosthetics INDEXED BY '
              "idx_pros_jlabname WHERE json_extract(data, '\$.labName') IN (?)",
              ['نور'])
          .map((r) => '${r['detail']}')
          .join(' | ');
      expect(a, contains('idx_pros_jlabname'));
      final b = db
          .query(
              'EXPLAIN QUERY PLAN SELECT id FROM records INDEXED BY '
              'idx_records_debtid WHERE debtId IN (?)',
              ['x'])
          .map((r) => '${r['detail']}')
          .join(' | ');
      expect(b, contains('idx_records_debtid'));
    });

    test('إعادةُ فتح القاعدة (تشغيلُ الهجرة ثانيةً) آمنةٌ والفهرسان باقيان', () {
      db.close();
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
          encryptionKey: 'c' * 64);
      db.setOwnerUid(_owner);
      for (final name in ['idx_pros_jlabname', 'idx_records_debtid']) {
        expect(
            db.query("SELECT name FROM sqlite_master WHERE name=?", [name]),
            isNotEmpty);
      }
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('الفترةُ ومدىً فاسد', () {
    test('labsEffectivePeriod / labsRangeOf', () {
      expect(labsEffectivePeriod('2026-08', null), '2026-08');
      expect(labsEffectivePeriod('2026-08', '2025'), '2025');
      expect(labsEffectivePeriod('2026-08', 'x'), '2026-08');
      expect(labsRangeOf('2026-12'), (from: '2026-12', toExcl: '2027-01'));
      expect(labsRangeOf('2026'), (from: '2026-01', toExcl: '2027-01'));
    });

    test('شهرٌ فاسدٌ ⇒ لا صفوفَ (لا مسحَ للجدول)', () {
      seed();
      expect(labsPeriodProsthetics(repos, _labs, labsRangeOf('bad')), isEmpty);
      expect(labsPeriodProsthetics(repos, const [], labsRangeOf('2026-08')),
          isEmpty);
    });
  });
}
