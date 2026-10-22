/// م470 — المرحلةُ 1: خروجُ `moneyTablesProvider` من شاشاتِ المال، **بصفرِ
/// فرق** في كلِّ موضعٍ حُوِّل.
///
/// ## ما يحرسه هذا الملف
///
/// لكلِّ موضعٍ: المسارُ القديمُ (الجداولُ الكاملة) = المسارُ الجديدُ (القراءةُ
/// المقصورة) — **بالدالّةِ النقيةِ نفسِها** على المجموعتين، حقلاً بحقلٍ
/// وترتيباً بترتيب:
///
///   ١) دفترُ اليوم: بحثُ «إضافة تحليل» بالمعرّف · دَينُ «تعديل السجل» ·
///      تقريرا الوردية والتقفيل (`todayLedgerRows` + `dayAnalysesTotals`).
///   ٢) مختبراتُ المكتب: `labCases` بحالتها المالية وتاريخِ حالتها ·
///      العدّادات · قيمُ الشهور.
///   ٣) الخزينة: `prosCaseRows` (الحالاتُ + دفعاتُ الشهور السابقة — م157) ·
///      `prosCaseDetailRows` (جدولُ تفاصيل الحالة وطباعتُه).
///   ٤) كشفُ الحساب لمدىً حرٍّ بكلِّ فلاتره.
///
/// ## 🔴 والحالاتُ العدائيةُ التي يزرعها بيده (المولّدُ لا يولّدها)
///
///   • **دَينٌ مكرَّرُ الرابطِ أسبقُ في ترتيب الجدول** (`rowid` سالب) — أوّلُ
///     مطابقٍ يجب أن يبقى هو هو ⇒ يحرس «بترتيب الجدول».
///   • **شواهدُ محذوفةٌ وصفوفُ حسابٍ آخر** على الروابط نفسِها — يجب ألّا تظهر.
///   • **صفٌّ بلا مالك** (`owner_uid IS NULL`، صفوفٌ قديمة) — يجب أن يظهر.
///   • **رابطٌ رقميٌّ في الكتلة** (`recordId: 4704704`) تقارنه الشاشةُ نصّاً.
///   • **دفعةُ دينٍ عابرةٌ للشهور** على تركيبةٍ من شهرٍ سابق (قيدُ م157).
///   • **تحليلٌ مالُه متأخّرٌ ومبكّر** (م101) منسوبٌ لموظف.
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart'
    show
        analysesRegistryRows,
        analysesRegistryRowsProvider,
        scopedAnalysesReadsProvider;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart'
    hide JMap;
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart'
    hide JMap;
import 'package:dental_clinic_flutter/features/labs/labs_logic.dart'
    hide JMap;
import 'package:dental_clinic_flutter/features/records/home_logic.dart'
    show dayAnalysesTotals, todayLedgerRows;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

const _owner = 'money-fixture-owner';
const _labs = ['مختبر النور', 'مختبر الأمل', 'مختبر دنتال', 'مختبر غائب', ''];

