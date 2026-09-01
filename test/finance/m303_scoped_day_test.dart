/// م303/ي-9 — **المرحلةُ ٧**: دفترُ اليوم يقرأ يومَه، بصفرِ فرقٍ في كلِّ شيء.
///
/// ## ما يحرسه هذا الملف
///
/// ثلاثةُ مخارجَ تُغذّيها القراءةُ الجديدة، وكلُّها تُقارَن بالمسارِ الكامل:
///
///   ١) **صفوفُ الدفتر** — عدداً وترتيباً وقيمةً ومدفوعاً ومتبقّياً وطريقةً.
///   ٢) **مجموعُ التحاليل** (`dayAnalysesTotals`) — **رقمٌ ماليّ**.
///   ٣) **علاماتُ «التحاليل ✓»** (`analysisRowMarks`) — نظامُ رؤيةٍ موصوفٌ
///      بدقّةٍ في م168، فاختفاءُ علامةٍ تغييرٌ مرئيٌّ لم يُطلب.
///
/// ## 🔴 وثلاثُ حالاتٍ عدائيةٍ يزرعها هذا الملفُّ بيده
///
/// لأن مولّدَ م222 لا يولّدها، وكلُّها كانت ستمرّ خضراءَ بلا أن تُزرع:
///
///   • **مالٌ متأخّر (م101)** — زيارةٌ تاريخُها أمسِ و`incomeDate` اليوم:
///     يجب أن تظهر في دفتر اليوم. وهي الفخُّ الذي حذّر منه م279 نصّاً.
///   • **مالٌ مبكّر** — زيارةٌ تاريخُها اليومَ و`incomeDate` غداً: يجب أن
///     **تُقرأ** (الشرطُ أوسع) ثم **يستبعدها Dart**. فلو ضيّقنا الاستعلامَ
///     أكثرَ من اللازم لظهرت في يومِها الخطأ.
///   • **تحليلُ أمسِ لزيارةِ اليوم** — علامةُ ✓ يجب أن تبقى. وهذه بعينُها
///     ما أوجب `analysisRows` في [dayTablesProvider] منفصلاً عن صفوفِ اليوم.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

