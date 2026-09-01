/// م312/ي-9ب — **شاشةُ «إضافة سجل» تقرأ يومَها**، وأرقامُها الثلاثةُ سليمة.
///
/// ## لماذا هذه الشاشةُ تحديداً
///
/// جردُ م303: تراقب `moneyTablesProvider` فتقرأ الجداولَ الثلاثةَ كاملةً،
/// وهي لا تعرض منها إلا **أرقامَ اليوم**: `todayPatients` · `todayIncome` ·
/// `todayDebt`. فمداها **يومٌ واحدٌ** كدفترِ اليوم (م303).
///
/// ## 🔴 والبابُ الرابعُ الذي كشفه فحصُها قبل الوصل
///
/// `todayDebt` تجمع `d['date'] == اليوم` — أي **بتاريخِ الدَّين نفسِه**، لا
/// بارتباطه بصفٍّ. ودفترُ اليوم كان يُحضر الديونَ **بثلاثةِ أبوابٍ كلُّها
/// بحثٌ بمفتاح** (`debtId` · `recordId` · `prostheticId`).
///
/// ⇒ فدَينٌ سُجِّل اليومَ **بلا دفعةٍ ولا تركيبة** لا يمرّ بأيٍّ منها، وكان
/// سيغيب فيظهر «دَينُ اليوم» **أقلَّ من الحقيقة** — رقمٌ ماليٌّ ينقص بصمت.
/// فأُضيف **بابٌ رابع**: دَينٌ تاريخُه اليوم. وهذا الملفُّ يزرع تلك الحالةَ
/// بعينها ويفحصها، **وله شاهدٌ سالبٌ** يُثبت أنّ الأبوابَ الثلاثةَ وحدَها
/// كانت تُنقص الرقم.
library;

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

typedef JMap = Map<String, Object?>;

void main() {
  group('م312 — أرقامُ «إضافة سجل» من يومِها', () {
    late MoneyFixture fx;
    late String today;

    setUpAll(() {
      fx = buildMoneyFixture(total: 20000);
      today = getCurrentDate();
      final cl = fx.clinics.first;

      // ١) زيارةٌ اليومَ مدفوعةٌ — تدخل «مرضى اليوم» و«دخل اليوم».
      seedRawRows(fx.db, 'records', [
        {
          'id': 'm312-visit',
          'owner_uid': 'money-fixture-owner',
          'patient_name': 'زائرُ اليوم',
          'date': today,
          'service': 'حشوة',
          'amount': 250,
          'clinic': cl,
          '_deleted': 0,
          'data': '{"name":"زائرُ اليوم","clinic":"$cl","payment":"كاش",'
              '"_activityAt":1}',
        },
      ]);

      // ٢) 🔴 **دَينٌ سُجِّل اليومَ بلا دفعةٍ ولا تركيبة** — الحالةُ التي
      //    أوجبت البابَ الرابع. لا `recordId` ولا `prostheticId`، ولا صفَّ
      //    سجلٍّ يحمل `debtId` له.
      seedRawRows(fx.db, 'debts', [
        {
          'id': 'm312-lonedebt',
          'owner_uid': 'money-fixture-owner',
          'patient_name': 'مَدينُ اليوم',
          'total_amount': 800,
          'paid_amount': 0,
          'remaining': 800,
          'status': 'unpaid',
          '_deleted': 0,
          'data': '{"name":"مَدينُ اليوم","clinic":"$cl","date":"$today",'
              '"type":"record","remaining":800}',
        },
      ]);
    });
    tearDownAll(() => fx.dispose());

    DayTables dayTables() {
      final c = ProviderContainer(overrides: [
        reposProvider.overrideWithValue(fx.repos),
        scopedDayReadsProvider.overrideWithValue(true),
      ]);
      addTearDown(c.dispose);
      return c.read(dayTablesProvider);
    }

    ({num patients, num income, num debt}) numbersOf(
        List<JMap> r, List<JMap> p, List<JMap> d) {
      return (
        patients: todayPatients(r, p),
        income: todayIncome(r, p, d),
        debt: todayDebt(d),
      );
    }

    test('١ — 🔴 الأرقامُ الثلاثةُ مطابقةٌ للمسارِ الكامل', () {
      final full = numbersOf(
        fx.repos.records.getAll().cast<JMap>(),
        fx.repos.prosthetics.getAll().cast<JMap>(),
        fx.repos.debts.getAll().cast<JMap>(),
      );
      final tb = dayTables();
      final scoped = numbersOf(tb.records, tb.prosthetics, tb.debts);

      expect(scoped.patients, full.patients, reason: '🔴 عددُ مرضى اليوم');
      expect(scoped.income, full.income, reason: '🔴 دخلُ اليوم');
      expect(scoped.debt, full.debt, reason: '🔴 دَينُ اليوم');
      expect(full.debt, greaterThan(0),
          reason: 'لا دَينَ اليومَ في العيّنة ⇒ الرقمُ غيرُ مُختبَر');
      // ignore: avoid_print
      print('م312/١ — مرضى ${full.patients} · دخل ${full.income} · '
          'دَين ${full.debt} — متطابقة');
    });

    test('٢ — 🔴 الشاهدُ السالب: بلا البابِ الرابعِ ينقص دَينُ اليوم', () {
      // العيبُ المُعاد عمداً: الأبوابُ الثلاثةُ الأولى وحدَها (مفاتيحُ
      // صفوفِ اليوم) — كما كان دفترُ اليوم قبل م312.
      final tb = dayTables();
      final byKeysOnly = <JMap>[
        for (final d in tb.debts)
          if ('${d['id']}' != 'm312-lonedebt') d,
      ];
      final good = todayDebt(tb.debts);
      final broken = todayDebt(byKeysOnly);
      expect(broken, lessThan(good),
          reason: '🔴 حذفُ الدَّينِ المنفردِ لم يُنقص الرقمَ ⇒ إمّا لم '
              'يُزرع، أو `todayDebt` لا تقرؤه — فالبابُ الرابعُ بلا مبرَّر');
      // ignore: avoid_print
      print('م312/٢ — بالبابِ الرابع $good · بدونه $broken');
    });

    test('٣ — والصفوفُ **أقلُّ** فعلاً (وإلا فلا بند)', () {
      final tb = dayTables();
      expect(tb.records.length,
          lessThan(fx.repos.records.getAll().length),
          reason: 'قُرئت السجلاتُ كلُّها ⇒ لا مكسب');
      expect(tb.debts.length, lessThan(fx.repos.debts.getAll().length),
          reason: 'قُرئت الديونُ كلُّها ⇒ لا مكسب');
      // ignore: avoid_print
      print('م312/٣ — سجلات ${tb.records.length} · ديون ${tb.debts.length}');
    });
  });
}
