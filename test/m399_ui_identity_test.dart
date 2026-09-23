/// m399 UI regressions: actual registry IDs, denied rename means no success or
/// navigation, and explicit merge requires two equal valid persisted codes.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart'
    show normPhone;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/records_desktop.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_duplicates.dart';
import 'package:dental_clinic_flutter/features/patients/patient_merge.dart';
import 'package:dental_clinic_flutter/features/patients/patient_merge_ui.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

class _NavigationProbe extends NavigatorObserver {
  int replacements = 0;
  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    replacements++;
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late LocalDb db;
  late Repositories repos;
  late ProviderContainer container;
  late Directory tmp;
  late _NavigationProbe navigation;

  setUp(() {
    syncFlags.resetForTest();
    // resetForTest intentionally defaults OFF. This is the production-ID
    // reproducer; a legacy-name-only fixture would conceal the original bug.
    syncFlags.phoneIdentity = true;
    tmp = Directory.systemTemp.createTempSync('m399_ui_');
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
        localDbProvider.overrideWithValue(db),
        reposProvider.overrideWithValue(repos),
      ],
    );
    repos.settings.set('app.config', {
      'centerName': 'اختبار محلي',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    navigation = _NavigationProbe();
  });
  tearDown(() {
    container.dispose();
    db.close();
    tmp.deleteSync(recursive: true);
    debugForceDesktopUi = null;
    syncFlags.resetForTest();
  });

  String seed(String name, String phone, {String? code = '143XJ', String? id}) {
    final pid = id ?? patientKeyFor(name: name, phone: phone)!;
    repos.patients.upsertLocal({
      'id': pid,
      'name': name,
      'phone': phone,
      'phone2': '0999',
      'clinic': 'ع1',
      'file_code': code,
    });
    repos.records.upsertLocal({
      'id': 'r-$pid',
      'patient_id': pid,
      'name': name,
      'patient_name': name,
      'phone': phone,
      'clinic': 'ع1',
      'date': getCurrentDate(),
      'amount': 143.19,
      'payment': 'كاش',
      'service': 'حشو',
    });
    return pid;
  }