/// أمسِ بصيغة `YYYY-MM-DD` — مشتقٌّ من اليومِ الحقيقيِّ لا مثبَّتٌ نصّاً.
String _shift(String day, int days) {
  final d = DateTime.parse(day).add(Duration(days: days));
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

void main() {
  group('م303 — دفترُ اليوم يقرأ يومَه', () {
    late MoneyFixture fx;
    late String today;

    setUpAll(() {
      fx = buildMoneyFixture();
      today = getCurrentDate();
      final y = _shift(today, -1);
      // صفوفٌ صريحةٌ بمعرّفاتٍ معروفةٍ — تُزرع بالمسارِ الحقيقيِّ للقاعدة.
      // الحقولُ التي لا عمودَ لها تعيش في كتلةِ `data` — كما في الإنتاج
      // (`prepareForStorage`). وتمريرُها كمفاتيحَ عليا يرفضه المُنصِّب بحقّ.
      String blob(Map<String, Object?> m) => jsonEncode(m);
      seedRawRows(fx.db, 'records', [
        {
          'id': 'm303-late',
          'owner_uid': 'money-fixture-owner',
          'patient_name': 'مالٌ متأخّر',
          'date': y,
          'service': 'حشوة',
          'amount': 120,
          'clinic': fx.clinics.first,
          '_deleted': 0,
          'data': blob({
            'name': 'مالٌ متأخّر',
            'payment': 'كاش',
            'incomeDate': today,
            'createdAt': 1,
          }),
        },
        {
          'id': 'm303-early',
          'owner_uid': 'money-fixture-owner',
          'patient_name': 'مالٌ مبكّر',
          'date': today,
          'service': 'حشوة',
          'amount': 130,
          'clinic': fx.clinics.first,
          '_deleted': 0,
          'data': blob({
            'name': 'مالٌ مبكّر',
            'payment': 'كاش',
            'incomeDate': _shift(today, 1),
            'createdAt': 2,
          }),
        },
        {
          'id': 'm303-parent',
          'owner_uid': 'money-fixture-owner',
          'patient_name': 'صاحبُ التحليل',
          'date': today,
          'service': 'قلع',
          'amount': 140,
          'clinic': fx.clinics.first,
          '_deleted': 0,
          'data': blob({
            'name': 'صاحبُ التحليل',
            'payment': 'كاش',
            'createdAt': 3,
          }),
        },
        // 🔴 التحليلُ مكتوبٌ **أمس** وزيارتُه اليوم — الحالةُ التي أوجبت
        // `analysisRows` في [dayTablesProvider] منفصلاً.
        {
          'id': 'm303-anal',
          'owner_uid': 'money-fixture-owner',
          'patient_name': 'صاحبُ التحليل',
          'date': y,
          'service': 'تحليل',
          'amount': 25,
          'clinic': fx.clinics.first,
          '_deleted': 0,
          'data': blob({
            'name': 'صاحبُ التحليل',
            'payment': 'كاش',
            'isAnalysis': true,
            'analysisOf': 'm303-parent',
            'createdAt': 4,
          }),
        },
        // 🔴 وحالةُ دَينٍ حقيقيةٌ اليومَ — وإلا كان بابُ الديون **غيرَ
        // مُختبَرٍ** أصلاً (0 من 480 ⇒ «أقلُّ صفوفاً» يمرّ عبثاً، والمقارنةُ
        // مفتاحاً بمفتاحٍ لا تجد ما تقارنه).
        // والرابطُ بـ`recordId` على صفِّ الدَّين — وهو مسارُ م93 الذي يكتبه
        // الحفظُ فعلاً، لا `debtId` على السجل.
        {
          'id': 'm303-debtcase',
          'owner_uid': 'money-fixture-owner',
          'patient_name': 'حالةُ دَين',
          'date': today,
          'service': 'تركيبة',
          'amount': 500,
          'clinic': fx.clinics.first,
          '_deleted': 0,
          'data': blob({
            'name': 'حالةُ دَين',
            'payment': 'دين',
            'isDebt': true,
            'createdAt': 5,
          }),
        },
      ]);
      seedRawRows(fx.db, 'debts', [
        {
          'id': 'm303-debt',
          'owner_uid': 'money-fixture-owner',
          'patient_name': 'حالةُ دَين',
          'total_amount': 500,
          'paid_amount': 200,
          'remaining': 300,
          'status': 'unpaid',
          '_deleted': 0,
          'data': blob({
            'date': today,
            'recordId': 'm303-debtcase',
            'payment': 'كاش',
            'type': 'record',
            'installments': [
              {'amount': 200, 'createdAt': 6, 'date': today},
            ],
          }),
        },
      ]);
      fx.db.db.execute('ANALYZE');
    });
    tearDownAll(() => fx.dispose());

    /// المسارُ الكامل: الجداولُ الثلاثةُ كما هي اليوم.
    ({List<JMap> r, List<JMap> p, List<JMap> d}) full() => (
          r: fx.repos.records.getAll().cast<JMap>(),
          p: fx.repos.prosthetics.getAll().cast<JMap>(),
          d: fx.repos.debts.getAll().cast<JMap>(),
        );

    /// المسارُ المقصور — **نفسُ منطقِ المزوّد حرفاً بحرف**.
    ({List<JMap> r, List<JMap> p, List<JMap> d}) scoped() {
      final r = fx.repos.records.getForIncomeDay(today).cast<JMap>();
      final p = fx.repos.prosthetics.getForIncomeDay(today).cast<JMap>();
      final d = fx.repos.debts
          .getByIdsInTableOrder({
            for (final x in r)
              if (x['debtId'] != null) '${x['debtId']}',
            ...fx.repos.debts.getIdsByJsonFieldIn(
                'recordId', [for (final x in r) '${x['id']}']),
            ...fx.repos.debts.getIdsByJsonFieldIn(
                'prostheticId', [for (final x in p) '${x['id']}']),
          })
          .cast<JMap>();
      return (r: r, p: p, d: d);
    }

    List<JMap> scopedAnalysisRows() {
      final dayRows = fx.repos.records.getForIncomeDay(today).cast<JMap>();
      final byId = <Object?, JMap>{};
      for (final rows in [
        fx.repos.records
            .getByJsonFieldIn(
                'analysisOf', [for (final r in dayRows) '${r['id']}'])
            .cast<JMap>(),
        fx.repos.records.getForDateExact(today).cast<JMap>(),
      ]) {
        for (final r in rows) {
          byId.putIfAbsent(r['id'], () => r);
        }
      }
      return byId.values.toList();
    }

    test('١ — 🔴 صفوفُ الدفتر مطابقةٌ حرفاً: عدداً وترتيباً وأرقاماً', () {
      final f = full();
      final s = scoped();
      final truth = todayLedgerRows(f.r, f.p, f.d);
      final got = todayLedgerRows(s.r, s.p, s.d);

      expect(truth.length, greaterThan(0),
          reason: 'دفترٌ فارغٌ لا يُثبت شيئاً');
      expect(got.length, truth.length,
          reason: '🔴 عددُ سطورِ الدفتر اختلف ⇒ دخلُ يومٍ ناقصٌ أو مكرَّر');
      for (var i = 0; i < truth.length; i++) {
        final a = truth[i], b = got[i];
        expect(b.id, a.id,
            reason: '🔴 ترتيبُ السطرِ $i اختلف — وفكُّ تعادلِ `createdAt` '
                'بترتيبِ الإدخال، فهذا تغييرٌ مرئيٌّ لا خفيّ');
        expect(b.value, a.value, reason: 'القيمة · السطر $i (${a.name})');
        expect(b.paid, a.paid, reason: 'المدفوع · السطر $i (${a.name})');
        expect(b.remaining, a.remaining, reason: 'المتبقّي · السطر $i');
        expect(b.payment, a.payment, reason: 'طريقةُ الدفع · السطر $i');
        expect(b.clinic, a.clinic, reason: 'العيادة · السطر $i');
      }
      // ignore: avoid_print
      print('م303 — سطورٌ قُورنت: ${truth.length} · '
          'صفوفٌ في الذاكرة: ${s.r.length}/${f.r.length} سجلات · '
          '${s.d.length}/${f.d.length} ديون');
    });

    test('٢ — 🔴 مجموعُ التحاليل (رقمٌ ماليّ) لا يتغيّر بقرش', () {
      final f = full();
      final s = scoped();
      final a = dayAnalysesTotals(f.r, cutoffHour: 12);
      final b = dayAnalysesTotals(s.r, cutoffHour: 12);
      expect(b.cash, a.cash, reason: '🔴 كاشُ التحاليل تغيّر');
      expect(b.transfer, a.transfer, reason: '🔴 تحويلُ التحاليل تغيّر');
    });

    test('٣ — 🔴 علاماتُ «التحاليل ✓» لا تختفي (م168)', () {
      final f = full();
      final s = scoped();
      final truth = analysisRowMarks(
          todayLedgerRows(f.r, f.p, f.d), buildAnalysisIndex(f.r), today);
      final got = analysisRowMarks(todayLedgerRows(s.r, s.p, s.d),
          buildAnalysisIndex(scopedAnalysisRows()), today);
      expect(got.keys.toSet(), truth.keys.toSet(),
          reason: '🔴 صفوفٌ فقدت علامةَ التحاليل أو كسبتها');
      for (final k in truth.keys) {
        expect(got[k]!.map((l) => l.id).toSet(),
            truth[k]!.map((l) => l.id).toSet(),
            reason: 'روابطُ التحاليل على الصفِّ «$k» اختلفت');
      }
      expect(truth.keys, contains('m303-parent'),
          reason: 'الحالةُ العدائيةُ لم تُزرع ⇒ الاختبارُ لا يحرس شيئاً');
      // ignore: avoid_print
      print('م303 — صفوفٌ عليها علاماتٌ: ${truth.length}');
    });

    test('٤ — 🔴 الشاهدُ السالب: بلا بابِ التحاليل المنفصل تختفي علامة',
        () {
      // العيبُ المُعاد عمداً: بناءُ الفهرسِ من **صفوفِ اليوم** وحدَها — وهو
      // ما كتبتُه أوّلاً. تحليلُ أمسِ لزيارةِ اليوم يسقط ⇒ العلامةُ تختفي.
      final f = full();
      final s = scoped();
      final truth = analysisRowMarks(
          todayLedgerRows(f.r, f.p, f.d), buildAnalysisIndex(f.r), today);
      final broken = analysisRowMarks(
          todayLedgerRows(s.r, s.p, s.d), buildAnalysisIndex(s.r), today);
      expect(broken.keys.toSet(), isNot(truth.keys.toSet()),
          reason: '🔴 بناءُ الفهرسِ من صفوفِ اليوم وحدَها لم يُسقط علامةً ⇒ '
              'بابُ التحاليل المنفصل بلا مبرَّرٍ، أو الحالةُ لم تُزرع');
      expect(broken.keys, isNot(contains('m303-parent')));
    });

    test('٥ — 🔴 فخُّ م101 في الاتجاهين', () {
      final s = scoped();
      final ids = {for (final r in s.r) '${r['id']}'};
      final rows = todayLedgerRows(s.r, s.p, s.d);
      final shown = {for (final r in rows) r.id};

      // مالٌ متأخّر: تاريخُه أمسِ وقبضُه اليوم ⇒ يُقرأ **ويظهر**.
      expect(ids, contains('m303-late'),
          reason: '🔴 صفٌّ وصل مالُه اليومَ لم يُقرأ — وهو فخُّ م279 بعينه');
      expect(shown, contains('m303-late'),
          reason: '🔴 صفٌّ وصل مالُه اليومَ اختفى من الدفتر');

      // مالٌ مبكّر: تاريخُه اليومَ وقبضُه غداً ⇒ يُقرأ **ولا يظهر**.
      expect(ids, contains('m303-early'),
          reason: 'الاستعلامُ ضُيّق أكثرَ من اللازم');
      expect(shown, isNot(contains('m303-early')),
          reason: '🔴 صفٌّ يُقبض غداً ظهر في دخلِ اليوم ⇒ ازدواجُ احتساب');
    });

    test('٦ — الصفوفُ **أقلُّ** فعلاً (وإلا فلا بند)', () {
      final f = full();
      final s = scoped();
      expect(s.r.length, lessThan(f.r.length),
          reason: 'قُرئت السجلاتُ كلُّها ⇒ لا مكسب');
      expect(s.d.length, lessThan(f.d.length),
          reason: 'قُرئت الديونُ كلُّها ⇒ الأرضيةُ باقية');
    });

    test('٧ — الصفُّ بكتلته كاملةً: لا حقلَ ينقص ولا قائمةَ تنقلب', () {
      // نفسُ حارسِ م302: العقدان اللذان أسقطا ي-2 لا يُلامسان.
      final byId = {for (final d in full().d) '${d['id']}': d};
      var compared = 0;
      for (final d in scoped().d) {
        final ref = byId['${d['id']}'];
        expect(ref, isNotNull);
        expect(d.keys.toSet(), ref!.keys.toSet(),
            reason: '🔴 مفاتيحُ الصفِّ اختلفت ⇒ إسقاطُ عمودٍ تسلَّل');
        for (final k in ref.keys) {
          final a = d[k], b = ref[k];
          if (a is List || b is List) {
            expect(a, isA<List>(),
                reason: '🔴 قائمةٌ صارت غيرَ قائمةٍ في «$k» — عقدُ '
                    '`installments` (م283)');
          } else {
            expect('$a', '$b', reason: 'حقلٌ اختلف: «$k»');
          }
        }
        compared++;
      }
      expect(compared, greaterThan(0));
    });

    group('٨ — المفتاحُ مُشغَّلٌ بإذن المالك، والنوعُ الغريبُ يُطفئ', () {
      for (final c in <(String, Object?, bool)>[
        ('غائبٌ ⇒ **مُشغَّل** (إذنُ المالك 2026-09-01)', null, true),
        ('true ⇒ مُشغَّل', true, true),
        ('false ⇒ مطفأ', false, false),
        ("نصُّ 'true' ⇒ مطفأ", 'true', false),
        ('الرقمُ 1 ⇒ مطفأ', 1, false),
      ]) {
        test(c.$1, () {
          expect(
              scopedDayReadsEnabled(
                  c.$2 == null ? const {} : {'scopedDayReads': c.$2}),
              c.$3);
        });
      }
    });
  });
}
