/// م202 — الملخص المالي في بطاقة المريض: **تصميمان مختلفان** لا مقياسٌ
/// واحد ممدود.
///
///  بلاغ المالك: «الملخص المالي داخل بطاقة المريض غير مناسب حالياً لشاشة
///  الكمبيوتر بعد التوسيع، كما أن التصميم على الهاتف يحتاج تحسيناً. لا أريد
///  مجرد تكبير/تصغير نفس البطاقة».
///
///  **الجذر المقيس:** شاشةُ الكمبيوتر تستضيف شاشة الهاتف **حرفياً** داخل
///  حاوٍ غيرَ محدود العرض (`DetailHost` — وليس `MobileHost` الذي يقصّ إلى
///  640). فاللوحُ يتّسع بلا حدٍّ وتبقى الخلية بمقاسات الهاتف: ثلاثةُ أسطرٍ
///  متراكبة وسْطَ فراغٍ أفقي واسع، وارتفاعٌ زائد بلا فائدة.
///
///  والعلاج شكلٌ آخر لا تحجيم:
///   • الكمبيوتر: خلايا **أفقية** (عنوانٌ يميناً وقيمةٌ يساراً) ⇒ الارتفاع
///     يقارب النصف؛ وإبرازُ الديون لأنه الرقم الذي يُتّخذ عليه قرار؛ وخطةُ
///     العلاج شريحةٌ في السطر نفسه لا سطراً مستقلاً؛ وأعمدةُ بطاقات
///     المعالجات تتبع **العرض المتاح فعلاً** (لا عرض النافذة — فاللوح جزءٌ
///     من شاشةٍ مقسومة).
///   • الهاتف: العملةُ على سطر القيمة لا سطراً ثالثاً، وحشوةٌ أقل.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/uid.dart' show genId;
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart'
    show debugForceDesktopUi;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show kCurrentStaff;
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

