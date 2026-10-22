/// ف4/الديون — 🔴 **الدَّينُ وحدَه لا يُنشئ بطاقةَ مريض** (إصلاحُ الجذر).
///
/// ## ما يُثبت هنا
///
///   ١) **الشاهدُ السالب**: دَينٌ يتيمٌ (أصلُه غيرُ محليٍّ وصاحبُه غيرُ مسجَّل)
///      ودفعةُ دَينٍ يتيمة **لا يلدان بطاقة** — لا في مصدر أسماء الصفحة
///      (`clinicOrderedNames`/`clinicOrderRows`) ولا في الخريطة
///      (`dropOrphanPatientGroups`) — بينما الخريطةُ الخامُ كانت تلدهما
///      بإجماليٍّ صفر (وهذا ما يجعل الشاهدَ يسقط لو أُزيل الحارس).
///   ٢) **مريضٌ مسجَّلٌ بدَينٍ مستقلٍّ قديم** (ما قبل م308) يبقى ظاهراً
///      بمدفوعه — وإسقاطُ التسجيل يُخفيه (فالتسجيلُ هو ما يُبقيه حقاً).
///   ٣) **تكافؤُ المال بالقرش** لكلِّ مريضٍ باقٍ: يدويّاً وعلى قاعدةٍ مزروعةٍ
///      بعشرين ألف صف.
///   ٤) **الهاتفُ والمكتب**: مزوّدُ صفحةِ العيادة (هاتف) ومزوّدُ صفحةِ
///      العيادات المدموجة (مكتب) ومزوّدُ الخريطة الكاملة — بلا بطاقةٍ يتيمة.
///   ٥) SQL يطابق دارت في ترتيب الأسماء بعد القاعدة الجديدة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/patients/orphan_groups.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart'
    show PatientAgg, activityPageNames, buildPatientMap;
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show
        clinicPageRowsProvider,
        clinicsPageKeyOf,
        clinicsPageRowsProvider,
        patientMapProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'finance/money_db_fixture.dart' show buildMoneyFixture;

typedef JMap = Map<String, Object?>;

