/// م205 — تلوينُ العيادات القراءة-فقط على الكمبيوتر بمفردة الهاتف نفسها.
///
///  بلاغ المالك: «العيادات التي تكون بوضع القراءة فقط تعمل بالحالة الصحيحة،
///  لكن لا يظهر عليها اللون/التنسيق الرمادي الذي يوضح أنها غير نشطة».
///
///  **الجذر المقيس:** المصدرُ واحدٌ (`readonlyClinicsProvider`) والهاتفُ
///  يلوّن به بطاقاتِه (رمادي + قفل + شارة «قراءة فقط» — patients_tab).
///  أما شجرةُ `lib/features/desktop/` كلُّها فكانت **صفرَ** إشاراتٍ إليه:
///  رقائقُ العيادات وبطاقاتُها في شاشة السجلات تُرسم بلا أي فرع — فعيادةٌ
///  محميةٌ تبدو عاديةً تماماً، والكتابةُ عليها تُرفض في الطبقة الدنيا بلا
///  أي تفسيرٍ بصري.
///
///  **العلاج من المصدر لا ترقيعاً:** المجموعةُ تُقرأ من المزوّد نفسه في
///  جذر الشاشة وتُمرَّر عبر السلسلة (اللوح ← الشريط ← الرقائق/البطاقات)،
///  والمفردةُ هي مفردةُ الهاتف حرفياً: خلفيةٌ رمادية، قفلٌ بدل الأيقونة،
///  اسمٌ باهت، وشارةُ «قراءة فقط» في الوضع الموسّع. ولا مساسَ بالسلوك:
///  الرقاقةُ تبقى قابلةً للنقر للعرض والبحث (التمايزُ بصريٌّ لا وظيفي).
library;

import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart'
    show debugForceDesktopUi;
import 'package:dental_clinic_flutter/features/desktop/screens/records_desktop.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show kCurrentStaff;
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