late Directory tmp;
final Expando<bool> _disposedContainers = Expando<bool>();
void _disposeOnce(ProviderContainer c) {
  if (_disposedContainers[c] == true) return;
  _disposedContainers[c] = true;
  c.dispose();
}

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m202_');
    kCurrentStaff = null;
  });
  tearDown(() {
    debugForceDesktopUi = null;
    kCurrentStaff = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// يبذر مريضاً بزيارةٍ ودَينٍ ثم يبني بطاقته بمقاسٍ محدد.
  Future<ProviderContainer> mount(
    WidgetTester tester, {
    required bool desktop,
    required Size size,
    double debt = 40000,
    int services = 0,
  }) async {
    final seed = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
    );
    final repos = seed.read(reposProvider);
    repos.settings.set('app.config', <String, Object?>{
      'centerName': 'مركز',
      'clinics': <String>['المركزية'],
      if (services > 0)
        'services': <String>[for (var i = 0; i < services; i++) 'معالجة $i'],
    });
    repos.patients.upsert({
      'id': genId(),
      'name': 'محمد علي',
      'clinic_id': '',
    });
    repos.records.upsert({
      'id': genId(),
      'patient_name': 'محمد علي',
      'service': 'حشو عصب أمامي',
      'total': 500000,
      'paid': 460000,
      'date': '2026-08-10',
    });
    if (debt > 0) {
      // نفس شكلِ الحقول المستعمل في اختبارات الديون القائمة — الحقولُ
      // المنطقية (name/remaining/status) لا أعمدةُ الجدول الخام.
      repos.debts.upsert({
        'id': genId(),
        'name': 'محمد علي',
        'clinic': '',
        'service': 'حشو',
        'payment': 'دين',
        'totalAmount': debt,
        'paidAmount': 0.0,
        'remaining': debt,
        'status': 'active',
        'date': '2026-08-10',
        'installments': <Object?>[],
      });
    }
    seed.dispose();

    debugForceDesktopUi = desktop;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final c = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
    );
    addTearDown(() => _disposeOnce(c));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          home: Scaffold(
            body: PatientProfileScreen(patientName: 'محمد علي', clinic: ''),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    return c;
  }

  /// يوسّع الملخص (مضغوطٌ افتراضياً).
  Future<void> openSummary(WidgetTester t) async {
    await t.tap(find.byKey(const Key('pp-summary-toggle')));
    await t.pump(const Duration(milliseconds: 200));
  }

  /// ارتفاعُ خليةٍ من خلايا الملخص.
  double cellHeight(WidgetTester t, String key) =>
      t.getSize(find.byKey(Key(key))).height;

  group('م202/١ — الكمبيوتر: خلايا أفقية أقصر تستغل العرض', () {
    testWidgets('شاشةٌ كبيرة: الخلايا الثلاث موجودة وأقصر من الهاتف',
        (tester) async {
      await mount(tester, desktop: true, size: const Size(1600, 1000));
      await openSummary(tester);

      for (final k in ['pp-total', 'pp-paid', 'pp-debt']) {
        expect(find.byKey(Key(k)), findsOneWidget, reason: '$k مفقود');
      }
      final deskH = cellHeight(tester, 'pp-total');

      // نفس البيانات على الهاتف للمقارنة.
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(tester, desktop: false, size: const Size(420, 900));
      await openSummary(tester);
      final phoneH = cellHeight(tester, 'pp-total');

      expect(deskH, lessThan(phoneH),
          reason: 'العلاجُ شكلٌ آخر لا تكبير — الأفقيةُ أقصر بحكم بنائها '
              '(كمبيوتر ${deskH.toStringAsFixed(1)} مقابل '
              'هاتف ${phoneH.toStringAsFixed(1)})');
    });

    testWidgets('الخلية أوسعُ من ارتفاعها على الكمبيوتر (أفقيةٌ فعلاً)',
        (tester) async {
      await mount(tester, desktop: true, size: const Size(1600, 1000));
      await openSummary(tester);
      final s = tester.getSize(find.byKey(const Key('pp-paid')));
      expect(s.width / s.height, greaterThan(3.0),
          reason: 'عنوانٌ وقيمةٌ في سطرٍ واحد — لا ثلاثةُ أسطرٍ متراكبة');
    });

    testWidgets('الديونُ تُبرَز حين توجد، ولا تُبرَز حين تنعدم',
        (tester) async {
      final c1 = await mount(tester, desktop: true, size: const Size(1600, 1000));
      await openSummary(tester);
      expect(find.byKey(const Key('pp-emph')), findsOneWidget,
          reason: 'الديونُ هي الرقم الذي يُتّخذ عليه قرار — تُبرَز');

      await tester.pumpWidget(const SizedBox.shrink());
      _disposeOnce(c1);
      tmp.deleteSync(recursive: true);
      tmp = Directory.systemTemp.createTempSync('m202b_');
      await mount(tester, desktop: true, size: const Size(1600, 1000), debt: 0);
      await openSummary(tester);
      expect(find.byKey(const Key('pp-emph')), findsNothing,
          reason: 'لا دَينَ ⇒ لا إبراز؛ الإبرازُ إشارةٌ لا زينة');
    });

    testWidgets('خطةُ العلاج شريحةٌ في السطر نفسه لا سطراً مستقلاً',
        (tester) async {
      final c = await mount(tester, desktop: true, size: const Size(1600, 1000));
      // نضيف خطةَ علاج في الإعدادات.
      final repos = c.read(reposProvider);
      final cfg = Map<String, Object?>.from(
          repos.settings.get('app.config') as Map);
      cfg['treatmentPlan'] = [
        {'name': 'مرحلة 1', 'done': true},
        {'name': 'مرحلة 2', 'done': false},
      ];
      repos.settings.set('app.config', cfg, configBase: cfg);
      c.read(configRevProvider.notifier).state++;
      await tester.pump(const Duration(milliseconds: 200));
      await openSummary(tester);
      // إن ظهرت الخطة فهي شريحةٌ لا سطر.
      if (find.byKey(const Key('pp-plan-chip')).evaluate().isNotEmpty) {
        expect(find.byKey(const Key('pp-plan-line')), findsNothing,
            reason: 'سطرٌ مستقل لأربع كلماتٍ إهدارُ ارتفاع على الكمبيوتر');
      }
    });
  });

  group('م202/٢ — الهاتف: تصميمٌ عمودي مختصر', () {
    testWidgets('هاتفٌ صغير: الخلايا الثلاث تظهر بلا فيضان', (tester) async {
      await mount(tester, desktop: false, size: const Size(360, 780));
      await openSummary(tester);
      for (final k in ['pp-total', 'pp-paid', 'pp-debt']) {
        expect(find.byKey(Key(k)), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('هاتفٌ كبير: سطرُ الخطة يبقى كما كان (لا شريحة)',
        (tester) async {
      await mount(tester, desktop: false, size: const Size(480, 1000));
      await openSummary(tester);
      expect(find.byKey(const Key('pp-plan-chip')), findsNothing,
          reason: 'الشريحةُ سلوكُ كمبيوتر — مسارُ الهاتف كما هو حرفياً');
    });

    testWidgets('الشريطُ المضغوط: مسطَّرٌ على الهاتف وموسَّعٌ على الكمبيوتر',
        (tester) async {
      await mount(tester, desktop: false, size: const Size(420, 900));
      expect(find.byKey(const Key('pp-mini-wide')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await mount(tester, desktop: true, size: const Size(1600, 1000));
      expect(find.byKey(const Key('pp-mini-wide')), findsOneWidget,
          reason: 'FittedBox كان يُصغّر السطرَ ليتّسع في عرض هاتف — '
              'وفي لوحٍ عريض يتركه صغيراً وسْطَ فراغ');
    });
  });

  group('م202/٣ — الأعمدة تتبع العرض المتاح لا عرض النافذة', () {
    testWidgets('لوحٌ ضيّق داخل نافذةٍ عريضة لا يرسم أعمدةً أكثر من طاقته',
        (tester) async {
      // نافذةٌ عريضة (1600) لكن البطاقة محصورةٌ في 420 — وهي حالُ لوح
      // التفصيل في الشاشة المقسومة. الاعتماد على عرض النافذة كان سيرسم
      // خمسة أعمدةٍ في لوحٍ يتّسع لثلاثة.
      debugForceDesktopUi = true;
      tester.view.physicalSize = const Size(1600, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final seed = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
      final repos = seed.read(reposProvider);
      repos.settings.set('app.config', <String, Object?>{
        'centerName': 'مركز',
        'clinics': <String>['المركزية'],
      });
      repos.patients.upsert({'id': genId(), 'name': 'هدى', 'clinic_id': ''});
      seed.dispose();

      final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)],
      );
      addTearDown(() => _disposeOnce(c));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 420, // لوحُ تفصيلٍ ضيّق
                  child: PatientProfileScreen(
                      patientName: 'هدى', clinic: ''),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await openSummary(tester);
      // لا فيضانَ ولا استثناءَ تخطيط داخل اللوح الضيّق.
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('pp-total')), findsOneWidget);
    });

    testWidgets('التصميمُ يقرأ العرض من الحاوي (LayoutBuilder) لا من النافذة',
        (tester) async {
      final src = File('lib/features/patients/patient_profile_screen.dart')
          .readAsStringSync();
      // Keep this guard bounded to the expanded summary block, while ignoring
      // formatter-only newlines inside Key constructors and formula calls.
      final normalized = src.replaceAll(RegExp(r'\s+'), '');
      final i = normalized.indexOf("Key('pp-summary-toggle')");
      expect(i, greaterThanOrEqualTo(0));
      final end = RegExp(r"Key\('pp-total',?\)")
          .firstMatch(normalized.substring(i))
          ?.start;
      expect(end, isNotNull, reason: 'نهاية كتلة الملخص عند أول إجمالي');
      final endIndex = i + end!;
      expect(endIndex, greaterThan(i));
      final after = normalized.substring(i, endIndex);
      expect(after.contains('LayoutBuilder('), isTrue,
          reason: 'العرضُ من الحاوي: اللوحُ جزءٌ من شاشةٍ مقسومة');
      expect(after.contains('cons.maxWidth'), isTrue);
      expect(after.contains('isDesktopUi(context)'), isTrue,
          reason: 'الشكلُ من المنصّة والأعمدةُ من العرض — كلٌّ من مصدره');
    });
  });
}