/// بصمةٌ ماليّةٌ بالقرش لمجمِّع — كلُّ رقمٍ يراه المالك على البطاقة.
String _money(PatientAgg a) => [
      (a.total * 100).round(),
      (a.grossTotal * 100).round(),
      (a.debtTotal * 100).round(),
      (a.debtRemaining * 100).round(),
      (a.labTotal * 100).round(),
      (a.labPaid * 100).round(),
      a.visitCount,
      a.lastDate,
    ].join('|');

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('p4_orphan_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  void rec(
    String id,
    String name,
    String clinic, {
    String? date,
    int? act,
    num amount = 0,
    int isDebt = 0,
    int isDebtPayment = 0,
    String? debtId,
  }) {
    repos.records.upsertLocal(<String, Object?>{
      'id': id, 'name': name, 'clinic': clinic, 'patient_name': name,
      'date': ?date, '_activityAt': ?act, 'service': 'كشف', 'amount': amount,
      'isDebt': isDebt, 'isDebtPayment': isDebtPayment, 'debtId': ?debtId,
    });
  }

  void debt(
    String id,
    String name,
    String clinic, {
    required num total,
    num paid = 0,
    String? recordId,
    String? date,
  }) {
    repos.debts.upsertLocal(<String, Object?>{
      'id': id, 'patient_name': name, 'name': name, 'clinic': clinic,
      'total_amount': total, 'totalAmount': total,
      'paid_amount': paid, 'paidAmount': paid,
      'remaining': total - paid, 'status': paid > 0 ? 'partial' : 'unpaid',
      'recordId': ?recordId, 'date': ?date,
    });
  }

  void registered(String name) {
    repos.patients.upsertLocal(<String, Object?>{'id': name, 'name': name});
  }

  /// العيّنةُ العدائية:
  ///  • «سالم» (A): زيارةٌ مدفوعة + زيارةُ دَينٍ بدينها المرتبط + دفعتُه.
  ///    وفي (B) دَينٌ يتيمٌ له — اسمٌ نشيطٌ في A **غيرُ مسجَّل**.
  ///  • «يتيم» (A): دَينٌ أصلُه غيرُ محليّ، بلا ملفٍّ مسجَّل ⇒ يسقط.
  ///  • «قديم» (A): دَينٌ مستقلٌّ قديمٌ (بلا سجل) **لمريضٍ مسجَّل** ⇒ يبقى.
  ///  • «دفعة» (A): دفعةُ دَينٍ يتيمةٌ وحدَها ⇒ تسقط.
  ///  • «ريم» (A): تركيبةٌ وحدَها ⇒ تبقى (التركيبةُ مُنشِئ).
  void seed() {
    rec('r1', 'سالم', 'A', date: '2026-03-01', act: 5000, amount: 100);
    rec('r2', 'سالم', 'A',
        date: '2026-03-02', act: 6000, amount: 300, isDebt: 1, debtId: 'd1');
    debt('d1', 'سالم', 'A', total: 300, paid: 120.5, recordId: 'r2');
    rec('r3', 'سالم', 'A',
        date: '2026-03-09', act: 9000, amount: 120.5,
        isDebtPayment: 1, debtId: 'd1');
    debt('d4', 'سالم', 'B', total: 75, recordId: 'غائب-ب');

    debt('d2', 'يتيم', 'A', total: 200, recordId: 'غائب');

    registered('قديم');
    debt('d3', 'قديم', 'A', total: 500, paid: 50, date: '2025-12-01');

    rec('r4', 'دفعة', 'A',
        date: '2026-03-05', act: 7000, amount: 70,
        isDebtPayment: 1, debtId: 'غائب-٢');

    repos.prosthetics.upsertLocal(<String, Object?>{
      'id': 'p1', 'patient_name': 'ريم', 'name': 'ريم', 'clinic': 'A',
      'date': '2026-03-03', '_activityAt': 6500, 'total': 900,
    });
  }

  ({List<JMap> r, List<JMap> q, List<JMap> d}) tables() => (
        r: repos.records.getAll().cast<JMap>(),
        q: repos.prosthetics.getAll().cast<JMap>(),
        d: repos.debts.getAll().cast<JMap>(),
      );

  Map<String, PatientAgg> filtered({Set<String>? reg}) {
    final t = tables();
    return dropOrphanPatientGroups(
      buildPatientMap(t.r, t.q, t.d, collectEntries: false),
      records: t.r,
      prosthetics: t.q,
      debts: t.d,
      registeredNames: reg ?? repos.patients.registeredPatientNames(),
    );
  }

  Set<String> namesIn(Map<String, PatientAgg> m, String clinic) => {
        for (final a in m.values)
          if (a.clinic == clinic) a.name,
      };

  group('ف4 — مصدرُ أسماء الصفحة (SQL ودارت)', () {
    test('🔴 الشاهدُ السالب: الدَّينُ اليتيمُ ودفعتُه اليتيمةُ لا يُنشئان اسماً',
        () {
      seed();
      final sql = repos.patients.clinicOrderedNames('A');
      expect(sql, containsAll(['سالم', 'قديم', 'ريم']));
      expect(sql, isNot(contains('يتيم')),
          reason: '🔴 دَينٌ يتيمٌ بلا ملفٍّ مسجَّلٍ أنشأ بطاقةً بصفر');
      expect(sql, isNot(contains('دفعة')),
          reason: '🔴 دفعةُ دَينٍ يتيمةٌ أنشأت بطاقة');
      // B: «سالم» دَينُه هناك يتيمٌ وهو غيرُ مسجَّل ⇒ لا اسم.
      expect(repos.patients.clinicOrderedNames('B'), isEmpty);
    });

    test('SQL == دارت حرفياً بعد قاعدة المُنشِئ (A و B)', () {
      seed();
      for (final c in ['A', 'B']) {
        final rows = repos.patients.clinicOrderRows(c);
        expect(repos.patients.clinicOrderedNames(c),
            activityPageNames(rows, limit: rows.length),
            reason: 'اختلف ترتيبُ العيادة $c');
      }
    });

    test('نشاطُ الدفعة يبقى في مفتاحِ اسمٍ أنشأه غيرُها (لا تغيُّرَ ترتيب)',
        () {
      seed();
      // «سالم» أعلى نشاطاً (9000 من دفعته) من «دفعة» المحذوفة (7000)
      // ومن «ريم» (6500): فهو الأوّل — كما كان قبل الإصلاح.
      expect(repos.patients.clinicOrderedNames('A').first, 'سالم');
    });
  });

  group('ف4 — الخريطة: التسجيلُ والتكافؤ', () {
    test('🔴 الخريطةُ الخامُ تلد البطاقاتِ الصفريّة، والمرشِّحُ يُسقطها', () {
      seed();
      final t = tables();
      final raw = buildPatientMap(t.r, t.q, t.d, collectEntries: false);
      // الشاهد: بلا المرشِّح تظهر البطاقاتُ بصفر — وهو البلاغُ نفسُه.
      final orphan = raw.values.firstWhere((a) => a.name == 'يتيم');
      expect((orphan.total * 100).round(), 0);
      expect(raw.values.any((a) => a.name == 'دفعة'), isTrue);
      expect(raw.values.any((a) => a.name == 'سالم' && a.clinic == 'B'),
          isTrue);

      final f = filtered();
      expect(namesIn(f, 'A'), {'سالم', 'قديم', 'ريم'});
      expect(namesIn(f, 'B'), isEmpty,
          reason: '🔴 دَينٌ يتيمٌ في عيادةٍ أخرى لاسمٍ نشيطٍ أنشأ بطاقة');
    });

    test('مريضٌ مسجَّلٌ بدَينٍ مستقلٍّ قديم يبقى بمدفوعه — والتسجيلُ سببُ بقائه',
        () {
      seed();
      final f = filtered();
      final old = f.values.singleWhere((a) => a.name == 'قديم');
      expect((old.total * 100).round(), 5000);
      expect((old.debtRemaining * 100).round(), 45000);
      expect(old.visitCount, 1);
      // شاهدٌ سالبٌ ثانٍ: بلا التسجيل يسقط ⇒ التسجيلُ هو ما يُبقيه.
      expect(namesIn(filtered(reg: <String>{}), 'A'), isNot(contains('قديم')));
    });

    test('🔴 تكافؤُ المال بالقرش لكلِّ مريضٍ باقٍ (عيّنةٌ يدوية)', () {
      seed();
      final t = tables();
      final raw = buildPatientMap(t.r, t.q, t.d, collectEntries: false);
      // المرشِّحُ على **الخريطة الخام نفسِها** (لا على بناءٍ ثانٍ): الباقي كائنٌ واحد.
      final f = dropOrphanPatientGroups(
        raw,
        records: t.r,
        prosthetics: t.q,
        debts: t.d,
        registeredNames: repos.patients.registeredPatientNames(),
      );
      expect(f, isNotEmpty);
      for (final e in f.entries) {
        expect(identical(raw[e.key], e.value), isTrue,
            reason: 'المرشِّحُ يجب ألّا يعيد بناءَ مجمِّعٍ باقٍ');
        expect(_money(e.value), _money(raw[e.key]!));
      }
      final salem = f.values.singleWhere(
          (a) => a.name == 'سالم' && a.clinic == 'A');
      // 100 (زيارة) + 120.50 (مدفوعُ الدين المرتبط) — والدفعةُ لا تُضاعَف.
      expect((salem.total * 100).round(), 22050);
    });

    test('🔴 تكافؤُ المال بالقرش على قاعدةٍ مزروعة (20 ألف صف)', () {
      final fx = buildMoneyFixture(total: 20000);
      addTearDown(fx.dispose);
      final r = fx.repos.records.getAll().cast<JMap>();
      final q = fx.repos.prosthetics.getAll().cast<JMap>();
      final d = fx.repos.debts.getAll().cast<JMap>();
      final raw = buildPatientMap(r, q, d, collectEntries: false);
      for (final reg in [
        fx.repos.patients.registeredPatientNames(),
        <String>{}, // بلا تسجيلٍ إطلاقاً ⇒ تسقط مجموعاتُ الدَّين المجرّد كلُّها
      ]) {
        final f = dropOrphanPatientGroups(raw,
            records: r, prosthetics: q, debts: d, registeredNames: reg);
        for (final e in f.entries) {
          expect(_money(e.value), _money(raw[e.key]!),
              reason: 'تغيّر رقمٌ ماليٌّ لمريضٍ باقٍ: ${e.key}');
        }
        if (reg.isEmpty) {
          expect(f.length, lessThan(raw.length),
              reason: 'العيّنةُ بلا مجموعةِ دَينٍ مجرّد ⇒ التكافؤُ لا يفحص شيئاً');
        }
      }
    });
  });

  group('ف4 — المزوّدات: الهاتف والمكتب والخريطة الكاملة', () {
    ProviderContainer boot() {
      final c = ProviderContainer(
        overrides: [reposProvider.overrideWithValue(repos)],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('هاتف: صفحةُ العيادة بلا بطاقةٍ يتيمة', () {
      seed();
      final c = boot();
      final page = c.read(
          clinicPageRowsProvider((clinic: 'A', offset: 0, limit: 1 << 30)));
      final names = {for (final r in page.rows) r.agg.name};
      expect(names, {'سالم', 'قديم', 'ريم'});
      expect(page.totalNames, 3);
      final b = c.read(
          clinicPageRowsProvider((clinic: 'B', offset: 0, limit: 1 << 30)));
      expect(b.rows, isEmpty);
    });

    test('🔴 مكتب: العياداتُ المدموجة لا تُظهر دَينَ «سالم» اليتيمَ في B', () {
      seed();
      final c = boot();
      final page = c.read(clinicsPageRowsProvider((
        clinicsJoined: clinicsPageKeyOf(const ['A', 'B']),
        offset: 0,
        limit: 1 << 30,
      )));
      expect(
          page.rows.any((r) => r.agg.name == 'سالم' && r.agg.clinic == 'B'),
          isFalse,
          reason: '🔴 الاسمُ يُجلب عبر عياداته فوُلدت بطاقةُ B بصفر');
      expect(page.rows.where((r) => r.agg.clinic == 'A').length, 3);
    });

    test('الخريطةُ الكاملة (المسارُ القديم والبحثُ الشامل) بلا يتيم', () {
      seed();
      final c = boot();
      final map = c.read(patientMapProvider);
      final names = {for (final a in map.values) '${a.name}|${a.clinic}'};
      expect(names, {'سالم|A', 'قديم|A', 'ريم|A'});
    });
  });
}