  Future<void> mount(
    WidgetTester t,
    Widget child, {
    bool desktop = false,
  }) async {
    debugForceDesktopUi = desktop;
    t.view.physicalSize = desktop
        ? const Size(1600, 1000)
        : const Size(440, 1400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          navigatorObservers: [navigation],
          builder: (context, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: Scaffold(body: child),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> tap(WidgetTester t, String key) async {
    final finder = find.byKey(Key(key));
    expect(finder, findsOneWidget);
    await t.ensureVisible(finder);
    await t.tap(finder);
    await t.pumpAndSettle();
  }

  Future<void> openEditor(WidgetTester t, String surface) async {
    if (surface == 'desktop-list') {
      await tap(t, 'dr-clinic-card-ع1');
      await t.tap(find.text('سالم').first, buttons: kSecondaryButton);
      await t.pumpAndSettle();
      await tap(t, 'ctx-records-edit-patient');
    } else if (surface == 'phone-list') {
      await tap(t, 'patient-more-سالم');
      await tap(t, 'act-edit-سالم');
    } else {
      await tap(t, 'pp-actions');
      await tap(t, 'pp-act-edit');
    }
  }

  String prefix(String surface) => switch (surface) {
    'desktop-list' => 'dr-edit-pat',
    'phone-list' => 'edit-pat',
    _ => 'pp-edit',
  };

  Widget screen(String surface) => switch (surface) {
    'desktop-list' => const DesktopRecordsScreen(),
    'phone-list' => const ClinicPatientsScreen(clinicName: 'ع1'),
    _ => PatientProfileScreen(
      patientName: 'سالم',
      clinic: 'ع1',
      identity: 'p:${normPhone('0911111111')}',
    ),
  };

  for (final surface in [
    'phone-profile',
    'desktop-profile',
    'phone-list',
    'desktop-list',
  ]) {
    testWidgets('$surface denied rename: no success, refresh, or replacement', (
      t,
    ) async {
      final a = seed('سالم', '0911111111');
      final b = seed('موجود', '0922222222', code: '150AB');
      await mount(t, screen(surface), desktop: surface.startsWith('desktop'));
      await openEditor(t, surface);
      final beforePatients = container.read(patientsRevProvider);
      final beforeConfig = container.read(configRevProvider);
      await t.enterText(find.byKey(Key('${prefix(surface)}-name')), 'موجود');
      await t.enterText(
        find.byKey(Key('${prefix(surface)}-phone')),
        '0922222222',
      );
      await tap(t, '${prefix(surface)}-save');
      expect(find.textContaining('لم تُحفظ التغييرات'), findsOneWidget);
      expect(find.textContaining('تم تحديث بيانات المريض'), findsNothing);
      expect(navigation.replacements, 0);
      expect(container.read(patientsRevProvider), beforePatients);
      expect(container.read(configRevProvider), beforeConfig);
      expect(repos.records.getById('r-$a')?['patient_id'], a);
      expect(repos.patients.getById(a)?['file_code'], '143XJ');
      expect(repos.patients.getById(b)?['file_code'], '150AB');
      if (surface.endsWith('profile')) {
        expect(
          t
              .widget<PatientProfileScreen>(find.byType(PatientProfileScreen))
              .patientName,
          'سالم',
        );
      }
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 5));
    });

    testWidgets(
      '$surface successful rename preserves 143XJ and original source phone',
      (t) async {
        final a = seed('سالم', '0911111111');
        await mount(t, screen(surface), desktop: surface.startsWith('desktop'));
        await openEditor(t, surface);
        await t.enterText(
          find.byKey(Key('${prefix(surface)}-name')),
          'سالم الجديد',
        );
        // A raw digits-strip would produce a different/empty reopened identity.
        const newPhone = '٠٩٢٢٢٢٢٢٢٢';
        await t.enterText(
          find.byKey(Key('${prefix(surface)}-phone')),
          newPhone,
        );
        await tap(t, '${prefix(surface)}-save');
        final destination = patientKeyFor(
          name: 'سالم الجديد',
          phone: newPhone,
        )!;
        expect(repos.patients.getById(destination)?['file_code'], '143XJ');
        expect(repos.records.getById('r-$a')?['patient_id'], destination);
        expect(repos.records.getById('r-$a')?['amount'], 143.19);
        expect(
          find.textContaining('تم تحديث بيانات المريض (1 صفاً)'),
          findsOneWidget,
        );
        expect(find.textContaining('لم تُحفظ التغييرات'), findsNothing);
        if (surface.endsWith('profile')) {
          final profile = t.widget<PatientProfileScreen>(
            find.byType(PatientProfileScreen),
          );
          expect(profile.patientName, 'سالم الجديد');
          expect(profile.identity, 'p:${normPhone(newPhone)}');
          expect(navigation.replacements, 1);
        }
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(seconds: 5));
      },
    );
  }

