/// م470 — المرحلة 1: بطاقاتُ العيادات وشاراتُ الديون بلا التاريخ كلِّه.
///
/// ثلاثةُ ادّعاءاتٍ وكلٌّ بشاهده:
///
/// ١) `clinicCards` الخطّية = نسختُها التربيعيةُ القديمة **حرفياً** (نسخةٌ
///    مرجعيةٌ منسوخةٌ هنا كما كانت قبل م470).
/// ٢) مصدرُ الشهر المقصور [clinicCardTables] = الجداولُ الكاملة لكلِّ حقلٍ
///    في كلِّ بطاقة — ومنها حالاتُ م299 العابرةُ للشهور.
/// ٣) `clinicPatients` بدلو الديون = المسحُ القديمُ لكلِّ مريض.
/// و[triHistoryCandidates] الكسولة = الجدولُ الكامل لـ`triHasVisibleHistory`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/locked_services.dart'
    show isDocumentationOnly;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show triHistoryCandidates;
import 'package:dental_clinic_flutter/features/settings/analyses3.dart'
    show triHasVisibleHistory;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef JMap = Map<String, Object?>;

const _owner = 'm470-owner';
const _clinics = ['ع١', 'ع٢', 'ع٣'];

String _live(String path) => File(path).readAsLinesSync().where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    }).join('\n');

/// 🔴 النسخةُ المرجعية: `clinicCards` **كما كانت قبل م470** حرفياً
/// (`debts.any` لكلِّ صف). لا تُعدَّل — هي الشاهد.
List<ClinicCard> _clinicCardsRef({
  required List<String> clinics,
  required String month,
  required List<JMap> records,
  required List<JMap> prosthetics,
  required List<JMap> debts,
}) {
  final prosIds = {for (final p in prosthetics) '${p['id']}'};
  final allRecs = [...records, ...prosthetics];
  final monthRecs = [
    for (final r in allRecs)
      if ('${r['date'] ?? ''}'.length >= 7 &&
          '${r['date']}'.substring(0, 7) == month &&
          !jsTruthy(r['isAnalysis']) &&
          !isDocumentationOnly(r['service']) &&
          !jsTruthy(r['isDebtPayment']))
        r,
  ];
  return [
    for (final name in clinics)
      () {
        final cRecs = [
          for (final r in monthRecs)
            if (r['clinic'] == name) r,
        ];
        final patients = <String>{
          for (final r in cRecs)
            if (jsTruthy(r['name'])) '${r['name']}',
        };
        num income = 0;
        for (final r in cRecs) {
          final isPros = prosIds.contains('${r['id']}');
          final hasDebt = isPros
              ? debts.any((d) => d['prostheticId'] == r['id'])
              : debts.any((d) => d['recordId'] == r['id']);
          if (hasDebt) continue;
          income += recordAmount(r);
        }
        num debtPayments = 0;
        for (final r in records) {
          if (jsTruthy(r['isDebtPayment']) &&
              r['clinic'] == name &&
              '${r['date'] ?? ''}'.length >= 7 &&
              '${r['date']}'.substring(0, 7) == month) {
            debtPayments += jsNumOr0(r['amount']);
          }
        }
        final cDebts = [
          for (final d in debts)
            if (d['clinic'] == name && d['status'] != 'paid') d,
        ];
        return ClinicCard(
          name: name,
          patientCount: patients.length,
          visitCount: cRecs.length,
          income: income + debtPayments,
          debtCount: cDebts.length,
        );
      }(),
  ];
}

