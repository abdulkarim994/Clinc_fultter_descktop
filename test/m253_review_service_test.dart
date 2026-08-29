/// اختبارات م253 — «مراجعة»: سجلُّ توثيقٍ بصفرٍ دائمٍ لا يمسّ المالية.
///
/// طلبُ المالك (2026-08-29): «أضِف معالجةً جديدةً إجباريةً تظهر عند كل
/// المشتركين اسمها: مراجعة — لو راجع المريضُ وما دفع قيمة… قيمتها صفرٌ
/// بشكلٍ دائم. المعالجةُ لا تُحذف يمكن إخفاؤها بزرٍّ جنبها… وتظهر بشكلٍ
/// إجباريّ تحت التركيبات… بمجرد اختيارها يختفي (نوع الدفع وطريقة الدفع
/// والدين… إلخ)». وقراراتُه الثلاثة: تظهر للمشتركين القدامى **فوراً** ·
/// **تحديدُ الأسنان يبقى** · الإحصاءاتُ «في إدخال اليوم وملف المريض فقط
/// — لا داعي لوجودها في المالية أبداً لأنها توثيق».
///
/// ما قيس على الإنتاج قبل الكتابة (2026-08-29): **صفرُ تعارض** — لا حسابَ
/// من العشرة يستعمل الاسمَ «مراجعة»، ولا سعرَ مخزَّنٌ له، ولا سجلَّ واحداً
/// في 8,680 سجلاً. فلا خطرَ على ماليةِ حسابٍ قائم.
///
/// ما تحرسه هذه الاختبارات:
///   • فصلُ المعنيين: مثبَّتةٌ ≠ سعرٌ متغيّر (وإلا ظهر حقلُ القيمة فارغاً
///     قابلاً للكتابة بدل صفرٍ مقفول).
///   • الترتيب: «مراجعة» **تحت** «تركيبات».
///   • الترحيل: تُلحق للحسابات القائمة، ولا تُلمس الحساباتُ قبل الإعداد.
///   • الإخفاء **إضافةٌ** لا حذفاً — ومفتاحُه يُدمج كمجموعة.
///   • الاستثناءُ الماليّ: الخزينةُ وحارسُ الشهر والكشفان وبطاقةُ العيادة.
///   • **والظهور** حيث طُلب: صفٌّ في إدخال اليوم — وهو ما كان **يُخفى**
///     بحارس «القيمة ≤ صفر» قبل م253.
///   • ولا يتغيّر رقمٌ ماليٌّ بقرش: مقارنةٌ حقلاً بحقل مع/بلا سجلِّ مراجعة.
library;

import 'package:dental_clinic_flutter/core/locked_services.dart';
import 'package:dental_clinic_flutter/data/sync/merge/descriptors.dart';
import 'package:dental_clinic_flutter/features/archive/month_stats.dart';
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

/// سجلٌّ عاديٌّ مدفوع.
JMap rec({
  required String name,
  required String service,
  required num amount,
  String payment = 'كاش',
  String clinic = 'ع1',
  String? date,
  String id = '',
}) =>
    <String, Object?>{
      'id': id.isEmpty ? '$name-$service-$amount' : id,
      'name': name,
      'service': service,
      'amount': amount,
      'payment': payment,
      'clinic': clinic,
      'date': date ?? getCurrentDate(),
      'createdAt': 1,
    };

