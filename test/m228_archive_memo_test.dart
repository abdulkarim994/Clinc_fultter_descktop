/// م228 (مرحلة ثلاث/أ من خطة م223) — **الأرشيفُ يُحسب مرةً لكلِّ تغييرِ
/// بيانات، لا مرةً لكلِّ فتحةِ شاشة.**
///
///  ## لماذا هذا هو الجواب — وقد قِيس
///
///  م226 قتل التربيعيةَ، وم227 أنزل 16 مروراً إلى واحد. لكن القياسَ قال
///  بوضوحٍ إن **92% من زمن شاشة الأرشيف قراءةٌ خالصة** (196 م.ث من 213):
///  `getAll` وفكُّ ترميزِ مدوّنةِ JSON لثمانيةِ آلافٍ وخمسِ مئة صف. فلا
///  تحسينٌ حسابيٌّ يمسّ ذلك.
///
///  وأمام ذلك طريقان: **جدولُ مجاميعَ محفوظٌ** يُحدَّث مع كلِّ كتابة — وهو
///  أخطرُ تغييرٍ ممكنٍ في مسارِ مال، يلمس كلَّ كتابةٍ ويقبل الانحرافَ ويحتاج
///  حارساً يكشفه — أو **ألا يُعاد الحسابُ إذا لم تتغيّر البيانات**.
///
///  والثانيةُ تعطي المكسبَ نفسَه في الاستعمال الحقيقي **بلا لمسِ سطرٍ في
///  الكتابة وبلا احتمالِ انحرافٍ أصلاً**: المفتاحُ هو نبضةُ البيانات، فقراءةُ
///  قيمةٍ بائدةٍ مستحيلةٌ **بنيوياً** لا بحارسٍ يُرجى أن يعمل.
///
///  ## المقيس (م222 عند 20 ألف صف)
///
///  أربعُ فتحاتٍ متتالية — وهو ما يفعله المستخدمُ فعلاً (يفتح الأرشيف،
///  يدخل شهراً، يرجع، يدخل آخر): **930.6 ← 213.5 م.ث = 4.4×**، والصفوفُ
///  المقروءة **46,000 ← 11,500**. وكلَّما زاد التنقّلُ زاد الفرق.
///
///  ## وهذه الحزمةُ **سلوكيةٌ** لا مصدرية
///
///  تُبنى حاويةُ مزوّداتٍ حقيقيةٌ بقاعدةٍ حقيقيةٍ وحسابٍ مسجَّل، ثم:
///   • تُقارن قيمُ المزوّد بحسابٍ مباشرٍ — لا رقمَ يتغيّر.
///   • ويُثبَت **التذكيرُ** بأن القراءةَ الثانية تُعيد **نفسَ الكائن**.
///   • ويُثبَت **الإبطالُ** بأن نبضةَ بياناتٍ تُنتج كائناً جديداً بأرقامٍ
///     محدَّثة — فالرقمُ لا يتأخّر عن الحقيقة لحظة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/features/archive/archive_screen.dart'
    show archiveMonthsProvider;
import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show groupByMonth, monthData, monthsOf;
import 'package:dental_clinic_flutter/features/finance/finance_screen.dart'
    show financeRevProvider;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

typedef JMap = Map<String, Object?>;

