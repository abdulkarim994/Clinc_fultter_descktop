/// اختبارات م254 — حقلا «مراجعة» **رماديان ظاهران** يشرحان نفسَهما بلمسة.
///
/// طلبُ المالك (2026-08-29): «طريقة الدفع بلون رمادي + القيمة كمان صفر
/// بلون رمادي بالشاشتين هيك أفضل (عند محاولة الضغط على واحدة يعطي إشعار
/// تبيّن أنها مراجعة وغير قابلة للتعديل) + حالياً زر الإضافة من الشاشة
/// الرئيسية القيمة قابلة للتعديل… التعديل يشمل نسخة الديسكتوب والهاتف».
///
/// 🔴 والعِلَّةُ الحيّةُ التي أبلغ عنها هي **خطأي في م253**: غطّيتُ تخطيطَين
/// في `add_record_screen.dart` (تخطيطَ الهاتف وشريطَ الدفع المقسَّم) وفاتني
/// **تخطيطٌ ثالث** — حقلُ القيمة في «زيارة جديدة» من الشاشة الرئيسية — فبقي
/// قابلاً للتعديل. ودرسُه: لا يكفي أن تُصلح أوّلَ موضعٍ يظهر بالبحث؛ تُعدّ
/// المواضعُ كلُّها عدّاً، ويُكتب حاجزٌ **بنيويٌّ** يمنع بقاء رابعٍ منسيّ.
///
/// ما تحرسه هذه الاختبارات:
///   • **حاجزٌ معماريّ**: كلُّ حقلٍ يُمسك `amountCtl` في الملفين مشروطٌ
///     بـ`isDoc` — فأيُّ تخطيطٍ جديدٍ يُضاف بلا شرطٍ يُسقط الحزمة.
///   • القيمةُ وطريقةُ الدفع **موجودتان** (لا مخفيتان) ورماديتان.
///   • **اللمسةُ تصل فعلاً** ويظهر الإشعار — لا مجرّد وجودٍ في الشجرة
///     (درسُ م239: الوجودُ لا يُثبت الوصول).
///   • تبديلُ النوع إلى «مراجعة» **يُصفّر** ما كُتب: لا قيمةَ ولا دَين.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/locked_services.dart'
    show kReviewService;
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/core/widgets/locked_field.dart'
    show LockedField, kReviewLockedMsg;
