import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_scan.dart';
import 'package:dental_clinic_flutter/features/patients/open_patient_profile.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show patientSearchProvider;
import 'package:dental_clinic_flutter/features/patients/profile_actions.dart';
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show applyStaffSession;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

typedef JMap = Map<String, Object?>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LocalDb db;
  late Repositories repos;
  late ProviderContainer container;
  late Directory tmp;

  const phone = '0910000001';
  const identity = 'p:910000001';
  const code = '150AB';
  const config = <String, Object?>{
    'centerName': 'مختبر حراسة الهوية',
    'clinics': ['A', 'B'],
    'services': ['حشو'],
    'payments': ['كاش'],
    'servicePrices': {'حشو': 100},
  };

  setUp(() {
    syncFlags.resetForTest();
    syncFlags.phoneIdentity = true;
    applyStaffSession(null);
    tmp = Directory.systemTemp.createTempSync('m410_identity_guard_');
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
    repos.settings.set('app.config', config);
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
        localDbProvider.overrideWithValue(db),
        reposProvider.overrideWithValue(repos),
        appConfigProvider.overrideWithValue(config),
        writableClinicsProvider.overrideWithValue(['A', 'B']),
        scopedDayReadsProvider.overrideWithValue(false),
      ],
    );
  });

  tearDown(() {
    container.dispose();
    db.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    debugForceDesktopUi = null;
    applyStaffSession(null);
    syncFlags.resetForTest();
  });

  String addPatient(
    String name, {
    String ph = phone,
    String fileCode = code,
    String? id,
  }) {
    final pid = id ?? patientKeyFor(name: name, phone: ph)!;
    repos.patients.upsertLocal({
      'id': pid,
      'patient_id': pid,
      'name': name,
      'phone': ph,
      'file_code': fileCode,
      'notes': 'بيانات اصطناعية فقط',
    });
    return pid;
  }

  void addRecord(
    String id,
    String patientId,
    String name, {
    String ph = phone,
    String clinic = 'A',
    num amount = 100,
    Map<String, Object?> extra = const {},
  }) {
    repos.records.upsertLocal({
      'id': id,
      'patient_id': patientId,
      'patient_name': name,
      'name': name,
      'phone': ph,
      'clinic': clinic,
      'date': '2026-09-01',
      'incomeDate': '2026-09-01',
      'service': 'حشو',
      'payment': 'كاش',
      'amount': amount,
      ...extra,
    });
  }

  String identityDump() => jsonEncode({
    for (final table in const [
      'patients',
      'records',
      'prosthetics',
      'debts',
      'appointments',
      'xrays',
      'queue_patients',
    ])
      table: db.query('SELECT * FROM "$table" ORDER BY id'),
  });

  Future<void> mountProfile(
    WidgetTester tester, {
    required String name,
    String patientId = '',
    String clinic = 'A',
    String profileIdentity = identity,
  }) async {
    debugForceDesktopUi = false;
    tester.view.physicalSize = const Size(440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(dark: false),
          builder: (context, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: Scaffold(
            body: PatientProfileScreen(
              patientName: name,
              patientId: patientId,
              clinic: clinic,
              identity: profileIdentity,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  }

  Future<void> doubleTap(WidgetTester tester, String key) async {
    final target = find.byKey(Key(key));
    expect(target, findsOneWidget);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  }

  String fieldText(WidgetTester tester, String key) =>
      tester.widget<TextField>(find.byKey(Key(key))).controller!.text;

  testWidgets('محرر الرقم يقرأ ويحفظ PID الحديث نفسه', (tester) async {
    const name = 'ملف حديث';
    final pid = addPatient(name);
    addRecord('modern-visit', pid, name);

    await mountProfile(tester, name: name, patientId: pid);
    await doubleTap(tester, 'pp-file-code-edit-target');

    expect(fieldText(tester, 'file-code-manual-field'), code);
    await tester.enterText(
      find.byKey(const Key('file-code-manual-field')),
      '152EF',
    );
    await tester.tap(find.byKey(const Key('file-code-manual-ok')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('file-code-manual-confirm')), findsOneWidget);
    await tester.tap(find.byKey(const Key('file-code-manual-confirm-yes')));
    await tester.pumpAndSettle();

    expect(repos.patients.getById(pid)?['file_code'], '152EF');
    expect(repos.patients.getById(name), isNull);
  });

  testWidgets('وجود شقيق legacy بالاسم لا يقرأه ولا يغير رقمه', (tester) async {
    const name = 'اسم مشترك';
    final modern = addPatient(name);
    final legacy = addPatient(name, ph: '', fileCode: '151CD', id: name);
    addRecord('modern-only', modern, name);
    final legacyBefore = db.queryFirst('SELECT * FROM patients WHERE id = ?', [
      legacy,
    ]);

    await mountProfile(tester, name: name, patientId: modern);
    await doubleTap(tester, 'pp-file-code-edit-target');

    expect(fieldText(tester, 'file-code-manual-field'), code);
    await tester.enterText(
      find.byKey(const Key('file-code-manual-field')),
      '152EF',
    );
    await tester.tap(find.byKey(const Key('file-code-manual-ok')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('file-code-manual-confirm-yes')));
    await tester.pumpAndSettle();

    expect(repos.patients.getById(modern)?['file_code'], '152EF');
    expect(
      db.queryFirst('SELECT * FROM patients WHERE id = ?', [legacy]),
      legacyBefore,
    );
  });

  testWidgets('تغير الرقم أثناء الحوار يرفض الكتابة القديمة', (tester) async {
    const name = 'ملف تغير بالتزامن';
    final pid = addPatient(name);
    addRecord('stale-visit', pid, name);

    await mountProfile(tester, name: name, patientId: pid);
    await doubleTap(tester, 'pp-file-code-edit-target');
    expect(fieldText(tester, 'file-code-manual-field'), code);

    expect(
      repos.patients.setFileCodeManually(pid, '151CD'),
      SetFileCodeOutcome.replaced,
    );
    await tester.enterText(
      find.byKey(const Key('file-code-manual-field')),
      '152EF',
    );
    await tester.tap(find.byKey(const Key('file-code-manual-ok')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('file-code-manual-confirm-yes')));
    await tester.pumpAndSettle();

    expect(repos.patients.getById(pid)?['file_code'], '151CD');
    expect(find.textContaining('تغيّر رقم الملف أثناء عملك'), findsOneWidget);
  });

  testWidgets('PID الدقيق يمنع عرض سجل سمي مطابق بالاسم والهاتف والعيادة', (
    tester,
  ) async {
    // Page reads require the active account scope established by production
    // auth/session providers. Bind it before creating this visit-list fixture.
    db.setOwnerUid('current-owner');
    const name = 'توأمان متطابقان ظاهرياً';
    final first = addPatient(name, id: 'opaque-first');
    final second = addPatient(name, id: 'opaque-second', fileCode: '151CD');
    addRecord(
      'first-owned',
      first,
      name,
      extra: const {'service': 'خدمة الأول'},
    );
    addRecord(
      'second-owned',
      second,
      name,
      amount: 900,
      extra: const {'service': 'خدمة الثاني'},
    );

    await mountProfile(tester, name: name, patientId: first);

    expect(find.text('خدمة الأول'), findsOneWidget);
    expect(find.text('خدمة الثاني'), findsNothing);
  });

  test('الحذف بمعرف دقيق لا يمس سمي مطابقاً بالكامل', () {
    const name = 'توأمان للحذف';
    final first = addPatient(name, id: 'delete-first');
    final second = addPatient(name, id: 'delete-second', fileCode: '151CD');
    addRecord('delete-first-record', first, name, amount: 100);
    addRecord('delete-second-record', second, name, amount: 900);
    final secondPatientBefore = db.queryFirst(
      'SELECT * FROM patients WHERE id = ?',
      [second],
    );
    final secondRecordBefore = db.queryFirst(
      'SELECT * FROM records WHERE id = ?',
      ['delete-second-record'],
    );

    deletePatientData(
      repos,
      config,
      name: name,
      patientId: first,
      clinic: 'A',
      identity: identity,
      phone: phone,
      db: db,
      meter: StorageMeter(db),
    );

    expect(repos.records.getById('delete-first-record'), isNull);
    expect(repos.patients.getById(first), isNull);
    expect(
      db.queryFirst('SELECT * FROM patients WHERE id = ?', [second]),
      secondPatientBefore,
    );
    expect(
      db.queryFirst('SELECT * FROM records WHERE id = ?', [
        'delete-second-record',
      ]),
      secondRecordBefore,
    );
    expect(repos.records.getById('delete-second-record')?['amount'], 900);
  });

  testWidgets('اختفاء PID الدقيق بعد فتح الملف يمنع fallback إلى سمي', (
    tester,
  ) async {
    const name = 'ملف حُذف أثناء العمل';
    final pid = addPatient(name);
    addRecord('stale-patient-visit', pid, name);
    await mountProfile(tester, name: name, patientId: pid);

    repos.patients.delete(pid);
    await doubleTap(tester, 'pp-phone-edit-target');

    expect(find.byKey(const Key('pp-edit-name')), findsNothing);
    expect(find.textContaining('تغيّرت هوية الملف منذ فتحه'), findsOneWidget);
    expect(repos.records.getById('stale-patient-visit')?['patient_id'], pid);
  });

  testWidgets('تغير اسم PID بعد فتح الملف يمنع الكتابة على صف stale', (
    tester,
  ) async {
    const name = 'ملف تغيّر اسمه أثناء العمل';
    final pid = addPatient(name);
    addRecord('stale-name-visit', pid, name);
    await mountProfile(tester, name: name, patientId: pid);

    repos.patients.updateLocal(pid, {'name': 'اسم أحدث من جهاز آخر'});
    await doubleTap(tester, 'pp-phone-edit-target');

    expect(find.byKey(const Key('pp-edit-name')), findsNothing);
    expect(find.textContaining('تغيّرت هوية الملف منذ فتحه'), findsOneWidget);
    expect(repos.patients.getById(pid)?['name'], 'اسم أحدث من جهاز آخر');
    expect(repos.records.getById('stale-name-visit')?['name'], name);
  });

  testWidgets('تغير الهاتف الثاني أثناء حوار التعديل يمنع overwrite stale', (
    tester,
  ) async {
    const name = 'ملف يتزامن أثناء الحوار';
    final pid = addPatient(name);
    repos.patients.updateLocal(pid, {'phone2': '0912000000'});
    addRecord('dialog-stale-visit', pid, name);
    await mountProfile(tester, name: name, patientId: pid);
    await doubleTap(tester, 'pp-phone-edit-target');
    expect(find.byKey(const Key('pp-edit-name')), findsOneWidget);

    repos.patients.updateLocal(pid, {'phone2': '0999000000'});
    await tester.enterText(
      find.byKey(const Key('pp-edit-name')),
      'اسم لا يجب حفظه',
    );
    await tester.tap(find.byKey(const Key('pp-edit-save')));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('تغيّرت بيانات الملف أثناء فتح النافذة'),
      findsOneWidget,
    );
    expect(repos.patients.getById(pid)?['phone2'], '0999000000');
    expect(repos.patients.getById(pid)?['name'], name);
    expect(repos.records.getById('dialog-stale-visit')?['name'], name);
  });

  testWidgets('البحث برقم الملف يفتح حامل الرقم بمعرفه الدقيق', (tester) async {
    const name = 'اسمان متشابهان';
    final first = addPatient(name);
    final second = addPatient(name, ph: '0920000002', fileCode: '151CD');
    addRecord('first-visit', first, name, clinic: 'A');
    addRecord('second-visit', second, name, ph: '0920000002', clinic: 'B');
    debugForceDesktopUi = false;
    tester.view.physicalSize = const Size(440, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildAppTheme(dark: false),
          home: Consumer(
            builder: (context, ref, _) => FilledButton(
              key: const Key('scan-second'),
              onPressed: () => handleFileCodeSubmit(context, ref, '151CD'),
              child: const Text('افتح'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('scan-second')));
    await tester.pumpAndSettle();

    final profile = tester.widget<PatientProfileScreen>(
      find.byType(PatientProfileScreen),
    );
    expect(profile.patientId, second);
    expect(profile.patientName, name);
    expect(profile.clinic, 'B');
    expect(profile.identity, 'p:920000002');
  });

  testWidgets('فتح اسم وهاتف يطابقان PIDين يطلب اختياراً ولا يفتح الأول', (
    tester,
  ) async {
    const name = 'هوية مزدوجة';
    addPatient(name, id: 'duplicate-one');
    addPatient(name, id: 'duplicate-two', fileCode: '151CD');
    debugForceDesktopUi = false;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) => FilledButton(
              key: const Key('open-ambiguous'),
              onPressed: () => openPatientProfileByName(
                context,
                ref,
                name,
                identity: identity,
              ),
              child: const Text('افتح'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-ambiguous')));
    await tester.pumpAndSettle();

    expect(find.byType(PatientProfileScreen), findsNothing);
    expect(container.read(patientSearchProvider), name);
  });

  test('recordId يحل جدول records فقط ولا ينقل طفلاً لمالك خاطئ', () {
    const aName = 'مالك دين';
    const bName = 'مالك سجل';
    final a = addPatient(aName);
    final b = addPatient(bName, ph: '0920000002', fileCode: '151CD');
    repos.debts.upsertLocal({
      'id': 'shared-id',
      'patient_id': a,
      'patient_name': aName,
      'name': aName,
      'phone': phone,
      'clinic': 'A',
      'date': '2026-09-01',
      'total': 80,
      'paid': 20,
      'remaining': 60,
    });
    addRecord('shared-id', b, bName, ph: '0920000002', amount: 100);
    addRecord(
      'legacy-child',
      bName,
      bName,
      ph: '',
      amount: 17.25,
      extra: const {'recordId': 'shared-id'},
    );
    final childBefore = db.queryFirst('SELECT * FROM records WHERE id = ?', [
      'legacy-child',
    ]);
    final moneyBefore = {
      for (final r in repos.records.getAll()) '${r['id']}': r['amount'],
    };

    final result = editPatientCascadeDetailed(
      repos,
      origName: aName,
      newName: 'مالك دين مصحح',
      sourcePatientId: a,
      clinic: 'A',
    );

    expect(result.blocked, false);
    expect(result.rows, 1, reason: 'ينقل دين A فقط');
    expect(
      db.queryFirst('SELECT * FROM records WHERE id = ?', ['legacy-child']),
      childBefore,
    );
    expect(repos.records.getById('legacy-child')?['patient_id'], bName);
    expect({
      for (final r in repos.records.getAll()) '${r['id']}': r['amount'],
    }, moneyBefore);
    expect(repos.debts.getById('shared-id')?['total'], 80);
    expect(repos.debts.getById('shared-id')?['paid'], 20);
    expect(repos.debts.getById('shared-id')?['remaining'], 60);
  });

  test(
    'recordId الصحيح ينقل الطفل مع مالك سجل records لا صاحب debt بنفس ID',
    () {
      const aName = 'مالك سجل صحيح';
      const bName = 'مالك دين بنفس المعرف';
      final a = addPatient(aName);
      final b = addPatient(bName, ph: '0920000002', fileCode: '151CD');
      repos.debts.upsertLocal({
        'id': 'shared-positive',
        'patient_id': b,
        'patient_name': bName,
        'name': bName,
        'phone': '0920000002',
        'clinic': 'A',
        'date': '2026-09-01',
        'total': 90,
        'paid': 30,
        'remaining': 60,
      });
      addRecord('shared-positive', a, aName);
      addRecord(
        'legacy-positive',
        aName,
        aName,
        ph: '',
        amount: 17.25,
        extra: const {'recordId': 'shared-positive'},
      );

      final result = editPatientCascadeDetailed(
        repos,
        origName: aName,
        newName: 'مالك سجل مصحح',
        sourcePatientId: a,
        clinic: 'A',
      );

      expect(result.blocked, false);
      expect(result.rows, 2);
      expect(
        repos.records.getById('legacy-positive')?['patient_id'],
        result.destinationPatientId,
      );
      expect(repos.debts.getById('shared-positive')?['patient_id'], b);
      expect(repos.debts.getById('shared-positive')?['total'], 90);
    },
  );

  test('تعارض مالكي رابطين يمنع نقل الطفل ولا يخمّن', () {
    const aName = 'مالك سجل أول';
    const bName = 'مالك دين ثان';
    final a = addPatient(aName);
    final b = addPatient(bName, ph: '0920000002', fileCode: '151CD');
    addRecord('parent-record', a, aName);
    repos.debts.upsertLocal({
      'id': 'parent-debt',
      'patient_id': b,
      'patient_name': bName,
      'name': bName,
      'phone': '0920000002',
      'clinic': 'A',
      'date': '2026-09-01',
      'total': 80,
      'paid': 20,
      'remaining': 60,
    });
    addRecord(
      'conflicted-child',
      aName,
      aName,
      ph: '',
      extra: const {'recordId': 'parent-record', 'debtId': 'parent-debt'},
    );
    final before = db.queryFirst('SELECT * FROM records WHERE id = ?', [
      'conflicted-child',
    ]);

    final result = editPatientCascadeDetailed(
      repos,
      origName: aName,
      newName: 'مالك سجل أول مصحح',
      sourcePatientId: a,
      clinic: 'A',
    );

    expect(result.blocked, false);
    expect(result.rows, 1, reason: 'ينقل الأب الصحيح فقط');
    expect(
      db.queryFirst('SELECT * FROM records WHERE id = ?', ['conflicted-child']),
      before,
    );
  });

  test('وجهة يملكها حساب آخر تمنع ON CONFLICT من إعادة تملّك الصف', () {
    final source = addPatient('مصدر الحساب الحالي');
    addRecord('owner-source-record', source, 'مصدر الحساب الحالي');
    final foreignId = patientKeyFor(
      name: 'وجهة حساب آخر',
      phone: '0920000002',
    )!;
    repos.patients.upsertLocal({
      'id': foreignId,
      'patient_id': foreignId,
      'owner_uid': 'foreign-owner',
      'name': 'وجهة حساب آخر',
      'phone': '0920000002',
      'file_code': '151CD',
    });
    db.setOwnerUid('current-owner');
    final before = identityDump();

    final result = editPatientCascadeDetailed(
      repos,
      origName: 'مصدر الحساب الحالي',
      newName: 'وجهة حساب آخر',
      phone: '0920000002',
      sourcePatientId: source,
    );

    expect(result.blocked, true);
    expect(result.message, contains('حساب آخر'));
    expect(identityDump(), before);
    final foreign = db.queryFirst(
      'SELECT owner_uid, file_code FROM patients WHERE id = ?',
      [foreignId],
    );
    expect(foreign?['owner_uid'], 'foreign-owner');
    expect(foreign?['file_code'], '151CD');
  });

  test('وجهة محذوفة تمنع إعادة التسمية وتبقي كل الصفوف كما هي', () {
    final source = addPatient('مصدر حي');
    addRecord('source-record', source, 'مصدر حي');
    final tombId = addPatient(
      'وجهة محذوفة',
      ph: '0920000002',
      fileCode: '151CD',
    );
    repos.patients.delete(tombId);
    expect(repos.patients.getById(tombId), isNull);
    expect(repos.patients.getByIdIncludingDeleted(tombId)?['_deleted'], 1);
    final before = identityDump();

    final result = editPatientCascadeDetailed(
      repos,
      origName: 'مصدر حي',
      newName: 'وجهة محذوفة',
      phone: '0920000002',
      sourcePatientId: source,
    );

    expect(result.blocked, true);
    expect(result.rows, 0);
    expect(result.message, contains('محذوف'));
    expect(identityDump(), before, reason: 'الرفض يجب ألا يكتب أي صف');
    final tomb = db.queryFirst(
      'SELECT _deleted, file_code FROM patients WHERE id = ?',
      [tombId],
    );
    expect(tomb?['_deleted'], 1);
    expect(tomb?['file_code'], '151CD');
  });
}