String _shiftDay(String day, int days) {
  final d = DateTime.parse(day).add(Duration(days: days));
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

/// إدخالٌ خامٌّ **بـrowid صريح** — السالبُ يضع الصفَّ أوّلَ الجدول.
void _seedAt(MoneyFixture fx, String table, int rowid, JMap row) {
  final keys = row.keys.toList();
  fx.db.db.execute(
    'INSERT INTO $table (rowid, ${keys.join(', ')}) '
    'VALUES (?, ${List.filled(keys.length, '?').join(', ')})',
    [rowid, for (final k in keys) row[k]],
  );
}

String _caseFp(ProsCaseRow r) => [
      r.id, r.debtId, r.date, r.name, r.patientId, r.clinic, r.lab, r.work,
      r.units, r.total, r.paid, r.remaining, r.labShare, r.isDebtPay,
      r.otherMonthPays.map((p) => '${p.date}:${p.amount}').join(','),
    ].join('|');

String _labFp(LabCase c) =>
    '${c.row['id']}|${c.financialStatus}|${c.statusDate}';

/// الكودُ الحيُّ بلا أسطرِ التعليق.
String _live(String path) => [
      for (final l in File(path).readAsLinesSync())
        if (!l.trimLeft().startsWith('//')) l,
    ].join('\n');

void main() {
  group('م470 — شاشاتُ المال بلا `moneyTablesProvider`', () {
    late MoneyFixture fx;
    late ProviderContainer c; // المفاتيحُ مُشغَّلة (الافتراضُ المشحون)
    late String xDay; // يومُ الدفعة العابرة
    late JMap p0; // تركيبةٌ دَينيةٌ ذاتُ دفعةٍ عابرةٍ للشهور
    late JMap d0;

    List<JMap> fullR() => fx.repos.records.getAll().cast<JMap>();
    List<JMap> fullP() => fx.repos.prosthetics.getAll().cast<JMap>();
    List<JMap> fullD() => fx.repos.debts.getAll().cast<JMap>();

    setUpAll(() {
      fx = buildMoneyFixture();
      String blob(JMap m) => jsonEncode(m);

      // ── تركيبةٌ دَينيةٌ ودَينُها، ودفعةٌ عليها بعد شهرين ────────────────
      d0 = fx.debts.firstWhere((d) =>
          d['type'] == 'prosthetic' &&
          d['prostheticId'] != null &&
          fx.prosthetics.any((p) => p['id'] == d['prostheticId']));
      p0 = fx.prosthetics.firstWhere((p) => p['id'] == d0['prostheticId']);
      final pDay = '${p0['date']}';
      xDay = _shiftDay(pDay, 62);
      final clinic = '${p0['clinic']}';

      JMap rec(String id, String date, JMap cols, JMap data,
              {String? owner = _owner, int deleted = 0}) =>
          {
            'id': id,
            'owner_uid': owner,
            'patient_name': '${data['name'] ?? ''}',
            'date': date,
            'service': 'تركيبات (دفعة دين)',
            'amount': 10,
            'clinic': clinic,
            '_deleted': deleted,
            ...cols,
            'data': blob(data),
          };
      seedRawRows(fx.db, 'records', [
        // الدفعةُ العابرةُ نفسُها — حيّة.
        rec('m470-xpay', xDay, {'isDebtPayment': 1, 'debtId': d0['id'],
            'payment': 'كاش'}, {'name': p0['name'], 'payment': 'كاش',
            '_docAmount': 5, 'createdAt': 11}),
        // صفٌّ بلا مالك (قديم) على الدَّين نفسِه — يجب أن يظهر في المسارين.
        rec('m470-legacy', xDay, {'isDebtPayment': 1, 'debtId': d0['id'],
            'payment': 'تحويل'}, {'name': p0['name'], 'createdAt': 12},
            owner: null),
        // شاهدٌ محذوفٌ وصفُّ حسابٍ آخر — بتاريخٍ أحدثَ من كلِّ شيء.
        rec('m470-dead', _shiftDay(xDay, 3), {'isDebtPayment': 1,
            'debtId': d0['id'], 'payment': 'كاش'}, {'name': 'محذوف'},
            deleted: 1),
        rec('m470-alien', _shiftDay(xDay, 4), {'isDebtPayment': 1,
            'debtId': d0['id'], 'payment': 'كاش'}, {'name': 'غريب'},
            owner: 'someone-else'),
        // زيارةٌ دَينيةٌ بمعرّفٍ رقميِّ النصّ — رابطُ دَينها رقمٌ في الكتلة.
        rec('4704704', xDay, {'isDebt': 1, 'payment': 'دين'},
            {'name': 'معرّفٌ رقمي', 'createdAt': 13}),
        // تحليلٌ مالُه متأخّر (تاريخُه أمسِ ويُقبض يومَ xDay) لموظف،
        // وآخرُ مبكّر (يومُه xDay ويُقبض غداً)، وثالثٌ بلا يومِ دخل.
        rec('m470-an-late', _shiftDay(xDay, -1), {'payment': 'كاش'}, {
          'name': 'تحليلٌ متأخّر', 'isAnalysis': 1, 'incomeDate': xDay,
          'createdBy': 'staff-a', 'createdAt': 14,
        }),
        rec('m470-an-early', xDay, {'payment': 'تحويل'}, {
          'name': 'تحليلٌ مبكّر', 'isAnalysis': true,
          'incomeDate': _shiftDay(xDay, 1), 'createdBy': 'staff-a',
        }),
        rec('m470-an-none', xDay, {'payment': 'كاش'}, {
          'name': 'تحليلٌ بلا يوم', 'isAnalysis': 1, 'incomeDate': 'none',
        }),
        // تاريخٌ بساعة: أكبرُ نصّاً من `to` فيستبعده الكشفُ في المسارين.
        rec('m470-clock', '${xDay}T09:30', {'payment': 'كاش'},
            {'name': 'بساعة'}),
      ]);

      JMap debt(String id, JMap data, {String? owner = _owner, int del = 0}) =>
          {
            'id': id,
            'owner_uid': owner,
            'patient_name': '${data['name'] ?? ''}',
            'total_amount': 300,
            'paid_amount': 0,
            'remaining': 77,
            'status': 'unpaid',
            '_deleted': del,
            'data': blob(data),
          };
      final dupData = {
        'name': p0['name'], 'type': 'prosthetic', 'prostheticId': p0['id'],
        'date': pDay, 'clinic': clinic, 'remaining': 77, 'installments': [],
      };
      // 🔴 نسخٌ مكرَّرةُ الرابط **أسبقُ في ترتيب الجدول** من دَينِها الأصلي:
      // الحيّةُ يجب أن تفوز في المسارين، والمحذوفةُ والغريبةُ لا تظهران.
      _seedAt(fx, 'debts', -30, debt('m470-dup-alien', dupData,
          owner: 'someone-else'));
      _seedAt(fx, 'debts', -20, debt('m470-dup-dead', dupData, del: 1));
      _seedAt(fx, 'debts', -10, debt('m470-dup-early', dupData));
      // رابطٌ رقميٌّ (أسبق) ونصّيٌّ (لاحق) للزيارة '4704704'.
      _seedAt(fx, 'debts', -40, debt('m470-numlink',
          {'name': 'معرّفٌ رقمي', 'type': 'record', 'recordId': 4704704,
           'date': xDay}));
      seedRawRows(fx.db, 'debts', [
        debt('m470-strlink', {'name': 'معرّفٌ رقمي', 'type': 'record',
            'recordId': '4704704', 'date': xDay}),
      ]);
      // تركيبةٌ باسمِ مختبرٍ فارغ — والإعداداتُ تحمل `''` (لا يُسقط).
      seedRawRows(fx.db, 'prosthetics', [
        {
          'id': 'm470-nolab',
          'owner_uid': _owner,
          'patient_name': 'بلا مختبر',
          'date': xDay,
          'clinic_id': clinic,
          '_deleted': 0,
          'data': blob({'name': 'بلا مختبر', 'labName': '', 'clinic': clinic,
              'total': 90, 'labValue': 30, 'payment': 'كاش'}),
        },
      ]);
      fx.db.db.execute('ANALYZE');

      c = ProviderContainer(overrides: [
        reposProvider.overrideWithValue(fx.repos),
        scopedMonthReadsProvider.overrideWithValue(true),
        scopedDebtReadsProvider.overrideWithValue(true),
        scopedDayReadsProvider.overrideWithValue(true),
      ]);
    });
    tearDownAll(() {
      c.dispose();
      fx.dispose();
    });

    // ═══ ١) دفترُ اليوم ════════════════════════════════════════════════════
    test('١أ — «إضافة تحليل»: السجلُّ بالمعرّف = مسحُ الجدول', () {
      final full = fullR();
      final ids = <String>[
        for (var i = 0; i < full.length; i += 7) '${full[i]['id']}',
        '4704704', 'm470-dead', 'm470-alien', 'm470-legacy',
        '${p0['id']}', '${d0['id']}', 'غير-موجود',
      ];
      for (final id in ids) {
        expect(firstRecordWithId(recordsForIdLookup(fx.repos, id), id),
            firstRecordWithId(full, id),
            reason: '🔴 السجلُّ $id اختلف');
      }
      expect(firstRecordWithId(recordsForIdLookup(fx.repos, 'm470-dead'),
          'm470-dead'), isNull, reason: 'شاهدُ القبر لا يُقرأ');
    });

    test('١ب — 🔴 «تعديل السجل»: أوّلُ دَينٍ مطابقٍ هو هو', () {
      final full = fullD();
      var hits = 0;
      final entries = [
        for (final r in fullR()) (r, 'recordId'),
        for (final p in fullP()) (p, 'prostheticId'),
      ];
      for (final (e, link) in entries) {
        final id = '${e['id']}';
        final a = findEditDebt(full,
            link: link, rowId: id, eDebtId: e['debtId']);
        final b = findEditDebt(
            editDebtCandidates(fx.repos,
                link: link, rowId: id, eDebtId: e['debtId']),
            link: link,
            rowId: id,
            eDebtId: e['debtId']);
        expect(b, a, reason: '🔴 دَينُ $link=$id اختلف');
        if (a != null) hits++;
      }
      expect(hits, greaterThan(50), reason: 'بلا مطابقاتٍ لا يُثبت شيئاً');
      // الرابطُ الرقميُّ أسبقُ في الجدول ⇒ هو الفائز، والمسارُ الجديدُ يراه.
      final num = findEditDebt(
          editDebtCandidates(fx.repos,
              link: 'recordId', rowId: '4704704', eDebtId: null),
          link: 'recordId', rowId: '4704704', eDebtId: null);
      expect(num?['id'], 'm470-numlink');
      // الشاهدُ السالب: الجلبُ النصّيُّ وحدَه كان سيُسقطه فيفوز النصّيّ.
      expect(fx.repos.debts.getIdsByJsonFieldIn('recordId', ['4704704']),
          isNot(contains('m470-numlink')),
          reason: 'بلا القيمِ الرخوة يتغيّر الدَّينُ المختار صامتاً');
    });

    test('١ج — 🔴 تقريرا الوردية والتقفيل: جداولُ اليوم = الجداولُ الكاملة',
        () {
      final r = fullR(), p = fullP(), d = fullD();
      final days = <String>{
        xDay, _shiftDay(xDay, -1), _shiftDay(xDay, 1),
        for (var i = 0; i < r.length; i += 97) '${r[i]['date']}',
      }.where((s) => s.length == 10).toList();
      var lines = 0;
      for (final day in days) {
        final t = c.read(dayTablesForProvider(day));
        final a = todayLedgerRows(r, p, d, day: day);
        final b = todayLedgerRows(t.records, t.prosthetics, t.debts, day: day);
        String fp(List l) => [
              for (final x in l)
                '${x.id}|${x.kind}|${x.value}|${x.paid}|${x.remaining}|'
                    '${x.payment}|${x.clinic}|${x.name}|${x.timeMs}|${x.by}',
            ].join('\n');
        expect(fp(b), fp(a), reason: '🔴 سطورُ يوم $day اختلفت');
        lines += a.length;
        for (final by in ['', 'staff-a']) {
          final x = dayAnalysesTotals(r, day: day, by: by);
          final y = dayAnalysesTotals(t.records, day: day, by: by);
          expect(y.cash, x.cash, reason: '🔴 كاشُ تحاليل $day ($by)');
          expect(y.transfer, x.transfer, reason: '🔴 تحويلُ تحاليل $day');
        }
      }
      expect(lines, greaterThan(20));
      // التحليلُ المتأخّرُ داخلٌ فعلاً (وإلا فالمقارنةُ صفرٌ بصفر).
      expect(dayAnalysesTotals(r, day: xDay, by: 'staff-a').cash, 10);
    });

    // ═══ ٢) مختبراتُ المكتب ═════════════════════════════════════════════════
    test('٢ — 🔴 المختبرات: الحالاتُ وحالتُها وتاريخُها والعدّاداتُ هي هي', () {
      final r = fullR(), p = fullP(), d = fullD();
      final s = c.read(labsDeskTablesProvider(jsonEncode(_labs)));
      var cases = 0, collectedWithPays = 0;
      for (final lab in _labs) {
        for (final order in ['oldest', 'newest']) {
          final a = labCases(lab,
              prosthetics: p, debts: d, records: r, sortOrder: order);
          final b = labCases(lab,
              prosthetics: s.prosthetics,
              debts: s.debts,
              records: s.records,
              sortOrder: order);
          expect(b.map(_labFp).toList(), a.map(_labFp).toList(),
              reason: '🔴 حالاتُ $lab ($order) اختلفت');
          if (order == 'oldest') {
            cases += a.length;
            collectedWithPays += a
                .where((x) =>
                    x.financialStatus == 'محصّل' &&
                    x.statusDate != '${x.row['date']}')
                .length;
            expect(labTotalDebt(b), labTotalDebt(a));
          }
        }
        expect(labCasesCount(s.prosthetics, lab), labCasesCount(p, lab));
        for (final m in fx.months) {
          expect(labMonthValue(lab, prosthetics: s.prosthetics, month: m),
              labMonthValue(lab, prosthetics: p, month: m));
          expect(
              labMonthRows(lab, prosthetics: s.prosthetics, month: m)
                  .map((x) => x.id)
                  .toList(),
              labMonthRows(lab, prosthetics: p, month: m)
                  .map((x) => x.id)
                  .toList());
        }
      }
      expect(cases, greaterThan(20));
      expect(collectedWithPays, greaterThan(0),
          reason: 'تاريخُ الحالة من دفعاتها لم يُمتحن');
      expect(s.records.length, lessThan(r.length ~/ 2),
          reason: 'الصفوفُ **أقلُّ** فعلاً (وإلا فلا بند)');
    });

    // ═══ ٣) الخزينة ═════════════════════════════════════════════════════════
    test('٣أ — 🔴 `prosCaseRows`: روابطُ الشهر = الجدولان كاملين (م157)', () {
      final fd = fullD(), fp = fullP();
      var rows = 0, crossPays = 0, lostWithoutLinks = 0;
      for (final month in fx.months) {
        final tb = c.read(monthMoneyTablesProvider(month));
        final s = TreasurySlice(month,
            records: tb.records, prosthetics: tb.prosthetics, debts: tb.debts);
        for (final scopedDebts in [true, false]) {
          // مفتاحُ الديون مطفأٌ ⇒ ديونُ المصدرِ المقصورِ هي `getAll()` (عقدُ
          // `rangeMoneyTablesProvider`) — فتُحاكى هنا كما يراها الإنتاج.
          final src = scopedDebts
              ? tb
              : (records: tb.records, prosthetics: tb.prosthetics, debts: fd);
          final l = prosCaseLinkTables(fx.repos, src,
              scopedMonth: true, scopedDebts: scopedDebts);
          for (final cli in fx.clinics) {
            final a = prosCaseRows(s, cli,
                allDebts: fd, allPros: fp, doctorPct: 40);
            final b = prosCaseRows(s, cli,
                allDebts: l.debts, allPros: l.prosthetics, doctorPct: 40);
            expect(b.map(_caseFp).toList(), a.map(_caseFp).toList(),
                reason: '🔴 $month/$cli (scopedDebts=$scopedDebts)');
            if (scopedDebts) {
              rows += a.length;
              crossPays += a.where((x) => x.isDebtPay).length;
              // الشاهدُ السالب: تركيباتُ الشهر وحدَها تُسقط التركيبةَ الأمّ.
              final w = prosCaseRows(s, cli,
                  allDebts: fd, allPros: tb.prosthetics, doctorPct: 40);
              if (w.map(_caseFp).join() != a.map(_caseFp).join()) {
                lostWithoutLinks++;
              }
            }
          }
        }
      }
      expect(rows, greaterThan(20));
      expect(crossPays, greaterThan(0), reason: 'لا دفعةَ عابرةً ⇒ لم يُمتحن');
      expect(lostWithoutLinks, greaterThan(0),
          reason: 'الشاهدُ السالب لم يسقط ⇒ العيّنةُ لا تمتحن قيدَ م157');
      // الدَّينُ المكرَّرُ الأسبقُ هو المختارُ في المسارين.
      final m0 = '${p0['date']}'.substring(0, 7);
      final tb0 = c.read(monthMoneyTablesProvider(m0));
      final l0 = prosCaseLinkTables(fx.repos, tb0,
          scopedMonth: true, scopedDebts: true);
      final row = prosCaseRows(
              TreasurySlice(m0,
                  records: tb0.records,
                  prosthetics: tb0.prosthetics,
                  debts: tb0.debts),
              '${p0['clinic']}',
              allDebts: l0.debts,
              allPros: l0.prosthetics,
              doctorPct: 40)
          .firstWhere((x) => x.id == '${p0['id']}');
      expect(row.debtId, 'm470-dup-early');
      // 🔴 الشاهدُ السالب للترتيب: ديونُ الشريحة (`debtsForRange` — اتحادٌ
      // بلا ترتيبِ الجدول) تختار **الدَّينَ الأصليَّ** لا الأسبق ⇒ فلو أُعيد
      // استعمالُها لـ`allDebts` لتغيّر المدفوعُ والمتبقّي صامتاً.
      final wrong = prosCaseRows(
              TreasurySlice(m0,
                  records: tb0.records,
                  prosthetics: tb0.prosthetics,
                  debts: tb0.debts),
              '${p0['clinic']}',
              allDebts: tb0.debts,
              allPros: l0.prosthetics,
              doctorPct: 40)
          .firstWhere((x) => x.id == '${p0['id']}');
      expect(wrong.debtId, isNot('m470-dup-early'),
          reason: 'العيّنةُ لا تمتحن «بترتيب الجدول»');
    });

    test('٣ب — مخرجُ الطوارئ: المفتاحُ مطفأٌ ⇒ جدولا المصدر نفساهما', () {
      final tb = c.read(monthMoneyTablesProvider(fx.months.first));
      final l = prosCaseLinkTables(fx.repos, tb,
          scopedMonth: false, scopedDebts: true);
      expect(identical(l.debts, tb.debts), isTrue);
      expect(identical(l.prosthetics, tb.prosthetics), isTrue);
    });

    test('٣ج — 🔴 تفاصيلُ الحالة وطباعتُها: روابطُها = الجدولان كاملين', () {
      final fr = fullR(), fp = fullP();
      final all = <ProsCaseRow>[];
      for (final month in fx.months) {
        final tb = c.read(monthMoneyTablesProvider(month));
        final s = TreasurySlice(month,
            records: tb.records, prosthetics: tb.prosthetics, debts: tb.debts);
        for (final cli in fx.clinics) {
          all.addAll(prosCaseRows(s, cli,
              allDebts: fullD(), allPros: fp, doctorPct: 40));
        }
      }
      final batch = prosCaseDetailTables(
          fx.repos, [for (final k in all) prosCaseKeyOf(k)]);
      var detailRows = 0;
      for (final k in all) {
        final a =
            prosCaseDetailRows(k, allRecords: fr, allPros: fp, doctorPct: 40);
        final one = c.read(prosCaseDetailTablesProvider(prosCaseKeyOf(k)));
        final b = prosCaseDetailRows(k,
            allRecords: one.records, allPros: one.prosthetics, doctorPct: 40);
        final p = prosCaseDetailRows(k,
            allRecords: batch.records,
            allPros: batch.prosthetics,
            doctorPct: 40);
        expect(b, a, reason: '🔴 تفاصيلُ الحالة ${k.id} (الشاشة)');
        expect(p, a, reason: '🔴 تفاصيلُ الحالة ${k.id} (الطباعة)');
        detailRows += a.length;
      }
      expect(all.where((k) => k.debtId.isNotEmpty && !k.isDebtPay),
          isNotEmpty);
      expect(detailRows, greaterThan(all.length ~/ 2));
    });

    // ═══ ٤) كشفُ الحساب ═════════════════════════════════════════════════════
    test('٤ — 🔴 كشفُ الحساب: المدى المقصور = الجداولُ الكاملة بكلِّ فلتر', () {
      final r = fullR(), p = fullP(), d = fullD();
      final first = fx.months.first, last = fx.months.last;
      final ranges = <StatementRange>[
        (from: xDay, to: xDay),
        (from: '$first-01', to: '$last-31'),
        (from: '${first.substring(0, 4)}-06-15', to: '$last-10'),
        (from: _shiftDay(xDay, -40), to: xDay),
        (from: xDay, to: _shiftDay(xDay, -1)), // مقلوب ⇒ لا شيء
        (from: '', to: xDay), // حدٌّ أدنى فارغ ⇒ التاريخُ الغائبُ داخل
      ];
      final filters = <(Set<String>?, Set<String>?, String)>[
        (null, null, ''),
        ({'تركيبات'}, null, ''),
        ({'دفعات ديون', 'كاش'}, null, ''),
        ({'دين'}, {fx.clinics.first}, ''),
        (null, null, 'محمد'),
      ];
      String fp(List<StatementGroup> g) => [
            for (final x in g) '${x.clinic}|${x.total}|${x.patients}',
          ].join('\n');
      var rowsSeen = 0;
      for (final rg in ranges) {
        final viaProvider = c.read(statementTablesProvider(rg));
        final direct = statementTables(fx.repos,
            from: rg.from, to: rg.to, scopedDebts: false);
        for (final (cats, clinics, q) in filters) {
          final a = financialStatement(r, p, d,
              from: rg.from, to: rg.to,
              categories: cats, clinics: clinics, nameQuery: q);
          for (final s in [viaProvider, direct]) {
            final b = financialStatement(s.records, s.prosthetics, s.debts,
                from: rg.from, to: rg.to,
                categories: cats, clinics: clinics, nameQuery: q);
            expect(fp(b), fp(a), reason: '🔴 كشف $rg · $cats/$clinics/$q');
            expect(statementTotals(b), statementTotals(a));
          }
          rowsSeen += a.fold<int>(0, (n, g) => n + g.patients.length);
        }
      }
      expect(rowsSeen, greaterThan(100));
    });

    test('٤ب — مخرجُ الطوارئ: المفتاحُ مطفأٌ ⇒ المصدرُ الكاملُ نفسُه', () {
      final off = ProviderContainer(overrides: [
        reposProvider.overrideWithValue(fx.repos),
        scopedMonthReadsProvider.overrideWithValue(false),
        scopedDebtReadsProvider.overrideWithValue(true),
      ]);
      addTearDown(off.dispose);
      final full = off.read(moneyTablesProvider);
      expect(
          identical(
              off.read(statementTablesProvider((from: xDay, to: xDay))), full),
          isTrue);
      expect(identical(off.read(labsDeskTablesProvider(jsonEncode(_labs))),
          full), isTrue);
      // م470 — وتفاصيلُ حالةِ التركيبات: الجدولان الكاملان بعينهما.
      final k = (id: '${p0['id']}', debtId: '${d0['id']}', isDebtPay: false);
      final det = off.read(prosCaseDetailTablesProvider(k));
      expect(identical(det.records, full.records), isTrue);
      expect(identical(det.prosthetics, full.prosthetics), isTrue);
      // ومسارُ الطباعة مطفأً: القراءتان الكاملتان حرفياً (صفّاً بصفٍّ وترتيباً).
      final pr = prosCaseDetailTablesFor(fx.repos, [k], scoped: false);
      expect(pr.records, fullR());
      expect(pr.prosthetics, fullP());
      // والمختبراتُ تحتاج المفتاحين معاً: الديونُ وحدَها مطفأةً ⇒ الكاملُ.
      final debtsOff = ProviderContainer(overrides: [
        reposProvider.overrideWithValue(fx.repos),
        scopedMonthReadsProvider.overrideWithValue(true),
        scopedDebtReadsProvider.overrideWithValue(false),
      ]);
      addTearDown(debtsOff.dispose);
      expect(
          identical(debtsOff.read(labsDeskTablesProvider(jsonEncode(_labs))),
              debtsOff.read(moneyTablesProvider)),
          isTrue);
    });

    // ═══ ٥) حارسُ المصدر ════════════════════════════════════════════════════
    test('٥ — 🔴 ملفاتُ م470 لا تذكر `moneyTablesProvider` إلا مخرجَ طوارئ', () {
      // المسموحُ: تفرّعاتُ الإطفاء وحدَها (عند المفتاح مطفأً يُعاد السلوكُ
      // القديمُ حرفياً)، وسطرُ الاستيراد.
      const allowed = <String, List<String>>{
        'lib/features/records/daily_income_screen.dart': [
          'moneyTablesProvider,', // الاستيراد
          ': dayTablesFromFull(ref.watch(moneyTablesProvider));', // build
          ': dayTablesFromFull(ref.read(moneyTablesProvider));', // ×3
          ': ref.read(moneyTablesProvider).records,', // «إضافة تحليل» — طوارئ
          ': ref.read(moneyTablesProvider).debts,', // «تعديل السجل» — طوارئ
        ],
        'lib/features/finance/analyses_registry.dart': [
          "import 'money_tables.dart' show moneyTablesProvider;",
          'return analysesRegistryRows(ref.watch(moneyTablesProvider).records);',
        ],
        'lib/features/finance/scoped_money_reads.dart': [
          'moneyTablesProvider,', // الاستيراد
          'return ref.watch(moneyTablesProvider);', // مخرجا الطوارئ
          'final full = ref.watch(moneyTablesProvider);', // تفاصيلُ الحالة
        ],
        'lib/features/desktop/screens/labs_desktop.dart': [],
        'lib/features/finance/treasury_section.dart': [],
        'lib/features/desktop/screens/treasury_desktop.dart': [],
        'lib/features/finance/statement_section.dart': [],
        'lib/features/finance/treasury_tables.dart': [],
      };
      const counts = <String, int>{
        'lib/features/records/daily_income_screen.dart': 7,
        'lib/features/finance/analyses_registry.dart': 2,
        'lib/features/finance/scoped_money_reads.dart': 5, // E2: +مخرجُ طوارئ statementTablesFilteredProvider
      };
      for (final e in allowed.entries) {
        final lines = _live(e.key)
            .split('\n')
            .where((l) => RegExp(r'\bmoneyTablesProvider\b').hasMatch(l))
            .map((l) => l.trim())
            .toList();
        for (final l in lines) {
          expect(e.value.any((ok) => l.endsWith(ok) || l == ok), isTrue,
              reason: '🔴 ${e.key}: ذكرٌ غيرُ مسموح «$l»');
        }
        expect(lines.length, counts[e.key] ?? 0,
            reason: '${e.key}: عددُ المواضع المسموحة تغيّر');
      }
      // ولا مسحَ كاملاً في بناءِ جدول التركيبات (خطُّ م300 نزل إلى الصفر).
      final tt = _live('lib/features/finance/treasury_tables.dart');
      expect(tt.contains('getAll()'), isFalse);
    });

    // ═══ ٦) سجلُّ التحاليل ══════════════════════════════════════════════════
    test('٦ — 🔴 سجلُّ التحاليل: المقصورُ = مخرجُ الطوارئ حقلاً بحقلٍ وترتيباً',
        () {
      // صفوفٌ عدائية: علمٌ بكلِّ صيغه (1 · true · "true" · false · 0 · null
      // صريح)، **وتعادلُ تاريخٍ** بين تحاليلَ كثيرة (الفرزُ غيرُ مستقرّ ⇒
      // ترتيبُ المُدخل يحكم التعادل)، ومحذوفٌ، وحسابٌ آخر، وبلا مالك.
      final clinic = '${p0['clinic']}';
      JMap an(String id, Object? flag,
              {String? owner = _owner, int del = 0, String? day}) =>
          {
            'id': id,
            'owner_uid': owner,
            'patient_name': 'تعادل $id',
            'date': day ?? xDay,
            'service': 'تحليل',
            'amount': 7,
            'clinic': clinic,
            '_deleted': del,
            'data': jsonEncode({
              'name': 'تعادل $id',
              'isAnalysis': flag,
              'payment': 'كاش',
            }),
          };
      // الـrowid السالبُ يضع بعضَها **أوّلَ** الجدول: ترتيبُ الإدراج ≠ ترتيبُ
      // المعرّفات ≠ ترتيبُ الجدول — فأيُّ ترتيبٍ غيرُ `rowid` يظهر فرقاً.
      _seedAt(fx, 'records', -501, an('m470-tie-z', 1));
      _seedAt(fx, 'records', -502, an('m470-tie-a', true));
      seedRawRows(fx.db, 'records', [
        an('m470-tie-m', 'true'),
        an('m470-tie-b', 1),
        an('m470-tie-false', false),
        an('m470-tie-zero', 0),
        an('m470-tie-null', null),
        an('m470-tie-dead', 1, del: 1),
        an('m470-tie-alien', 1, owner: 'someone-else'),
        an('m470-tie-legacy', true, owner: null),
        an('m470-tie-noday', 1, day: ''),
      ]);
      _seedAt(fx, 'records', -503, an('m470-tie-c', 'true'));

      List<JMap> registry(bool scoped) {
        final k = ProviderContainer(overrides: [
          reposProvider.overrideWithValue(fx.repos),
          scopedAnalysesReadsProvider.overrideWithValue(scoped),
        ]);
        addTearDown(k.dispose);
        return k.read(analysesRegistryRowsProvider);
      }

      final off = registry(false);
      final on = registry(true);
      // حقلاً بحقل (الخريطةُ كاملةً) وترتيباً بترتيب — لا المعرّفاتُ وحدَها.
      expect(on, off, reason: '🔴 سجلُّ التحاليل اختلف عن مخرج الطوارئ');
      expect(off, analysesRegistryRows(fullR()));
      final ids = [for (final r in on) '${r['id']}'];
      final ties = ids.where((i) => i.startsWith('m470-tie-')).toSet();
      expect(ties, {
        'm470-tie-z', 'm470-tie-a', 'm470-tie-m', 'm470-tie-b',
        'm470-tie-c', 'm470-tie-legacy', 'm470-tie-noday',
      }, reason: 'المحذوفُ والغريبُ والعلمُ الكاذبُ خارج، والبلا مالكٍ داخل');
      expect(on.where((r) => r['date'] == xDay).length, greaterThan(6),
          reason: 'بلا تعادلٍ لا يُمتحن ترتيبُ المُدخل');
      // 🔴 الشاهدُ السالب: مُدخلٌ بترتيبٍ آخرَ (معكوس) يغيّر ترتيبَ التعادل
      // ⇒ فالتطابقُ أعلاه يمتحن الترتيبَ فعلاً لا المجموعةَ وحدَها.
      final flagged = fx.repos.records.getWhereJsonFlagPresent('isAnalysis');
      final reversed = analysesRegistryRows(flagged.reversed.toList());
      expect([for (final r in reversed) '${r['id']}'], isNot(ids),
          reason: 'العيّنةُ لا تمتحن ترتيبَ التعادل');
      // والبرهانُ البنيويُّ على الترتيب: الاستعلامان **مسحٌ للجدول** بلا
      // فهرس ⇒ ترتيبُ `rowid` في الاثنين. فهرسٌ يُضاف غداً على العلم أو
      // على `_deleted` يُسقط هذا الحارسَ قبل أن يُغيّر ترتيبَ السجلّ.
      final oc = fx.db.ownerClause();
      String plan(String where) => fx.db
          .query('EXPLAIN QUERY PLAN SELECT * FROM records '
              'WHERE _deleted = 0$where${oc.sql}', oc.params)
          .map((r) => '${r['detail']}')
          .join(' ; ');
      for (final where in [
        '',
        " AND json_extract(data, '\$.isAnalysis') IS NOT NULL",
      ]) {
        final p = plan(where);
        expect(RegExp(r'SCAN (TABLE )?records').hasMatch(p), isTrue,
            reason: p);
        expect(p.contains('INDEX'), isFalse, reason: '🔴 $p');
      }
    });
  });
}