void main() {
  final today = getCurrentDate();
  final month = today.substring(0, 7);

  group('م253/أ — فصلُ المعنيين والترتيب', () {
    test('«مراجعة» مثبَّتةٌ لكنها ليست سعراً متغيّراً', () {
      expect(kLockedServices.contains(kReviewService), isTrue);
      expect(
        kVariablePriceServices.contains(kReviewService),
        isFalse,
        reason: 'لو عُدّت متغيّرةَ السعر لظهر حقلُ القيمة فارغاً قابلاً '
            'للكتابة بدل صفرٍ مقفول — وهو جذرُ فصلِ الثابتين',
      );
      expect(kZeroPriceServices.contains(kReviewService), isTrue);
    });

    test('«تركيبات» تبقى متغيّرةَ السعر ولا تصير توثيقاً', () {
      expect(kVariablePriceServices.contains('تركيبات'), isTrue);
      expect(isDocumentationOnly('تركيبات'), isFalse,
          reason: 'التركيباتُ مالٌ حقيقيٌّ — استثناؤها يمحو دخلاً');
    });

    test('الترتيب: «مراجعة» تحت «تركيبات»', () {
      final l = kLockedServices.toList();
      expect(l.indexOf('تركيبات') < l.indexOf(kReviewService), isTrue,
          reason: 'طلبُ المالك: «تظهر… تحت التركيبات». والإلحاقُ في معالج '
              'الإعداد يتبع ترتيبَ هذه المجموعة حرفياً');
    });

    test('المُحدِّدُ لا يُصدَّق على غيرها ولا يتأثر بالمسافات', () {
      expect(isDocumentationOnly(' مراجعة '), isTrue);
      expect(isDocumentationOnly('مراجعة أشعة'), isFalse);
      expect(isDocumentationOnly(''), isFalse);
      expect(isDocumentationOnly(null), isFalse);
    });
  });

  group('م253/ب — الترحيل للحسابات القائمة', () {
    test('حسابٌ قائمٌ ناقصٌ ⇒ تُلحق المثبَّتةُ بالذيل بالترتيب', () {
      final next = ensuredPinnedServices({
        'services': ['حشو', 'خلع'],
      });
      expect(next, isNotNull);
      expect(next!['services'], ['حشو', 'خلع', 'تركيبات', kReviewService]);
    });

    test('عنده تركيبات فقط ⇒ تُلحق مراجعةُ وحدَها', () {
      final next = ensuredPinnedServices({
        'services': ['حشو', 'تركيبات'],
      });
      expect(next!['services'], ['حشو', 'تركيبات', kReviewService]);
    });

    test('مكتملٌ ⇒ null فلا كتابةَ في كلِّ إقلاع', () {
      expect(
        ensuredPinnedServices({
          'services': ['حشو', 'تركيبات', kReviewService],
        }),
        isNull,
      );
    });

    test('🔴 حسابٌ قبل الإعداد (قائمةٌ فارغة) ⇒ null — لا يُلمس', () {
      expect(ensuredPinnedServices({}), isNull);
      expect(ensuredPinnedServices({'services': <String>[]}), isNull);
      expect(
        ensuredPinnedServices({'services': ['  ']}),
        isNull,
        reason: 'إلحاقُنا هنا يجعل حارسَ البذر يرى قائمةً «غيرَ فارغة» '
            'فيتخطّى بذرَ المعالجات كلَّه — فيخرج المستخدمُ الجديدُ بلا '
            'أيِّ معالجةٍ إلا المثبَّتة',
      );
    });

    test('الترحيلُ لا يمسّ بقيةَ الإعداد', () {
      final next = ensuredPinnedServices({
        'services': ['حشو'],
        'payments': ['كاش'],
        'centerName': 'م',
      });
      expect(next!['payments'], ['كاش']);
      expect(next['centerName'], 'م');
    });
  });

  group('م253/ج — الإخفاء إضافةٌ لا حذف', () {
    test('المخفيةُ تغيب عن قائمة الاختيار والباقي يبقى بترتيبه', () {
      final cfg = <String, Object?>{
        'services': ['حشو', 'تركيبات', kReviewService],
        'hiddenServices': [kReviewService],
      };
      expect(visibleServices(cfg), ['حشو', 'تركيبات']);
      expect(isServiceHidden(cfg, kReviewService), isTrue);
      expect(isServiceHidden(cfg, 'حشو'), isFalse);
    });

    test('بلا مفتاح إخفاء ⇒ الكلُّ ظاهر', () {
      expect(
        visibleServices({'services': ['حشو', kReviewService]}),
        ['حشو', kReviewService],
      );
    });

    test('🔴 hiddenServices يُدمج **مجموعةً**', () {
      final f = configStrategy.fields['hiddenServices'];
      expect(f, isNotNull,
          reason: 'بلا وصفٍ يصير المفتاحُ قيمةً مفردةً بقاعدة «الأحدث '
              'يغلب» ⇒ جهازان يُخفيان معالجتين ⇒ أحدُهما يمسح عملَ الآخر');
      expect(f!.kind, 'set');
      expect(configStrategy.fields['services']!.kind, 'set',
          reason: 'وهو سببُ كون الإخفاء إضافةً: المحذوفُ من مجموعةٍ يعود');
    });
  });

  group('م253/د — توثيقٌ لا مال: الاستثناءُ الماليّ', () {
    final paid = rec(name: 'أحمد', service: 'حشو', amount: 100);
    final review =
        rec(name: 'سعاد', service: kReviewService, amount: 0, payment: 'كاش');

    test('حارسُ الشهر (الأرباح + الأرشيف + الخزينة) يستثنيها', () {
      final withIt = getMonthRecs([paid, review], const [], month);
      expect(withIt.length, 1);
      expect(withIt.single['service'], 'حشو');
    });

    test('الخزينةُ لا ترى لها صفاً — ولا يتغيّر إجماليٌّ بقرش', () {
      TreasurySlice slice(List<JMap> rs) => TreasurySlice(
            month,
            records: rs,
            prosthetics: const [],
            debts: const [],
          );
      final a = treasuryTotals(slice([paid]));
      final b = treasuryTotals(slice([paid, review]));
      expect(slice([paid, review]).recs.length, 1);
      expect(b.cash, a.cash);
      expect(b.xfer, a.xfer);
      expect(b.grand, a.grand);
      expect(b.debtRem, a.debtRem);
    });

    test('كشفُ الحساب والكشفُ المالي: نفسُ الأرقام حرفياً', () {
      num sumOf(List<JMap> rs) {
        final groups = incomeByClinicRange(
          rs,
          const [],
          from: today,
          to: today,
        );
        return groups.fold<num>(0, (a, g) => a + g.total);
      }

      expect(sumOf([paid, review]), sumOf([paid]));
    });

    test('بطاقةُ العيادة: لا تُعدُّ زيارةً في العرض الماليّ', () {
      List<ClinicCard> cards(List<JMap> rs) => clinicCards(
            clinics: const ['ع1'],
            month: month,
            records: rs,
            prosthetics: const [],
            debts: const [],
          );
      final a = cards([paid]).single;
      final b = cards([paid, review]).single;
      expect(b.visitCount, a.visitCount,
          reason: 'العدُّ لا ينظر إلى القيمة ⇒ يتضخّم بلا استثناءٍ صريح');
      expect(b.income, a.income);
    });
  });

  group('م253/هـ — تظهر حيث طُلبت: إدخالُ اليوم', () {
    test('🔴 صفُّ المراجعة يظهر — وكان يُخفى بحارس «القيمة ≤ صفر»', () {
      final rows = todayLedgerRows(
        [rec(name: 'سعاد', service: kReviewService, amount: 0)],
        const [],
        const [],
      );
      expect(rows.length, 1,
          reason: 'قرارُ المالك: تظهر في إدخال اليوم. والحارسُ القائم كان '
              'يستبعد كلَّ صفٍّ بقيمةٍ صفرٍ غيرِ دَين');
      expect(rows.single.service, kReviewService);
      expect(rows.single.value, 0);
    });

    test('ولا تُحسب حالةَ دخلٍ في مجاميع اليوم', () {
      final paid = rec(name: 'أحمد', service: 'حشو', amount: 100);
      final review = rec(name: 'سعاد', service: kReviewService, amount: 0);
      final a = ledgerTotals(todayLedgerRows([paid], const [], const []));
      final b =
          ledgerTotals(todayLedgerRows([paid, review], const [], const []));
      expect(b.count, a.count,
          reason: 'العدَّادُ لا ينظر إلى القيمة — فلولا الاستثناءُ تضخّم');
      expect(b.value, a.value);
      expect(b.paid, a.paid);
      expect(b.remaining, a.remaining);
      expect(b.net, a.net);
    });
  });
}