List<String> _fp(List<ClinicCard> cards) => [
      for (final c in cards)
        '${c.name}: مرضى=${c.patientCount} زيارات=${c.visitCount} '
            'دخل=${(c.income * 100).round()} ديون=${c.debtCount}',
    ];

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m470_cards_');
    db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
        encryptionKey: 'c' * 64);
    db.setOwnerUid(_owner);
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  List<JMap> all(BaseRepository r) => r.getAll().cast<JMap>();

  /// عيّنةٌ عدائية: كلُّ ما يمكن أن يُفسد مصدراً مقصوراً.
  void seed() {
    // صفوفُ الشهر العادية في عياداتٍ مختلفة.
    for (var i = 0; i < 12; i++) {
      repos.records.upsert({
        'id': 'r$i',
        'name': 'مريض${i % 5}',
        'clinic': _clinics[i % 3],
        'date': '2026-08-${(i + 1).toString().padLeft(2, '0')}',
        'amount': 100 + i,
        'service': 'حشوة',
      });
    }
    // صفوفٌ من شهورٍ أخرى — لا تدخل البطاقة.
    repos.records.upsert({
      'id': 'r-jul', 'name': 'قديم', 'clinic': 'ع١', 'date': '2026-07-31',
      'amount': 9999, 'service': 'حشوة',
    });
    repos.records.upsert({
      'id': 'r-sep', 'name': 'لاحق', 'clinic': 'ع١', 'date': '2026-09-01',
      'amount': 8888, 'service': 'حشوة',
    });
    // 🔴 م299/٢: دَينُ مايو يشير لصفِّ أغسطس ⇒ الصفُّ خارجَ الدخل.
    repos.records.upsert({
      'id': 'rec-aug', 'name': 'د', 'clinic': 'ع١', 'date': '2026-08-10',
      'amount': 2000, 'service': 'تلبيسة',
    });
    repos.debts.upsert({
      'id': 'debt-may', 'name': 'د', 'clinic': 'ع١', 'recordId': 'rec-aug',
      'date': '2026-05-01', 'status': 'paid', 'remaining': 0,
    });
    // 🔴 م299/٣: دَينُ تركيبةٍ عابرٌ للشهور.
    repos.prosthetics.upsert({
      'id': 'pros-aug', 'name': 'هـ', 'clinic': 'ع٢', 'date': '2026-08-12',
      'total': 3000, 'prosType': 'زركون',
    });
    repos.debts.upsert({
      'id': 'debt-jun', 'name': 'هـ', 'clinic': 'ع٢',
      'prostheticId': 'pros-aug', 'date': '2026-06-01', 'status': 'open',
      'remaining': 1500,
    });
    // تركيبةٌ بلا دَينٍ ⇒ دخلٌ كامل.
    repos.prosthetics.upsert({
      'id': 'pros-free', 'name': 'و', 'clinic': 'ع٣', 'date': '2026-08-20',
      'total': 700, 'prosType': 'متحرك',
    });
    // دفعاتُ ديونٍ في الشهر (تدخل الدخل) وخارجه (لا تدخل).
    repos.records.upsert({
      'id': 'pay-aug', 'name': 'د', 'clinic': 'ع١', 'date': '2026-08-15',
      'amount': 250, 'isDebtPayment': true, 'service': 'دفعة',
    });
    repos.records.upsert({
      'id': 'pay-jul', 'name': 'د', 'clinic': 'ع١', 'date': '2026-07-15',
      'amount': 777, 'isDebtPayment': true, 'service': 'دفعة',
    });
    // تحليلٌ وتوثيقٌ ⇒ خارجَ البطاقة.
    repos.records.upsert({
      'id': 'an-aug', 'name': 'ز', 'clinic': 'ع٢', 'date': '2026-08-03',
      'amount': 40, 'isAnalysis': 'tri', 'service': 'تحليل',
    });
    repos.records.upsert({
      'id': 'doc-aug', 'name': 'ح', 'clinic': 'ع٣', 'date': '2026-08-04',
      'amount': 0, 'service': 'مراجعة',
    });
    // ديونٌ مفتوحةٌ من سنينَ مضت ⇒ تُعدّ في «ديون العيادة» بلا قيدِ شهر.
    for (final (id, st) in [
      ('open-2019', 'open'),
      ('null-2020', null),
      ('empty-2021', ''),
      ('paid-2022', 'paid'),
      ('partial-2023', 'partial'),
    ]) {
      repos.debts.upsert({
        'id': id, 'name': 'دين$id', 'clinic': 'ع٣',
        'date': '${id.split('-').last}-03-01',
        'status': ?st, 'remaining': 300,
      });
    }
    // محذوفٌ ⇒ لا يُعدّ.
    repos.debts.upsert({
      'id': 'deleted-debt', 'name': 'x', 'clinic': 'ع١', 'status': 'open',
      'remaining': 50, 'date': '2024-01-01',
    });
    db.execute("UPDATE debts SET _deleted = 1 WHERE id = 'deleted-debt'");
    // حسابٌ آخر ⇒ لا يُعدّ.
    db.execute(
        "INSERT INTO debts (id, status, _deleted, owner_uid, data) "
        "VALUES ('foreign', 'open', 0, 'someone-else', ?)",
        [jsonEncode({'name': 'غريب', 'clinic': 'ع١', 'remaining': 1})]);
  }

  // ════════════════════════════════════════════════════════════════════
  group('م470/١ — clinicCards الخطّية = التربيعيةُ القديمة', () {
    test('على الجداول الكاملة لكلِّ شهر', () {
      seed();
      for (final m in ['2026-07', '2026-08', '2026-09', '2019-03']) {
        final args = (
          r: all(repos.records),
          p: all(repos.prosthetics),
          d: all(repos.debts),
        );
        expect(
          _fp(clinicCards(
              clinics: _clinics, month: m, records: args.r,
              prosthetics: args.p, debts: args.d)),
          _fp(_clinicCardsRef(
              clinics: _clinics, month: m, records: args.r,
              prosthetics: args.p, debts: args.d)),
          reason: m,
        );
      }
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٢ — 🔴 المصدرُ المقصور = الجداولُ الكاملة', () {
    test('كلُّ حقلٍ في كلِّ بطاقة، عبر شهورٍ عدّة', () {
      seed();
      for (final m in ['2026-06', '2026-07', '2026-08', '2026-09', '2019-03']) {
        final full = _clinicCardsRef(
          clinics: _clinics, month: m,
          records: all(repos.records),
          prosthetics: all(repos.prosthetics),
          debts: all(repos.debts),
        );
        final tb = clinicCardTables(repos, m);
        final scoped = clinicCards(
          clinics: _clinics, month: m, records: tb.records,
          prosthetics: tb.prosthetics, debts: tb.debts,
        );
        expect(_fp(scoped), _fp(full), reason: m);
      }
    });

    test('شاهدٌ سالب: قصرُ الديون على الشهر يُدخل دخلاً مرّتين (قيدُ م299)', () {
      seed();
      const m = '2026-08';
      final tb = clinicCardTables(repos, m);
      final wrong = clinicCards(
        clinics: _clinics, month: m, records: tb.records,
        prosthetics: tb.prosthetics,
        debts: repos.debts.getByJsonDateRange('2026-08', '2026-09').cast(),
      );
      final right = clinicCards(
        clinics: _clinics, month: m, records: tb.records,
        prosthetics: tb.prosthetics, debts: tb.debts,
      );
      expect(_fp(wrong), isNot(_fp(right)),
          reason: 'لو تطابقا لما ميّزت العيّنةُ الديونَ العابرة للشهور');
    });

    test('المصدرُ لا يحمل صفوفَ شهورٍ أخرى إلا ما يلزم', () {
      seed();
      final tb = clinicCardTables(repos, '2026-08');
      final recIds = tb.records.map((r) => r['id']).toSet();
      expect(recIds.contains('r-jul'), isFalse);
      expect(recIds.contains('r-sep'), isFalse);
      final debtIds = tb.debts.map((d) => d['id']).toSet();
      expect(debtIds, containsAll(['debt-may', 'debt-jun', 'open-2019']));
      expect(debtIds.contains('paid-2022'), isFalse,
          reason: 'دَينٌ مسدَّدٌ غيرُ مرتبطٍ بصفِّ الشهر لا يلزم');
      expect(debtIds.contains('deleted-debt'), isFalse);
      expect(debtIds.contains('foreign'), isFalse);
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٣ — الديونُ المفتوحة بفهرس status', () {
    test('= شرطُ دارت الأصليّ على الجدول الكامل', () {
      seed();
      final want = {
        for (final d in all(repos.debts))
          if (d['status'] != 'paid') d['id'],
      };
      expect(openDebtsSuperset(repos).map((d) => d['id']).toSet(), want);
    });

    test('يستعمل الفهرسَ لا مسحاً', () {
      final oc = db.ownerClause();
      final plan = db
          .query(
              'EXPLAIN QUERY PLAN SELECT * FROM debts INDEXED BY '
              "idx_debts_status WHERE _deleted = 0 AND status IS NULL${oc.sql}",
              oc.params)
          .map((r) => '${r['detail']}')
          .join(' | ');
      expect(plan, contains('idx_debts_status'));
    });

    test('🔴 الحارسُ البنيويّ: `status` لا يدخل الكتلةَ أبداً', () {
      repos.debts.upsert({'id': 'g1', 'name': 'س', 'status': 'paid'});
      final raw = db.queryFirst("SELECT data, status FROM debts WHERE id='g1'")!;
      expect(raw['status'], 'paid');
      expect('${raw['data'] ?? ''}'.contains('"status"'), isFalse,
          reason: 'لو دخلت الكتلةَ لغلبت العمودَ عند الدمج فبطل فهرسُه');
      final offenders = [
        for (final f in Directory('lib')
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart')))
          if (RegExp(r'INSERT\s+(OR\s+\w+\s+)?INTO\s+debts', caseSensitive: false)
              .hasMatch(_live(f.path)))
            f.path,
      ];
      expect(offenders, isEmpty,
          reason: 'كتابةٌ خامٌ إلى الديون تتجاوز prepareForStorage');
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٤ — clinicPatients بدلو الديون = المسحُ القديم', () {
    test('شارةُ الدين لكلِّ مريضٍ في كلِّ عيادة', () {
      seed();
      // سميّان بهاتفين ودَينٌ لأحدهما فقط.
      repos.records.upsert({
        'id': 'sam1', 'name': 'سمي', 'clinic': 'ع١', 'date': '2026-08-02',
        'amount': 10, 'phone': '0911111111', 'service': 'حشوة',
      });
      repos.records.upsert({
        'id': 'sam2', 'name': 'سمي', 'clinic': 'ع١', 'date': '2026-08-03',
        'amount': 10, 'phone': '0922222222', 'service': 'حشوة',
      });
      repos.debts.upsert({
        'id': 'sam-debt', 'name': 'سمي', 'clinic': 'ع١', 'status': 'open',
        'remaining': 90, 'phone': '0922222222', 'date': '2026-08-03',
      });
      final r = all(repos.records), q = all(repos.prosthetics),
          d = all(repos.debts);
      final map = buildPatientMap(r, q, d, collectEntries: false);
      final idx = IdentityIndex(r, q, d);
      for (final c in _clinics) {
        final rows = clinicPatients(c,
            patientMap: map, records: r, prosthetics: q, debts: d);
        for (final row in rows) {
          final ref = d.any((x) =>
              x['name'] == row.agg.name &&
              '${x['clinic'] ?? ''}' == c &&
              x['status'] != 'paid' &&
              rowMatchesIdentity(x, row.agg.identity, idx));
          expect(row.hasDebt, ref, reason: '$c/${row.agg.name}');
        }
      }
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٥ — صفوفُ التحاليل الكسولة = الجدولُ الكامل', () {
    Map<String, Object?> cfg(bool enabled, String? off) => {
          'analyses3': {'enabled': enabled, 'disabledOn': ?off},
        };

    test('كلُّ تركيبةٍ من الإعداد والتواريخ الحدّية', () {
      for (final (id, date, tri) in [
        ('a1', '2026-03-01', 'tri'),
        ('a2', ' 2026-05-10', 'tri'), // مسافةٌ بادئة
        ('a3', '2026-06-15 ', 'tri'), // مسافةٌ لاحقة = يومُ الإيقاف
        ('a4', '2026-09-01', 'tri'),
        ('a5', '2026-01-01', null), // ليس تحليلاً
        ('a6', '', 'tri'),
      ]) {
        repos.records.upsert({
          'id': id, 'name': 'ت', 'clinic': 'ع١', 'date': date,
          'amount': 1, 'isAnalysis': ?tri,
        });
      }
      for (final c in [
        cfg(true, null),
        cfg(false, null),
        cfg(false, '2026-06-15'),
        cfg(false, '2026-02-01'),
        cfg(false, '2025-01-01'),
        cfg(false, '2026-05-10'),
      ]) {
        expect(
          triHasVisibleHistory(c, triHistoryCandidates(repos, c)),
          triHasVisibleHistory(c, all(repos.records)),
          reason: '$c',
        );
      }
    });

    test('ولا استعلامَ أصلاً حين الميزةُ مفعّلة (كسولٌ فعلاً)', () {
      db.execute('DROP TABLE records');
      // لو جرى الاستعلامُ لرمى «no such table».
      expect(
          triHasVisibleHistory(
              cfg(true, null), triHistoryCandidates(repos, cfg(true, null))),
          isTrue);
    });
  });

  // ════════════════════════════════════════════════════════════════════
  group('م470/٦ — حرّاسُ المصدر', () {
    test('بوابةُ الهاتف ولوحةُ الكمبيوتر: البطاقاتُ من المزوّد المقصور', () {
      final phone = _live(
        'lib/features/patients/patients_tab.dart',
      ).replaceAll(RegExp(r'\s+'), '');
      final desk = _live(
        'lib/features/desktop/screens/records_desktop.dart',
      ).replaceAll(RegExp(r'\s+'), '');
      expect(desk.contains('moneyTablesProvider'), isFalse);
      expect(desk.contains('ref.watch(clinicCardsProvider(clinicCardsKeyOf('),
          isTrue);
      expect(phone.contains('ref.watch(clinicCardsProvider(clinicCardsKeyOf('),
          isTrue);
      // في الهاتف لا يبقى `moneyTablesProvider` إلا في مخرج الطوارئ داخل
      // المزوّد وفي `clinicRowsProvider` (قائمةُ العيادة المرشَّحة — م470/ب).
      final uses = RegExp(r'ref\.watch\(moneyTablesProvider\)')
          .allMatches(phone)
          .length;
      expect(uses, 2, reason: 'مخرجُ الطوارئ + clinicRowsProvider فقط');
    });

    test('🔴 خريطةُ المرضى لا تُبنى عند فتح البوابة بلا بحث', () {
      final phone = _live('lib/features/patients/patients_tab.dart');
      // 🔴 م472/P1 — استُخرج البحثُ المقصورُ من صيغةٍ ثلاثيةٍ إلى
      // `if (searching) { … }`، فصار الحارسُ يبحث عن صيغةٍ لم تبقَ. والنيةُ
      // نفسُها تُؤكَّد بنيوياً: الخريطةُ تُهيَّأ **فارغةً** (const) خارج الفرع،
      // ولا تُراقَب (`ref.watch(patientMapProvider)`) إلا **بعد** دخول فرع
      // البحث ⇒ فتحُ البوابة بلا بحثٍ لا يبني الخريطة.
      final init = phone.indexOf(
          'Map<String, PatientAgg> patientMap = const <String, PatientAgg>{};');
      final branch = phone.indexOf('if (searching) {');
      // S2-B: المشاهدةُ صارت ملاذاً بعد المسار المقصور (`scoped ?? ref.watch(…)`).
      final watch = RegExp(
              r'patientMap = (?:\w+ \?\? )?ref\.watch\(patientMapProvider\)')
          .firstMatch(phone)
          ?.start ??
          -1;
      expect(init, greaterThanOrEqualTo(0),
          reason: 'التهيئةُ الفارغةُ هي ضمانُ عدمِ البناء');
      expect(branch, greaterThanOrEqualTo(0));
      final anyWatch = phone.indexOf('patientMapProvider', init);
      expect(anyWatch == -1 || watch > branch, isTrue,
          reason: 'إمّا استبعاد patientMapProvider كلياً أو داخل فرع البحث فقط');
    });

    test('clinicCardsProvider عائلةٌ بلا autoDispose (قيدُ م299)', () {
      final phone = _live('lib/features/patients/patients_tab.dart');
      expect(
          phone.contains('Provider.family<List<ClinicCard>, ClinicCardsKey>('),
          isTrue);
    });

    test('🔴 ولا يراقب قوائمَ الإعدادات بداخله (setState during build)', () {
      // القائمةُ الجديدةُ عند كلِّ تغيّرٍ في الإعدادات كانت تُبطله أثناء
      // بناءِ العودة من «الإعدادات» — أسقطت م6ر×2 وم4ج. فالشهرُ والعياداتُ
      // مفتاحٌ من الشاشة؛ وسلوكياً يحرسه m6r وm4c أنفسهما.
      final phone = _live('lib/features/patients/patients_tab.dart');
      final start = phone.indexOf('final clinicCardsProvider =');
      final body = phone.substring(start, phone.indexOf('\n});', start));
      for (final bad in [
        'clinicsProvider',
        'archivedClinicsShownProvider',
        'selectedMonthProvider',
        'appConfigProvider',
      ]) {
        expect(body.contains(bad), isFalse, reason: bad);
      }
    });
  });
}
