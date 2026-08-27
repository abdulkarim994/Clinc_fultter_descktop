/// م229 (مرحلة ثلاث/ب) — **شاشةُ الأرباح لا تُعيد قراءةَ الجداول مع كلِّ
/// إعادةِ بناء.**
///
///  ## الجذرُ المقيس
///
///  الشاشةُ تُعاد بناءً عند: تبديلِ العرض (شهري/سنوي/كشف) · منتقي الشهر ·
///  منتقي السنة · تغيّرِ العملة · مفتاحِ النسب. **ولا واحدةٌ منها تُغيّر صفاً
///  في القاعدة** — ومع ذلك كانت كلُّ واحدةٍ تُعيد **ثلاثةَ مسوحٍ كاملة**.
///
///  والقراءةُ ‎~70% من زمن الأرباح السنوية (190 م.ث من 271).
///
///  ## المقيس عند 20 ألف صف — خمسُ إعاداتِ بناء
///
///  **1,075.5 ← 244.5 م.ث = 4.4×**، والصفوفُ المقروءة **57,500 ← 11,500**.
///
///  ## ولماذا **إعادةُ استعمال** مزوّدِ م225 لا مزوّدٌ ثانٍ
///
///  لوحةُ المكتب وشاشةُ الأرباح تقرآن **نفسَ الجداول الثلاثة**. فمزوّدٌ ثانٍ
///  يعني **ذاكرتين** لنفس البيانات: ضعفَ الذاكرة، وضعفَ العمل عند كلِّ
///  نبضة، واحتمالَ أن تُبطَل إحداهما دون الأخرى فتظهر الشاشتان بأرقامٍ
///  مختلفةٍ لحظةً. فالمصدرُ واحدٌ بقصد.
///
///  و`financeRevProvider` لم يُفقَد: المزوّدُ نفسُه يراقبه (مع
///  `patientsRevProvider`)، وهما يُزادان **معاً** في `bumpDataRevision`.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/features/desktop/screens/home_desktop.dart'
    show deskLedgerSourceProvider;
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart'
    show getMonthlyReport, profitYears;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('m229_');
    c = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ]);
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
  });

  tearDown(() {
    c.dispose();
    tmp.deleteSync(recursive: true);
  });

  void seedVisit(String date, num amount, {String payment = 'كاش'}) {
    c.read(reposProvider).records.upsertLocal({
      'id': genId(),
      'patient_name': 'مريض $date',
      'name': 'مريض $date',
      'date': date,
      'amount': amount,
      'payment': payment,
      'clinic': 'ع1',
    });
  }

  test('م229/١ — المصدرُ مذكّر: القراءةُ الثانيةُ نفسُ الكائن', () {
    seedVisit('2026-06-05', 100);
    final a = c.read(deskLedgerSourceProvider);
    final b = c.read(deskLedgerSourceProvider);
    expect(identical(a.records, b.records), isTrue,
        reason: 'لو أُعيدت القراءةُ لكانت قائمةً جديدة');
    expect(identical(a.prosthetics, b.prosthetics), isTrue);
    expect(identical(a.debts, b.debts), isTrue);
  });

  test('م229/٢ — نبضةُ البيانات تُبطل الذاكرةَ فتظهر الكتابةُ فوراً', () {
    seedVisit('2026-06-05', 100);
    final before = c.read(deskLedgerSourceProvider);
    expect(before.records.length, 1);

    seedVisit('2026-06-06', 60);
    c.read(financeRevProvider.notifier).state++;

    final after = c.read(deskLedgerSourceProvider);
    expect(identical(before.records, after.records), isFalse);
    expect(after.records.length, 2, reason: 'الرقمُ لا يتأخّر عن الحقيقة');
  });

  test('م229/٣ — تقريرُ الشهر من المصدر المذكّر = من قراءةٍ مباشرة', () {
    seedVisit('2026-06-05', 100);
    seedVisit('2026-06-20', 250, payment: 'تحويل');
    seedVisit('2026-07-03', 400);

    final repos = c.read(reposProvider);
    final src = c.read(deskLedgerSourceProvider);

    // مباشرةً من القاعدة…
    final direct = getMonthlyReport(
        repos.records.getAll(),
        repos.prosthetics.getAll(),
        repos.debts.getAll(),
        '2026-06',
        50);
    // …ومن المصدر المذكّر.
    final memo = getMonthlyReport(
        src.records, src.prosthetics, src.debts, '2026-06', 50);

    expect(memo.grandTotal, direct.grandTotal, reason: 'الإجمالي');
    expect(memo.doctorTotal, direct.doctorTotal, reason: 'حصةُ الطبيب');
    expect(memo.clinicTotal, direct.clinicTotal, reason: 'حصةُ العيادة');
    // وبالإيجاب: رقمٌ محدَّدٌ لا صفر.
    expect(memo.grandTotal, greaterThan(0));

    // والسنواتُ كذلك.
    expect(profitYears(src.records, src.prosthetics),
        profitYears(repos.records.getAll(), repos.prosthetics.getAll()));
    expect(profitYears(src.records, src.prosthetics), contains('2026'));
  });

  test('م229/٤ — شاشةُ الأرباح لا تقرأ الجداولَ في بنائها', () {
    final src = File('lib/features/desktop/screens/profits_desktop.dart')
        .readAsStringSync();
    final i = src.indexOf('Widget build(BuildContext context)');
    expect(i, greaterThan(0));
    final build = src.substring(i, src.indexOf('\n  }', i));
    for (final t in [
      'records.getAll()',
      'prosthetics.getAll()',
      'debts.getAll()',
    ]) {
      expect(build.contains(t), isFalse, reason: 'قراءةٌ في البناء: $t');
    }
    expect(build.contains('ref.watch(deskLedgerSourceProvider)'), isTrue,
        reason: 'المصدرُ الواحدُ المشترك — لا ذاكرةٌ ثانية');
    // والحسابُ ما زال يجري (لم نحذف تقريراً).
    expect(build.contains('profitYears(records, prosthetics)'), isTrue);
  });

  test('م229/٥ — مزوّدٌ واحدٌ لا اثنان: لا نسخةَ ثانيةً للجداول نفسِها', () {
    // ذاكرتان لنفس البيانات = ضعفُ الذاكرة، وضعفُ العمل عند كلِّ نبضة،
    // واحتمالُ إبطالِ إحداهما دون الأخرى فتختلف الشاشتان لحظةً.
    final profits = File('lib/features/desktop/screens/profits_desktop.dart')
        .readAsStringSync();
    expect(profits.contains('final profitsSourceProvider'), isFalse,
        reason: 'لا مزوّدَ مصدرٍ ثانياً في شاشة الأرباح');
    expect(profits.contains("show deskLedgerSourceProvider"), isTrue);

    // والمزوّدُ الوحيدُ يراقب نبضتي البيانات وحدَهما.
    final home = File('lib/features/desktop/screens/home_desktop.dart')
        .readAsStringSync();
    final pi = home.indexOf('final deskLedgerSourceProvider');
    expect(pi, greaterThan(0));
    final prov = home.substring(pi, home.indexOf('});', pi));
    expect(prov.contains('patientsRevProvider'), isTrue);
    expect(prov.contains('financeRevProvider'), isTrue);
    for (final wrong in [
      'currencyProvider',
      'appConfigProvider',
      'ratesEnabledProvider',
      'desktopProfitsViewProvider',
      'authProvider',
    ]) {
      expect(prov.contains(wrong), isFalse,
          reason: 'مراقبةُ $wrong تُبطل الذاكرةَ بلا تغيّرِ بيانات: $wrong');
    }
  });
}