import 'package:dental_clinic_flutter/features/records/record_saver.dart'
    show SaveRecordInput, validateRecordInput;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  // ══════════════════════════════════════════════════════════════════
  //  أ) الحاجزُ المعماريّ — لا تخطيطَ منسيّ
  // ══════════════════════════════════════════════════════════════════
  group('م254/أ — حاجزٌ معماريّ: كلُّ حقلِ قيمةٍ مشروط', () {
    const files = <String>[
      'lib/features/records/add_record_screen.dart',
      'lib/features/patients/quick_visit_sheet.dart',
    ];

    test('كلُّ موضعٍ يُمسك amountCtl محكومٌ بشرطِ التوثيق', () {
      for (final path in files) {
        final src = File(path).readAsStringSync();
        final sites = <int>[];
        var i = src.indexOf('controller: amountCtl');
        while (i >= 0) {
          sites.add(i);
          i = src.indexOf('controller: amountCtl', i + 1);
        }
        expect(
          sites,
          isNotEmpty,
          reason:
              '$path لا يحمل حقلَ قيمةٍ — تغيّر الملفُ جذرياً '
              'وهذا الحاجزُ يحتاج مراجعة',
        );
        for (final at in sites) {
          // نافذةٌ سابقةٌ تكفي لالتقاط الشرط الملفوف حول الحقل.
          final before = src.substring((at - 700).clamp(0, at), at);
          expect(
            before.contains('_isDoc') || before.contains('isDoc'),
            isTrue,
            reason:
                'موضعٌ في $path يُحرّر القيمةَ بلا شرطِ «مراجعة» — '
                'وهو حرفياً ما فاتني في م253 فأبلغ عنه المالك',
          );
        }
      }
    });

    test('المُكوِّنُ المقفولُ مستعملٌ في الملفين معاً (المنصّتان §17-٣)', () {
      for (final path in files) {
        expect(
          File(path).readAsStringSync().contains('LockedField'),
          isTrue,
          reason: '$path لا يستعمل الحقلَ المقفول',
        );
      }
    });

    test('نصُّ الإشعار مصدرٌ واحدٌ لا يتفرّق', () {
      expect(kReviewLockedMsg.contains('مراجعة'), isTrue);
      expect(kReviewLockedMsg.contains('غير قابلة للتعديل'), isTrue);
      for (final path in files) {
        expect(
          File(path).readAsStringSync().contains('غير قابلة للتعديل'),
          isFalse,
          reason:
              'النصُّ يُكتب مرةً في locked_field.dart — نسخُه في '
              'الشاشات يجعل تعديلَ الصياغة يفوت موضعاً',
        );
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════
  //  أ-٢) 🔴 العِلَّةُ القاطعة: مسارُ الحفظ الموحَّد كان يرفض الصفر
  // ══════════════════════════════════════════════════════════════════
  group('م254/أ٢ — حارسُ القيمة لا يقتل المراجعة', () {
    SaveRecordInput input({required String service, required num amount}) =>
        SaveRecordInput(
          name: 'أحمد',
          date: getCurrentDate(),
          incomeDate: '',
          clinic: 'ع1',
          service: service,
          amount: amount.toDouble(),
          payment: 'كاش',
        );

    test('«مراجعة» بصفرٍ **تُقبل** — وهذا ما كان مستحيلاً في م253', () {
      expect(
        validateRecordInput(input(service: kReviewService, amount: 0)),
        isNull,
        reason:
            'كان `amount <= 0` يرفضها ⇒ تُختار المعالجةُ فلا يُحفظ '
            'شيءٌ أبداً. عِلَّةٌ قاطعةٌ شُحنت في APK 2253',
      );
    });

    test('والصفرُ يبقى مرفوضاً لكلِّ ما عداها', () {
      expect(
        validateRecordInput(input(service: 'حشو', amount: 0)),
        contains('أكبر من صفر'),
      );
      expect(
        validateRecordInput(input(service: 'تركيبات', amount: 0)),
        contains('أكبر من صفر'),
      );
    });

    test('وقيمةٌ سالبةٌ مرفوضةٌ حتى للمراجعة', () {
      expect(
        validateRecordInput(input(service: kReviewService, amount: -5)),
        isNotNull,
        reason: 'الاستثناءُ للصفر لا لكلِّ رقم',
      );
    });

    test('ومعالجةٌ عاديةٌ بقيمةٍ موجبةٍ تُقبل كما كانت', () {
      expect(validateRecordInput(input(service: 'حشو', amount: 120)), isNull);
    });
  });

  // ══════════════════════════════════════════════════════════════════
  //  ب) الورقةُ السريعة — سلوكٌ حقيقيٌّ بلمسةٍ تصل
  // ══════════════════════════════════════════════════════════════════
  group('م254/ب — الورقةُ السريعة', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m254_'));
    tearDown(() {
      BrandColors.darkMode = false;
      tmp.deleteSync(recursive: true);
    });

    ProviderContainer container() => ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
    );

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
    }

    Future<void> boot(WidgetTester tester) async {
      final c = container();
      final auth = c.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      final repos = c.read(reposProvider);
      repos.settings.set('app.config', {
        'centerName': 'مركز م254',
        'clinics': ['ع1'],
        'services': ['حشو', 'تركيبات', kReviewService],
        'payments': ['كاش', 'تحويل'],
        'servicePrices': {'حشو': 120},
      });
      repos.patients.upsertLocal({
        'id': 'p-ahmed',
        'patient_id': 'p-ahmed',
        'name': 'أحمد',
        'phone': '0911111111',
      });
      repos.records.upsertLocal({
        'id': 'r1',
        'patient_id': 'p-ahmed',
        'name': 'أحمد',
        'patient_name': 'أحمد',
        'clinic': 'ع1',
        'service': 'حشو',
        'amount': 50,
        'payment': 'كاش',
        'phone': '0911111111',
        'date': getCurrentDate(),
      });
      c.dispose();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(tmp.path),
          ],
          child: const DentalApp(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.text('السجلات'), warnIfMissed: false);
      await settle(tester);
      await tester.tap(
        find.byKey(const Key('clinic-card-ع1')),
        warnIfMissed: false,
      );
      await settle(tester);
      await tester.tap(find.text('أحمد').first, warnIfMissed: false);
      await settle(tester);
      await tester.tap(
        find.byKey(const Key('pp-add-visit')),
        warnIfMissed: false,
      );
      await settle(tester);
    }

    Future<void> pick(WidgetTester tester, String svc) async {
      await tester.tap(
        find.byKey(const Key('qv-service')),
        warnIfMissed: false,
      );
      await settle(tester);
      await tester.tap(find.text(svc).last, warnIfMissed: false);
      await settle(tester);
    }

    testWidgets('«مراجعة» ⇒ الحقلان مقفولان ظاهران لا مخفيان', (tester) async {
      await boot(tester);
      await pick(tester, kReviewService);

      expect(find.byKey(const Key('qv-amount-locked')), findsOneWidget);
      expect(find.byKey(const Key('qv-pay-locked')), findsOneWidget);
      expect(
        find.byKey(const Key('qv-amount')),
        findsNothing,
        reason: 'لا حقلَ قيمةٍ قابلاً للتحرير',
      );
      expect(find.byKey(const Key('qv-pay')), findsNothing);
      // ظاهرٌ لا غائب — وهو جوهرُ طلب المالك في م254.
      expect(find.text('0'), findsWidgets);
    });

    testWidgets('🔴 لمسُ القيمة يُطلق الإشعارَ فعلاً (لا وجودٌ في الشجرة)', (
      tester,
    ) async {
      await boot(tester);
      await pick(tester, kReviewService);
      expect(find.text(kReviewLockedMsg), findsNothing);

      await tester.tap(find.byKey(const Key('qv-amount-locked')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      expect(
        find.text(kReviewLockedMsg),
        findsOneWidget,
        reason:
            'الحقلُ المعطَّلُ لا يستجيب للمس — ولذلك لُفَّ الحقلُ '
            'بـIgnorePointer داخل GestureDetector شفّافٍ للضربات',
      );
    });

    testWidgets('ولمسُ طريقة الدفع كذلك', (tester) async {
      await boot(tester);
      await pick(tester, kReviewService);

      await tester.tap(find.byKey(const Key('qv-pay-locked')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));

      expect(find.text(kReviewLockedMsg), findsOneWidget);
    });

    testWidgets('معالجةٌ عاديةٌ ⇒ الحقلان يعملان كما كانا', (tester) async {
      await boot(tester);
      await pick(tester, 'حشو');

      expect(find.byKey(const Key('qv-amount')), findsOneWidget);
      expect(find.byKey(const Key('qv-pay')), findsOneWidget);
      expect(find.byKey(const Key('qv-amount-locked')), findsNothing);
      expect(
        find.byType(LockedField),
        findsNothing,
        reason: 'لا يتسرّب القفلُ إلى المعالجات العادية',
      );
    });

    testWidgets('التبديلُ إلى «مراجعة» يُصفّر ما كُتب — ولا دَينَ بصفر', (
      tester,
    ) async {
      await boot(tester);
      await pick(tester, 'حشو');
      await tester.enterText(find.byKey(const Key('qv-amount')), '250');
      await settle(tester);
      await tester.tap(find.byKey(const Key('qv-debt')), warnIfMissed: false);
      await settle(tester);

      await pick(tester, kReviewService);
      await tester.tap(find.byKey(const Key('qv-save')), warnIfMissed: false);
      await settle(tester);

      final c = container();
      addTearDown(c.dispose);
      final saved = c
          .read(reposProvider)
          .records
          .getAll()
          .where((r) => '${r['service']}' == kReviewService)
          .toList();
      expect(saved, hasLength(1));
      expect(
        jsNumOr0(saved.first['amount']),
        0,
        reason: 'القيمةُ المكتوبةُ سابقاً لا تنجو',
      );
      expect(
        jsTruthy(saved.first['isDebt']),
        isFalse,
        reason:
            'إخفاءُ مفتاح الدين لا يمسح قيمتَه ⇒ يُصفَّر صراحةً، '
            'وإلا وُلد دَينٌ بصفرٍ في الخزينة',
      );
    });
  });
}