void main() {
  late Directory tmp;
  late ProviderContainer c;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('m228_');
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

  /// زيارةٌ مدفوعةٌ في يومٍ محدَّد.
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

  test('م228/١ — قيمُ المزوّد تطابق الحسابَ المباشر حقلاً بحقل', () {
    seedVisit('2026-06-05', 100);
    seedVisit('2026-06-20', 250, payment: 'تحويل');
    seedVisit('2026-07-03', 400);

    final arch = c.read(archiveMonthsProvider);
    final repos = c.read(reposProvider);
    final recs = repos.records.getAll();
    final pros = repos.prosthetics.getAll();
    final debts = repos.debts.getAll();

    expect(arch.months, monthsOf(recs, pros),
        reason: 'نفسُ الأشهرِ وبنفسِ الترتيب');
    final rb = groupByMonth(recs);
    final pb = groupByMonth(pros);
    const empty = <JMap>[];
    expect(arch.months, isNotEmpty);
    for (final m in arch.months) {
      final want = monthData(m,
          records: rb[m] ?? empty, prosthetics: pb[m] ?? empty, debts: debts);
      final got = arch.data[m];
      expect(got, isNotNull, reason: 'الشهر $m موجودٌ في الذاكرة');
      expect(got!.cash, want.cash, reason: '$m كاش');
      expect(got.xfer, want.xfer, reason: '$m تحويل');
      expect(got.total, want.total, reason: '$m إجمالي');
      expect(got.prosTotal, want.prosTotal, reason: '$m تركيبات');
      expect(got.prosDoc, want.prosDoc, reason: '$m حصةُ الطبيب');
    }
    // وبالإيجاب: أرقامٌ غيرُ صفرية، وإلا كانت المقارنةُ بلا معنى.
    expect(arch.data['2026-06']!.total, 350);
    expect(arch.data['2026-06']!.cash, 100);
    expect(arch.data['2026-06']!.xfer, 250);
    expect(arch.data['2026-07']!.total, 400);
  });

  test('م228/٢ — التذكير: القراءةُ الثانيةُ **نفسُ الكائن** بلا إعادةِ حساب',
      () {
    seedVisit('2026-06-05', 100);
    final a = c.read(archiveMonthsProvider);
    final b = c.read(archiveMonthsProvider);
    // نفسُ الخريطةِ حرفياً — دليلٌ قاطعٌ أن الجسمَ لم يُنفَّذ ثانيةً.
    expect(identical(a.data, b.data), isTrue,
        reason: 'لو أُعيد الحسابُ لكانت خريطةً جديدة');
    expect(identical(a.recsByMonth, b.recsByMonth), isTrue);
    expect(identical(a.debts, b.debts), isTrue);
  });

  test('م228/٣ — الإبطال: نبضةُ البيانات تُنتج أرقاماً محدَّثةً فوراً', () {
    seedVisit('2026-06-05', 100);
    final before = c.read(archiveMonthsProvider);
    expect(before.data['2026-06']!.total, 100);

    // كتابةٌ حقيقيةٌ ثم نبضةٌ — كما يفعل `bumpDataRevision`.
    seedVisit('2026-06-06', 60);
    c.read(financeRevProvider.notifier).state++;

    final after = c.read(archiveMonthsProvider);
    expect(identical(before.data, after.data), isFalse,
        reason: 'النبضةُ يجب أن تُبطل الذاكرة');
    expect(after.data['2026-06']!.total, 160,
        reason: 'الرقمُ لا يتأخّر عن الحقيقة لحظة');
  });

  test('م228/٤ — شهرٌ جديدٌ يظهر بعد النبضة، وترتيبُ الأشهر تنازليٌّ', () {
    seedVisit('2026-06-05', 100);
    expect(c.read(archiveMonthsProvider).months, ['2026-06']);

    seedVisit('2026-08-01', 70);
    c.read(financeRevProvider.notifier).state++;
    final after = c.read(archiveMonthsProvider);
    expect(after.months, ['2026-08', '2026-06'],
        reason: 'الأحدثُ أولاً — كما `monthsOf`');
    expect(after.data['2026-08']!.total, 70);
    expect(after.data['2026-06']!.total, 100);
  });

  test('م228/٥ — قاعدةٌ فارغة: لا أشهرَ ولا انفجار', () {
    final arch = c.read(archiveMonthsProvider);
    expect(arch.months, isEmpty);
    expect(arch.data, isEmpty);
    expect(arch.debts, isEmpty);
  });

  test('م228/٦ — الشاشةُ لا تقرأ الجداولَ مباشرةً', () {
    final src =
        File('lib/features/archive/archive_screen.dart').readAsStringSync();
    final i = src.indexOf('Widget build(BuildContext context)');
    expect(i, greaterThan(0));
    final build = src.substring(i, src.indexOf('\n  }', i));
    for (final t in ['records.getAll()', 'prosthetics.getAll()',
      'debts.getAll()']) {
      expect(build.contains(t), isFalse,
          reason: 'قراءةٌ في البناء تُبطل المكسبَ كلَّه: $t');
    }
    expect(build.contains('ref.watch(archiveMonthsProvider)'), isTrue);

    // والمزوّدُ يراقب نبضاتِ البيانات وحدَها — لا الإعداداتَ ولا العملة.
    final pi = src.indexOf('final archiveMonthsProvider');
    final prov = src.substring(pi, src.indexOf('});', pi));
    expect(prov.contains('patientsRevProvider'), isTrue);
    expect(prov.contains('financeRevProvider'), isTrue);
    for (final wrong in ['appConfigProvider', 'currencyProvider',
      'authProvider']) {
      expect(prov.contains(wrong), isFalse, reason: 'مراقبةٌ خاطئة: $wrong');
    }
  });
}