late Directory tmp;

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m205_');
    kCurrentStaff = null;
  });
  tearDown(() {
    debugForceDesktopUi = null;
    kCurrentStaff = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// يبذر حساباً بثلاث عيادات وحدِّ خطةٍ [maxClinics] ونشطة [active]،
  /// ومريضاً في كل عيادةٍ كي تظهر البطاقات، ثم يبني شاشة السجلات المكتبية.
  Future<ProviderContainer> mount(
    WidgetTester tester, {
    required int maxClinics,
    List<String>? active,
  }) async {
    final seed = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
    );
    final repos = seed.read(reposProvider);
    final db = seed.read(localDbProvider);
    const clinics = ['النشطة', 'المحمية', 'الثالثة'];
    repos.settings.set('app.config', {
      'centerName': 'مركز',
      'clinics': clinics,
    });
    // تخبئةُ ترخيصٍ كما تبذرها اختبارات م192 — المصدرُ الذي يشتق منه
    // clinicAccess قائمةَ القراءة-فقط.
    db.execute(
      "INSERT OR REPLACE INTO metadata(key, value, updated_at) "
      "VALUES ('license.cache', ?, datetime('now'))",
      [
        jsonEncode({
          'enforce': true,
          'status': 'active',
          'features': {'max_clinics': maxClinics, 'active_clinics': ?active},
        }),
      ],
    );
    for (final c in clinics) {
      repos.patients.upsert({'id': 'p-$c', 'name': 'مريض $c', 'clinic_id': c});
      repos.records.upsert({
        'id': 'r-$c',
        'name': 'مريض $c',
        'patient_name': 'مريض $c',
        'clinic': c,
        'total': 1000,
        'date': '2026-08-01',
      });
    }
    seed.dispose();

    debugForceDesktopUi = true;
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final c = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(home: Scaffold(body: DesktopRecordsScreen())),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    return c;
  }

  /// يوسّع شريطَ العيادات (يبدأ مطوياً رقائق). الضخُّ يتجاوز مؤجِّلَ حفظ
  /// تفضيلات المكتب (400م.ث) كي لا يبقى مؤقتٌ معلقاً عند التخلص.
  Future<void> expandStrip(WidgetTester t) async {
    await t.tap(find.byKey(const Key('dr-show-all-patients')));
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.byKey(const Key('dr-clinic-strip-toggle')));
    await t.pump(const Duration(milliseconds: 250));
    await t.pump(const Duration(milliseconds: 500));
  }

  group('م205/١ — فوق الحد: المحمية رمادية والنشطة كما هي', () {
    testWidgets('بوابة السجلات الجديدة تميّز العيادة المحمية', (tester) async {
      await mount(tester, maxClinics: 1, active: ['النشطة']);
      expect(find.byKey(const Key('dr-clinics-gateway')), findsOneWidget);
      expect(find.byKey(const Key('dr-clinic-ro-badge-المحمية')),
          findsOneWidget);
      expect(find.byKey(const Key('dr-clinic-ro-badge-النشطة')),
          findsNothing);
    });

    testWidgets('الوضع الموسّع: شارةُ «قراءة فقط» وقفلٌ للمحمية وحدها', (
      tester,
    ) async {
      await mount(tester, maxClinics: 1, active: ['النشطة']);
      await expandStrip(tester);

      // المحمية والثالثة قراءة-فقط ⇒ شارتان؛ النشطة بلا شارة.
      expect(
        find.byKey(const Key('dr-clinic-ro-badge-المحمية')),
        findsOneWidget,
        reason: 'المحمية فوق الحد ⇒ تتمايز بصرياً',
      );
      expect(
        find.byKey(const Key('dr-clinic-ro-badge-الثالثة')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('dr-clinic-ro-badge-النشطة')),
        findsNothing,
        reason: 'النشطة لا تُمس',
      );
      // نصُّ الشارة هو مفردةُ الهاتف نفسها.
      expect(find.text('قراءة فقط'), findsNWidgets(2));
    });

    testWidgets('البطاقة المحمية رماديةٌ والنشطة بلون السطح', (tester) async {
      await mount(tester, maxClinics: 1, active: ['النشطة']);
      await expandStrip(tester);

      Color bgOf(String name) {
        final inkwell = find.byKey(Key('dr-clinic-card-$name'));
        final material = tester.widget<Material>(
          find.ancestor(of: inkwell, matching: find.byType(Material)).first,
        );
        return material.color!;
      }

      expect(
        bgOf('المحمية'),
        isNot(bgOf('النشطة')),
        reason: 'اللونُ الرمادي هو الدلالة المطلوبة',
      );
    });

    testWidgets('الرقائق المطوية: قفلٌ على المحمية وحدها', (tester) async {
      await mount(tester, maxClinics: 1, active: ['النشطة']);
      await tester.tap(find.byKey(const Key('dr-show-all-patients')));
      await tester.pump(const Duration(milliseconds: 300));
      // وضع كل المرضى المطوي (رقائق) — القفل داخل رقاقة المحمية.
      final lockInProtected = find.descendant(
        of: find.byKey(const Key('dr-clinic-chip-المحمية')),
        matching: find.byIcon(Icons.lock_outline_rounded),
      );
      expect(lockInProtected, findsOneWidget);
      final lockInActive = find.descendant(
        of: find.byKey(const Key('dr-clinic-chip-النشطة')),
        matching: find.byIcon(Icons.lock_outline_rounded),
      );
      expect(lockInActive, findsNothing);
    });

    testWidgets('المحمية تبقى قابلةً للنقر (عرضٌ وبحث — لا قفل وظيفي)', (
      tester,
    ) async {
      await mount(tester, maxClinics: 1, active: ['النشطة']);
      await tester.tap(find.byKey(const Key('dr-show-all-patients')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.byKey(const Key('dr-clinic-chip-المحمية')));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 500));
      // فُتحت العيادة: زرُّ العودة لكل العيادات ظاهر.
      expect(
        find.byKey(const Key('dr-clinic-open-back')),
        findsOneWidget,
        reason: 'القراءة-فقط تعرض ولا تُقفل الدخول — كالهاتف',
      );
    });
  });

  group('م205/٢ — ضمن الحد: لا تمايزَ لأحد', () {
    testWidgets('حدٌّ يسع الجميع ⇒ لا شارات ولا أقفال', (tester) async {
      await mount(tester, maxClinics: 5);
      await expandStrip(tester);
      expect(find.text('قراءة فقط'), findsNothing);
      expect(
        find.byIcon(Icons.lock_outline_rounded),
        findsNothing,
        reason: 'التمايزُ إشارةُ حالةٍ لا زينة — لا حالةَ فلا إشارة',
      );
    });
  });

  group('م205/٣ — عقدُ المصدر: الشجرة تقرأ المزوّد نفسه', () {
    test('شاشة السجلات المكتبية تقرأ readonlyClinicsProvider', () {
      final src = File(
        'lib/features/desktop/screens/records_desktop.dart',
      ).readAsStringSync();
      expect(
        src.contains('readonlyClinicsProvider'),
        isTrue,
        reason: 'كانت شجرةُ الكمبيوتر كلُّها صفرَ إشاراتٍ إليه',
      );
      // والمطابقةُ بالتشذيب كالهاتف حرفياً.
      expect(src.contains("readonly.contains(c.name.trim())"), isTrue);
      // والمفردةُ نفسها: قفلٌ وشارة.
      expect(src.contains('Icons.lock_outline_rounded'), isTrue);
      // م412 — dart format جزّأ `Text('قراءة فقط',` على سطرين؛ نطابق النص
      // العربي الدالّ نفسه لا شكلَ السطر الهشّ.
      expect(src.contains("'قراءة فقط'"), isTrue);
    });
  });
}
