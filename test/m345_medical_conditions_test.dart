/// م345 — 🔴 **الأمراضُ العامة قابلةٌ للتعديل من الإعدادات — ومتزامنة**
///
/// ## طلبُ المالك (2026-09-03)
///
/// «الأمراض العامة ببطاقة الملاحظات الطبية ثابت حالياً (أضف خيار بالإعدادات
/// يجعل إمكانية إضافة أمراض أخرى أو التعديل على الحالي ممكنة أو حذف) وتزامن
/// سحابياً».
///
/// ## القياسُ قبل التغيير
///
/// `medConditions` ثابتٌ في `medical_info_dialog.dart` (8 عناصر)، ولا مفتاحَ
/// له في `app.config`، ولا قسمَ له في الإعدادات.
///
/// ## ما يحرسه هذا الملف
///
/// §أ المصدر: الإعداداتُ أو الافتراضياتُ الثمانية؛ التنقيةُ؛ ولا نقصَ صامت.
/// §ب الحوارُ يعرض القائمةَ المضبوطة، ويُبقي مرضاً محفوظاً حُذف من القائمة.
/// §ج قسمُ الإعدادات: إضافةٌ وحذفٌ يكتبان `config.medConditions`.
/// §د التزامن: المفتاحُ غيرُ مدرجٍ في واصفات الدمج ⇒ LWW للقائمة كلِّها —
///    فلا يحتاج واصفاً، ويصل الحذفُ الأجهزةَ الأخرى.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/sync/merge/descriptors.dart';
import 'package:dental_clinic_flutter/features/records/medical_conditions.dart';
import 'package:dental_clinic_flutter/features/records/medical_info_dialog.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  group('م345/أ — المصدر', () {
    test('🔴 الغيابُ ⇒ الافتراضياتُ الثمانيةُ حرفاً', () {
      expect(medConditionsOf(null), kDefaultMedConditions);
      expect(medConditionsOf(const {}), kDefaultMedConditions);
      expect(kDefaultMedConditions, hasLength(8));
      expect(kDefaultMedConditions, contains('حمل'));
    });

    test('🔴 القائمةُ المضبوطةُ تُقرأ منقّاةً بلا تكرارٍ ولا فراغ', () {
      final got = medConditionsOf(const {
        kMedConditionsCfgKey: ['السكري', ' الربو ', '', 'السكري', 'هشاشة'],
      });
      expect(got, ['السكري', 'الربو', 'هشاشة']);
    });

    test('🔴 قائمةٌ خاويةٌ بعد التنقية = غياب (لا يختفي القسمُ بتعديلٍ خاطئ)',
        () {
      expect(medConditionsOf(const {kMedConditionsCfgKey: ['', '  ']}),
          kDefaultMedConditions);
      expect(medConditionsOf(const {kMedConditionsCfgKey: 'نصٌّ لا قائمة'}),
          kDefaultMedConditions);
    });

    test('🔴 لا نقصَ صامت: المحفوظُ للمريض ولم يبقَ في القائمة يُلحق آخراً',
        () {
      final shown = medConditionsForPatient(
          const ['السكري', 'الربو'], const ['الربو', 'أمراض الكلى']);
      expect(shown, ['السكري', 'الربو', 'أمراض الكلى'],
          reason: '🔴 «أمراض الكلى» حُذفت من القائمة لكنها مسجَّلةٌ للمريض');
    });
  });

  group('م345/ب — الحوارُ يعرض المضبوطَ ويُبقي المحفوظ', () {
    Future<void> open(WidgetTester t, List<String> conditions,
        Map<String, Object?> initial) async {
      await t.pumpWidget(MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                key: const Key('open'),
                onPressed: () => showMedicalInfoDialog(ctx,
                    patientName: 'مريض',
                    initial: initial,
                    conditions: conditions),
                child: const Text('افتح'),
              ),
            ),
          ),
        ),
      ));
      await t.tap(find.byKey(const Key('open')));
      await t.pumpAndSettle();
      final edit = find.byKey(const Key('med-edit'));
      if (edit.evaluate().isNotEmpty) {
        await t.tap(edit.first);
        await t.pumpAndSettle();
      }
    }

    testWidgets('🔴 قائمةٌ مخصّصةٌ تظهر رقائقَها، ولا تظهر الافتراضيةُ المحذوفة',
        (t) async {
      await open(t, const ['السكري', 'هشاشة العظام'], const {});
      expect(find.byKey(const Key('med-cond-هشاشة العظام')), findsOneWidget,
          reason: '🔴 مرضٌ أضافه المالكُ لا يظهر في البطاقة');
      expect(find.byKey(const Key('med-cond-الربو')), findsNothing,
          reason: '🔴 مرضٌ حذفه المالكُ ما زال يظهر');
    });

    testWidgets('🔴 مرضٌ محفوظٌ للمريض حُذف من القائمة يبقى ظاهراً موسوماً «سابق»',
        (t) async {
      await open(t, const ['السكري'], const {
        'conditions': ['أمراض الكلى'],
      });
      expect(find.byKey(const Key('med-cond-أمراض الكلى')), findsOneWidget,
          reason: '🔴 نقصٌ صامت: المرضُ المسجَّلُ اختفى من البطاقة');
      expect(find.textContaining('سابق'), findsWidgets);
    });

    testWidgets('فحصٌ مضادّ: قاعدةُ «حمل للإناث فقط» باقيةٌ مع القائمة المخصّصة',
        (t) async {
      await open(t, const ['حمل', 'السكري'], const {'gender': 'ذكر'});
      expect(find.byKey(const Key('med-cond-حمل')), findsNothing,
          reason: 'الحملُ لا يُعرض لذكر — القاعدةُ بالاسم لا بالموضع');
      expect(find.byKey(const Key('med-cond-السكري')), findsOneWidget);
    });
  });

  group('م345/ج — قسمُ الإعدادات يكتب config.medConditions', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m345_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    testWidgets('🔴 إضافةُ مرضٍ ثم حذفُ آخر يصلان الإعدادات', (t) async {
      t.view.physicalSize = const Size(420, 1200);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      final ov = [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ];
      final c0 = ProviderContainer(overrides: ov);
      final auth = c0.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      c0.read(reposProvider).settings.set('app.config', {
        'centerName': 'م',
        'clinics': ['ع1'],
        'services': ['حشو'],
        'payments': ['كاش'],
      });
      c0.dispose();

      await t.pumpWidget(ProviderScope(overrides: ov, child: const DentalApp()));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      // الإعدادات (ترسُ الرأس — بلا مفتاح، فبالتلميح) ← مجموعةُ «الملف الطبي».
      await t.tap(find.byTooltip('الإعدادات'), warnIfMissed: false);
      await t.pumpAndSettle();
      final group = find.byKey(const Key('group-medical'));
      expect(group, findsOneWidget,
          reason: '🔴 لا قسمَ للملف الطبي في الإعدادات');
      await t.ensureVisible(group);
      await t.tap(group);
      await t.pumpAndSettle();

      // إضافة
      await t.enterText(find.byKey(const Key('medcond-add')), 'هشاشة العظام');
      await t.tap(find.byKey(const Key('medcond-add-btn')));
      await t.pumpAndSettle();
      // 🔴 حاويةٌ جديدةٌ لكلِّ قراءة: مخبأُ الإعدادات المُجمَّعة في الاتصال
      //    الثاني مطبوعٌ بـtotal_changes() **لاتصاله هو**، فلا يرى حذفاً كتبه
      //    اتصالُ التطبيق بعد أوّل قراءة (رأى الإضافةَ لأنها أوّلُ قراءة). وهذا
      //    شأنُ الفحص لا التطبيق — اتصالٌ واحدٌ فيه. أوّلُ صياغةٍ سقطت هنا.
      List<String> cfgList() {
        final c = ProviderContainer(overrides: ov);
        try {
          final v = c.read(reposProvider).settings.get('app.config');
          final l = v is Map ? v[kMedConditionsCfgKey] : null;
          return l is List ? l.map((e) => '$e').toList() : const [];
        } finally {
          c.dispose();
        }
      }
      expect(cfgList(), contains('هشاشة العظام'),
          reason: '🔴 الإضافةُ لم تُكتب في الإعدادات');
      expect(cfgList().length, kDefaultMedConditions.length + 1,
          reason: 'أوّلُ تعديلٍ يبدأ من الافتراضيات الثمانية');

      // حذف «الربو»
      final del = find.byKey(const Key('medcond-del-الربو'));
      expect(del, findsOneWidget);
      await t.ensureVisible(del);
      await t.tap(del);
      await t.pumpAndSettle();
      expect(cfgList(), isNot(contains('الربو')),
          reason: '🔴 الحذفُ لم يُكتب في الإعدادات');
    });
  });

  group('م345/د — التزامن', () {
    test('المفتاحُ غيرُ مدرجٍ كـset في واصفات الدمج — فالحذفُ يصل الأجهزةَ الأخرى',
        () {
      // القوائمُ في app.config تُخزَّن **صفاً لكلِّ عنصر** (config_rows.dart:
      // diffConfigToRows) وحذفُ عنصرٍ شاهدُ قبرٍ يُزامَن. أمّا واصفُ `set`
      // (اتحادٌ محض) فكان سيُعيد المحذوفَ من الجهاز الآخر — وهو ما يجب ألّا
      // يكون لهذه القائمة.
      expect(configStrategy.fields.containsKey(kMedConditionsCfgKey), isFalse,
          reason: 'لو أُدرج كـset لصار الحذفُ مستحيلاً بين جهازين');
      expect(configStrategy.defaultStrategy, isNotNull);
    });
  });
}
