// م192/د — اختبارات حواري «العيادات النشطة» و«المساحة الإضافية» في بطاقة
// المستخدم:
//   • حوار العيادات يجلب الحالة الحية، يمنع تجاوز الحد، ويرسل الاختيار
//     إلى admin_set_active_clinics.
//   • حوار المساحة الإضافية يعرض القيمة الحالية ويرسل الميغابايت (وصفرٌ
//     يزيلها) إلى admin_set_extra_storage.
//   • نموذج UserClinics يقرأ حمولة admin_get_clinics بأمان.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:control_panel/user_detail_sheet.dart';
import 'package:control_panel/user_models.dart';

import 'screens_test.dart' show FakeApi;

Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => Directionality(
    textDirection: TextDirection.rtl,
    child: child ?? const SizedBox.shrink(),
  ),
  home: home,
);

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 250));
}

Future<FakeApi> _openSheet(WidgetTester tester) async {
  final api = FakeApi();
  await tester.pumpWidget(
    _app(
      Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showUserDetailSheet(context, api, api.fakeUser()),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await _settle(tester);
  return api;
}

Future<void> _openTile(WidgetTester tester, Key key) async {
  await tester.dragUntilVisible(
    find.byKey(key),
    find.byKey(const Key('user-sheet')),
    const Offset(0, -220),
  );
  // بعد السحب قد يبقى البند خلف حافة القص — ثبّته ظاهراً ثم انقر.
  await tester.ensureVisible(find.byKey(key));
  await _settle(tester);
  await tester.tap(find.byKey(key), warnIfMissed: false);
  await _settle(tester);
  await _settle(tester);
}

void main() {
  group('نموذج UserClinics', () {
    test('يقرأ الحمولة كاملة ويطهّر الفراغات', () {
      final uc = UserClinics.fromJson({
        'clinics': ['أ', ' ب ', ''],
        'active_clinics': ['أ'],
        'max_clinics': 2,
        'extra_storage_mb': 300,
        'readonly': ['ب'],
      });
      expect(uc.clinics, ['أ', 'ب']);
      expect(uc.active, ['أ']);
      expect(uc.maxClinics, 2);
      expect(uc.extraStorageMb, 300);
      expect(uc.readonly, ['ب']);
    });

    test('حمولة فارغة/ناقصة لا تنهار', () {
      final uc = UserClinics.fromJson(const {});
      expect(uc.clinics, isEmpty);
      expect(uc.maxClinics, 0);
      expect(uc.extraStorageMb, 0);
    });
  });

  group('حوار العيادات النشطة', () {
    testWidgets('يعرض العيادات والحد، يمنع تجاوزه، ويحفظ الاختيار', (
      tester,
    ) async {
      final api = await _openSheet(tester);
      await _openTile(tester, const Key('op-active-clinics'));

      // العيادات الثلاث ظاهرة وحالة القراءة-فقط معلَّمة.
      expect(find.byKey(const Key('ac-pick-عيادة أ')), findsOneWidget);
      expect(find.byKey(const Key('ac-pick-عيادة ب')), findsOneWidget);
      expect(find.text('قراءة فقط حالياً'), findsNWidgets(2));
      expect(find.textContaining('حد الخطة: 1'), findsOneWidget);

      // الحد 1 والنشطة «أ» — محاولة إضافة «ب» تُهمل (لا يتجاوز الحد).
      await tester.tap(find.byKey(const Key('ac-pick-عيادة ب')));
      await _settle(tester);
      expect(find.textContaining('المختار: 1 من 1'), findsOneWidget);

      // بدّل: أزل «أ» ثم اختر «ب» — يقبل، ثم احفظ.
      await tester.tap(find.byKey(const Key('ac-pick-عيادة أ')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('ac-pick-عيادة ب')));
      await _settle(tester);
      await tester.tap(find.byKey(const Key('ac-save')));
      await _settle(tester);

      expect(api.activeClinicsCalls, [
        ['عيادة ب'],
      ]);
    });

    testWidgets('اختيار فارغ ⇒ زر الحفظ معطّل', (tester) async {
      final api = await _openSheet(tester);
      await _openTile(tester, const Key('op-active-clinics'));
      await tester.tap(find.byKey(const Key('ac-pick-عيادة أ')));
      await _settle(tester);
      final btn = tester.widget<FilledButton>(find.byKey(const Key('ac-save')));
      expect(btn.onPressed, isNull);
      expect(api.activeClinicsCalls, isEmpty);
    });
  });

  group('حوار المساحة الإضافية', () {
    testWidgets('يعرض الحالية، يحفظ قيمة جديدة بالميغابايت', (tester) async {
      final api = await _openSheet(tester);
      api.clinicsResult = const UserClinics(
        clinics: ['عيادة أ'],
        active: [],
        maxClinics: 0,
        extraStorageMb: 300,
        readonly: [],
      );
      await _openTile(tester, const Key('op-extra-storage'));

      // القيمة الحالية معبّأة.
      expect(find.widgetWithText(TextField, '300'), findsOneWidget);

      await tester.enterText(find.byKey(const Key('extra-mb-field')), '30720');
      await tester.tap(find.byKey(const Key('extra-save')));
      await _settle(tester);
      expect(api.extraStorageCalls, [30720]);
    });

    testWidgets('فراغ/صفر ⇒ إزالة (يرسل 0)', (tester) async {
      final api = await _openSheet(tester);
      await _openTile(tester, const Key('op-extra-storage'));
      await tester.enterText(find.byKey(const Key('extra-mb-field')), '');
      await tester.tap(find.byKey(const Key('extra-save')));
      await _settle(tester);
      expect(api.extraStorageCalls, [0]);
    });
  });
}
