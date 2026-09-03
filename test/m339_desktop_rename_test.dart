/// م339 — **إعادةُ تسمية العيادة على المكتب: حارسٌ شاملٌ، لا إصلاح**
///
/// ## 🔴 النتيجةُ المقيسة — وتصحيحُ كلامي
///
/// قلتُ للمالك (م328 § 3.2 وم337) إنّ إعادةَ التسمية «غائبةٌ على المكتب»،
/// فطلب إصلاحَها. **والقياسُ يكذّبني**: صدفةُ المكتب تستضيف `SettingsScreen`
/// نفسَها في `showDesktopPanel` (`desktop_shell.dart:454`)، ومسارُ التحرير
/// غيرُ مشروطٍ بمنصّة، **وهذا الشاهدُ مرّ أخضرَ من أوّل تشغيلٍ صحيح**:
/// القائمةُ ⋮ ← تعديل الاسم ← الحقلُ ← حفظ ← تأكيدٌ ← الإعداداتُ والسجلاتُ
/// تتغيّر ← وتبويبُ العيادات على المكتب يعرض الاسمَ الجديد بلا إعادة تشغيل.
///
/// ⇒ **لا عطلَ يُصلَح.** الخطأُ كان في ادّعائي لا في الكود. وقاعدةُ المشروع:
/// «شاهدٌ لا يسقط = ادّعاءٌ خاطئ» — وهذا ما وقع هنا حرفياً. يبقى الملفُّ
/// **حارسَ انحدارٍ شاملاً** لمسارٍ لم يكن له حارسٌ من طرفٍ إلى طرف.
///
/// وسقط الشاهدُ مرّةً واحدةً قبل ذلك **بعيبٍ فيه**: افترض شاشةَ الإعدادات
/// مسطّحةً وهي مركزٌ (hub) بمجموعات — فأُصلح الشاهد.
///
/// ## المسارُ المُعاد إنتاجُه — كما يفعله المالك بالماوس
///
/// رقاقةُ الحساب ← لوحةُ الإعدادات ← قائمةُ العيادة ⋮ ← «تعديل الاسم» ←
/// كتابةُ الاسم ← «حفظ» ← تأكيدُ «كامل السجل» ← يجب أن يتغيّر الاسمُ في
/// الإعدادات **وفي السجلات** وأن تراه صدفةُ المكتب.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late ProviderContainer probe;

  setUp(() => tmp = Directory.systemTemp.createTempSync('m339_'));
  tearDown(() {
    debugForceDesktopUi = null;
    probe.dispose();
    tmp.deleteSync(recursive: true);
  });

  Future<void> boot(WidgetTester t) async {
    debugForceDesktopUi = true;
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);

    final c = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ]);
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    final repos = c.read(reposProvider);
    repos.settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['عيادة الشمال', 'عيادة الجنوب'],
      'services': ['حشو', 'قلع'],
      'payments': ['كاش', 'تحويل'],
    });
    // سجلٌّ في العيادة التي ستُعاد تسميتُها — ليُثبت الاكتساحُ نفسُه.
    repos.records.upsertLocal({
      'id': 'r-north-1',
      'name': 'مريض تجريبي',
      'patient_name': 'مريض تجريبي',
      'phone': '0911111111',
      'date': '2026-09-01',
      'clinic': 'عيادة الشمال',
      'service': 'حشو',
      'amount': 100,
      'payment': 'كاش',
    });
    c.dispose();

    // حاويةُ فحصٍ مستقلّةٌ تقرأ القاعدةَ نفسَها بعد كلِّ خطوة.
    probe = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ]);

    await t.pumpWidget(ProviderScope(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
      child: const DentalApp(),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  List<String> clinicsNow() {
    final v = probe.read(reposProvider).settings.get('app.config');
    final c = (v is Map ? v['clinics'] : null);
    return c is List ? c.map((e) => '$e').toList() : const [];
  }

  String recordClinic() =>
      '${probe.read(reposProvider).records.getById('r-north-1')?['clinic'] ?? ''}';

  testWidgets(
      'المكتب: تعديلُ اسم العيادة من لوحة الإعدادات ينفُذ إلى الإعدادات والسجلات وتبويب العيادات',
      (t) async {
    await boot(t);

    // ١) لوحةُ الإعدادات من رقاقة الحساب — وهي **مركزٌ** (hub) بمجموعات،
    //    فقسمُ العيادات خلفَ مجموعة «العيادات والمعالجات» (group-clinic).
    //    (أوّلُ صياغةٍ لهذا الشاهد افترضت الشاشةَ مسطّحةً فسقطت هنا — عيبُ
    //    الشاهد لا الكود.)
    await t.tap(find.byKey(const Key('desk-account-chip')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-hub')), findsOneWidget,
        reason: 'مركزُ الإعدادات لم يظهر في اللوحة');
    await t.tap(find.byKey(const Key('group-clinic')));
    await t.pumpAndSettle();
    expect(find.text('العيادات'), findsWidgets,
        reason: 'قسمُ العيادات لم يظهر بعد فتح مجموعته');

    // ٢) قائمةُ العيادة الأولى ⋮ ← تعديل الاسم.
    final menu = find.byKey(const Key('clinic-menu-0'));
    expect(menu, findsOneWidget, reason: 'زرُّ قائمة العيادة غيرُ موجود');
    await t.ensureVisible(menu);
    await t.tap(menu);
    await t.pumpAndSettle();
    final renameItem = find.byKey(const Key('clinic-rename-0'));
    expect(renameItem, findsOneWidget,
        reason: '🔴 عنصرُ «تعديل الاسم» لم يظهر في القائمة على المكتب');
    await t.tap(renameItem);
    await t.pumpAndSettle();

    // ٣) حقلُ الاسم ظهر — نكتب ونحفظ.
    final input = find.byKey(const Key('clinic-rename-input'));
    expect(input, findsOneWidget,
        reason: '🔴 حقلُ التحرير لم يظهر بعد اختيار «تعديل الاسم»');
    await t.enterText(input, 'عيادة الشمال الجديدة');
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('clinic-rename-save')));
    await t.pumpAndSettle();

    // ٤) حوارُ التأكيد — «كامل السجل».
    final confirm = find.byKey(const Key('clinic-rename-all'));
    expect(confirm, findsOneWidget,
        reason:
            '🔴 حوارُ التأكيد لم يظهر — أو ظهر خارجَ اللوحة حيث لا يُرى ولا يُنقر');
    await t.tap(confirm);
    await t.pumpAndSettle();

    // ٥) النتيجةُ المقيسةُ من القاعدة نفسِها، لا من الشاشة.
    expect(clinicsNow(), ['عيادة الشمال الجديدة', 'عيادة الجنوب'],
        reason: '🔴 الإعداداتُ لم تتغيّر — الاسمُ القديم باقٍ');
    expect(recordClinic(), 'عيادة الشمال الجديدة',
        reason: '🔴 السجلُّ بقي على الاسم القديم — الاكتساحُ لم يقع');

    // ٦) واللوحةُ نفسُها تعرض الاسمَ الجديد ولا تعرض القديم.
    expect(find.text('عيادة الشمال الجديدة'), findsWidgets);
    expect(find.text('عيادة الشمال'), findsNothing,
        reason: '🔴 الاسمُ القديم ما زال معروضاً في اللوحة بعد الحفظ');

    // ٧) 🔴 وصدفةُ المكتب **خارجَ اللوحة** ترى الاسمَ الجديد بلا إعادة تشغيل:
    //    نغلق اللوحةَ ونفتح تبويبَ العيادات (بطاقاتُ العيادات في السجلات).
    await t.tap(find.byKey(const Key('desktop-sheet-close')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('desk-tab-clinics')));
    await t.pumpAndSettle();
    expect(find.text('عيادة الشمال الجديدة'), findsWidgets,
        reason:
            '🔴 تبويبُ العيادات على المكتب لا يعرض الاسمَ الجديد — '
            'التسميةُ نفذت إلى القاعدة ولم تصل الشاشةَ حتى إعادة التشغيل');
    expect(find.text('عيادة الشمال'), findsNothing,
        reason: '🔴 الاسمُ القديم ما زال في بطاقات العيادات على المكتب');
  });
}