  testWidgets(
    'unexpected writer error rolls back and reports failure, never success',
    (t) async {
      final a = seed('سالم', '0911111111', code: '143XJ19');
      await mount(t, screen('phone-profile'));
      await openEditor(t, 'phone-profile');
      db.execute(
        "CREATE TRIGGER fail_rename BEFORE INSERT ON patients "
        "WHEN NEW.name = 'جديد' BEGIN SELECT RAISE(ABORT, 'injected'); END",
      );
      final revision = container.read(patientsRevProvider);
      await t.enterText(find.byKey(const Key('pp-edit-name')), 'جديد');
      await tap(t, 'pp-edit-save');
      expect(find.textContaining('تعذّر تحديث بيانات المريض'), findsOneWidget);
      expect(find.textContaining('تم تحديث بيانات المريض'), findsNothing);
      expect(navigation.replacements, 0);
      expect(container.read(patientsRevProvider), revision);
      expect(repos.records.getById('r-$a')?['patient_id'], a);
      expect(repos.patients.getById(a)?['file_code'], '143XJ19');
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 5));
    },
  );

  test(
    'capture uses a unique selected phone, but duplicate IDs require exact ID',
    () {
      final a = seed('سالم (الأب)', '0911111111', id: 'registry-original');
      final snapshot = patientRenameSource(
        repos,
        name: 'سالم (الأب)',
        phone: '0911111111',
      );
      expect(snapshot.patientId, a);
      expect(snapshot.phone, '0911111111');
      seed('سالم (الأب)', '0922222222');
      final selectedPhone = patientRenameSource(
        repos,
        name: 'سالم (الأب)',
        phone: '0911111111',
      );
      expect(selectedPhone.patientId, a);
      expect(selectedPhone.phone, '0911111111');

      seed('سالم (الأب)', '0911111111', id: 'registry-duplicate');
      final duplicatePhone = patientRenameSource(
        repos,
        name: 'سالم (الأب)',
        phone: '0911111111',
      );
      expect(duplicatePhone.patientId, isNull);
      expect(duplicatePhone.phone, '911111111');

      final exact = patientRenameSource(
        repos,
        name: 'سالم (الأب)',
        patientId: a,
      );
      expect(exact.patientId, a);
      expect(exact.phone, '0911111111');
    },
  );

  test('merge pair gate uses equal valid nonempty normalized codes only', () {
    expect(sharedMergeCode('143XJ', '143xj'), '143XJ');
    expect(sharedMergeCode('DENT:١٥٠-ab', '150AB'), '150AB');
    for (final pair in <(String?, String?)>[
      ('150AB', '151CD'),
      ('', ''),
      (null, '150AB'),
      ('150AB', ''),
      ('143XJ19', '143XJ19'),
    ]) {
      expect(sharedMergeCode(pair.$1, pair.$2), isNull);
    }
  });

  Future<void> mergeLauncher(WidgetTester t, String a, String b) async {
    await mount(
      t,
      Consumer(
        builder: (context, ref, _) => TextButton(
          key: const Key('open-merge'),
          onPressed: () =>
              showMergeSheet(context, ref, patientIdA: a, patientIdB: b),
          child: const Text('فتح الدمج'),
        ),
      ),
    );
    await tap(t, 'open-merge');
  }

  // م413 — بعد التعميم لم تعد الأزواج المختلفة «غير قابلة للدمج»: الواجهة
  // تعرض اختيار الرقم الباقي وتتيح الدمج بعد تأكيد المراجعة. هذه الحالات
  // توثّق أن الزر يبقى معطلاً **حتى التأكيد**، وأن بلا رقمٍ يُدمجان بلا رقم.
  for (final codes in <(String?, String?)>[
    ('150AB', '151CD'),
    ('', ''),
    ('150AB', null),
    ('143XJ19', '143XJ19'),
  ]) {
    testWidgets('merge dialog gates commit on confirmation $codes', (t) async {
      final a = seed('الأول', '0911111111', code: codes.$1);
      final b = seed('الثاني', '0922222222', code: codes.$2);
      await mergeLauncher(t, a, b);
      // قبل تأكيد المراجعة الزر معطّل دائماً — لم يُدمج شيء.
      expect(
        t.widget<TextButton>(find.byKey(const Key('merge-ok'))).onPressed,
        isNull,
      );
      // ولم يعد نصُّ «لا يمكن الدمج» يظهر — الدمج العام متاح.
      expect(find.textContaining('لا يمكن الدمج'), findsNothing);
      expect(repos.patients.getById(a), isNotNull);
      expect(repos.patients.getById(b), isNotNull);
      await tap(t, 'merge-cancel');
      expect(listMerges(repos), isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final desktop in [false, true]) {
    testWidgets(
      'duplicate code actual-ID flow, same-name phones and direction desktop=$desktop',
      (t) async {
        const name = 'سالم (الأب)';
        final a = seed(name, '0911111111', code: '150AB', id: 'registry-a');
        final b = seed(name, '0922222222', code: '150AB', id: 'registry-b');
        await mount(
          t,
          const SingleChildScrollView(child: FileCodesSection()),
          desktop: desktop,
        );
        expect(find.byKey(Key('fc-holder-$a')), findsOneWidget);
        expect(find.byKey(Key('fc-holder-$b')), findsOneWidget);
        expect(
          find.text(patientMergeLabel(repos.patients.getById(a)!)),
          findsOneWidget,
        );
        expect(
          find.text(patientMergeLabel(repos.patients.getById(b)!)),
          findsOneWidget,
        );
        await tap(t, 'fc-merge-150AB');
        expect(find.byKey(Key('merge-keep-$a')), findsOneWidget);
        expect(find.byKey(Key('merge-keep-$b')), findsOneWidget);
        expect(
          t.widget<TextButton>(find.byKey(const Key('merge-ok'))).onPressed,
          isNull,
        );
        // Explicit direction, then cancellation is non-mutating.
        await tap(t, 'merge-keep-$a');
        await tap(t, 'merge-confirm-pair');
        await tap(t, 'merge-cancel');
        expect(listMerges(repos), isEmpty);
        await tap(t, 'fc-merge-150AB');
        await tap(t, 'merge-keep-$a');
        await tap(t, 'merge-confirm-pair');
        await tap(t, 'merge-ok');
        expect(repos.patients.getById(b), isNull);
        expect(
          repos.patients.getById(a)?['name'],
          name,
          reason: 'never strip a legitimate parenthesized name',
        );
        expect(repos.patients.getById(a)?['file_code'], '150AB');
        expect(repos.records.getById('r-$b')?['patient_id'], a);
        expect(repos.records.getById('r-$b')?['name'], name);
        expect(listMerges(repos), hasLength(1));
        await t.pumpWidget(const SizedBox.shrink());
        await t.pump(const Duration(seconds: 5));
      },
    );
  }

  testWidgets(
    // م413 — الكاتب يعيد قراءة الأرقام لحظة التنفيذ، لا يثق بالمعاينة. بعد
    // التعميم نثبته بجعل الرقم المختار يتوقف عن مطابقة أيِّ ملف: لو تغيّر
    // رقمُ الملفين معاً قبل التأكيد، يصير kept القديم أجنبياً فيُرفض بلا كتابة.
    'writer rechecks codes changed after preview before confirmation',
    (t) async {
      final a = seed('أول', '0911111111', code: '150AB');
      final b = seed('ثان', '0922222222', code: '150AB');
      await mergeLauncher(t, a, b);
      await tap(t, 'merge-confirm-pair');
      // المعاينة اقترحت 150AB. نغيّر رقمَي الملفين معاً قبل الضغط ⇒ 150AB
      // لم يعد يطابق أيّ ملف ⇒ الكاتب يرفض رغم تأكيد الواجهة.
      repos.patients.upsertLocal({
        ...repos.patients.getById(a)!,
        'file_code': '700XX',
      });
      repos.patients.upsertLocal({
        ...repos.patients.getById(b)!,
        'file_code': '151CD',
      });
      await tap(t, 'merge-ok');
      expect(repos.patients.getById(a), isNotNull);
      expect(repos.patients.getById(b)?['file_code'], '151CD');
      expect(
        listMerges(repos),
        isEmpty,
        reason: 'الرقم القديم صار أجنبياً ⇒ رُفض الدمج رغم تأكيد الواجهة',
      );
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump(const Duration(seconds: 5));
    },
  );

  testWidgets(
    'three code holders stay conservative: all shown, no guessed pair',
    (t) async {
      for (var i = 0; i < 3; i++) {
        seed('مريض $i', '091111111$i', code: i == 2 ? 'DENT:١٥٠-ab' : '150AB');
      }
      await mount(t, const SingleChildScrollView(child: FileCodesSection()));
      expect(find.byKey(const Key('fc-merge-150AB')), findsNothing);
      for (final row in repos.patients.getAll()) {
        expect(find.byKey(Key('fc-holder-${row['id']}')), findsOneWidget);
      }
      expect(listMerges(repos), isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
