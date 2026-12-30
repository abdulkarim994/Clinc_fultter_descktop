// حراس الحفظ: SQLite حقيقي، ونفس تركيب النموذج في شاهدي م399 وم341.
import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/error_log.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate, jsTruthy;
import 'package:dental_clinic_flutter/data/db/local_db.dart' hide Row;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/patients/archive_store.dart';
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart';
import 'package:dental_clinic_flutter/features/records/record_saver.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'perf/m222_counting_db.dart';
import 'staff_test_session.dart' show staffAdminSession;

typedef Json = Map<String, Object?>;

class _ProbeDb extends CountingDb {
  _ProbeDb(this.inner) : super(inner);
  final LocalDb inner;
  final watch = Stopwatch();
  int? preflightUs;
  int? commitUs;
  int transactions = 0;
  int candidateReads = 0;
  bool failPreference = false;
  bool failCode = false;
  bool failCodeLookup = false;
  int preferenceFaults = 0;
  int codeFaults = 0;
  int depth = 0;
  @override
  List<Json> query(String sql, [List<Object?> params = const []]) {
    if (sql.startsWith('SELECT file_code FROM patients')) candidateReads++;
    return super.query(sql, params);
  }

  @override
  void execute(String sql, [List<Object?> params = const []]) {
    if (failPreference && params.contains('dc.lastTreatment')) {
      preferenceFaults++;
      throw StateError('preference fault');
    }
    super.execute(sql, params);
  }

  @override
  void upsertRecord(String table, Json row, List<String> columns) {
    if (failCode &&
        table == 'patients' &&
        '${row['file_code'] ?? ''}'.isNotEmpty) {
      codeFaults++;
      throw StateError('code assignment fault');
    }
    super.upsertRecord(table, row, columns);
  }

  @override
  Json? getById(String table, String id) {
    if (failCodeLookup && commitUs != null && table == 'patients') {
      failCodeLookup = false;
      codeFaults++;
      throw ArgumentError('postcommit identity lookup fault');
    }
    return super.getById(table, id);
  }

  @override
  T transaction<T>(T Function() body) {
    if (depth == 0 && watch.isRunning) {
      preflightUs ??= watch.elapsedMicroseconds;
    }
    transactions++;
    depth++;
    try {
      final result = super.transaction(body);
      if (depth == 1 && watch.isRunning) commitUs ??= watch.elapsedMicroseconds;
      return result;
    } finally {
      depth--;
    }
  }

  void start() {
    reset();
    candidateReads = transactions = 0;
    preflightUs = commitUs = null;
    watch
      ..reset()
      ..start();
  }
}

class _ColdTransport implements SyncTransport, ColdPatientReadTransport {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _ColdEngine implements SyncEngine {
  int requests = 0;
  final response = Completer<List<Json>>();
  @override
  Future<List<Json>> searchColdPatientsNow(String query) {
    requests++;
    return response.future;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _BlockedServer extends FakeSyncServer {
  final entered = Completer<void>();
  final release = Completer<void>();
  int pushes = 0;
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    pushes++;
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return super.applyChanges(ops);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const name = 'محمد الخالد';
  const phone = '0919292254';
  const patientId = 'exact-registry-id';
  const cfg = <String, Object?>{
    'clinics': ['ع1'],
    'services': ['حشو'],
    'payments': ['كاش'],
    'servicePrices': {'حشو': 100},
    'doctorPct': 50,
    'analyses3': {'enabled': true, 'price': 25, 'repeatMonths': 0},
  };
  late Directory tmp;
  late LocalDb raw;
  late _ProbeDb db;
  late Repositories repos;
  late ProviderContainer container;
  late _ColdEngine engine;
  int saved = 0;
  int kicks = 0;
  bool failUi = false;
  bool closed = false;
  int? successRequestUs;

  SaveRecordInput input() => SaveRecordInput(
    name: name,
    phone: phone,
    selectedPatientId: patientId,
    date: getCurrentDate(),
    amount: 100,
    clinic: 'ع1',
    service: 'حشو',
    payment: 'كاش',
    isDebt: true,
    firstPay: 20,
  );

  setUp(() {
    syncFlags.resetForTest();
    syncFlags.phoneIdentity = true;
    syncFlags.fastFirstSync = true;
    syncFlags.coldNameSearch = true;
    syncFlags.tailBoot = true;
    syncFlags.historyOnOpen = true;
    saved = kicks = 0;
    failUi = closed = false;
    successRequestUs = null;
    tmp = Directory(Directory.systemTemp.path).createTempSync('phase2_save_');
    raw = LocalDb.open('${tmp.path}/clinic.db');
    db = _ProbeDb(raw);
    repos = Repositories(db);
    repos.patients.upsert({
      'id': patientId,
      'name': name,
      'phone': phone,
      'file_code': '133AB',
    });
    repos.records.upsert({
      'id': 'old',
      'name': name,
      'patient_name': name,
      'patient_id': patientId,
      'phone': phone,
      'date': getCurrentDate(),
      'clinic': 'ع1',
      'service': 'حشو',
      'amount': 70,
      'payment': 'كاش',
    });
    engine = _ColdEngine();
    // لا محرك تلقائياً في الحاوية: الركلات معدودة وليست دورات شبكة.
    raw.setSyncKicker(() => kicks++);
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
        reposProvider.overrideWithValue(repos),
        localDbProvider.overrideWithValue(db),
        appConfigProvider.overrideWithValue(cfg),
        writableClinicsProvider.overrideWithValue(['ع1']),
        scopedDayReadsProvider.overrideWithValue(false),
        transportProvider.overrideWithValue(_ColdTransport()),
        syncEngineProvider.overrideWithValue(engine),
        moneyTablesProvider.overrideWith(
          (ref) => (
            records: repos.records.getAll(),
            prosthetics: repos.prosthetics.getAll(),
            debts: repos.debts.getAll(),
          ),
        ),
      ],
    );
  });
  tearDown(() {
    container.dispose();
    if (!closed) raw.close();
    tmp.deleteSync(recursive: true);
    debugForceDesktopUi = null;
    syncFlags.resetForTest();
  });

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> mount(
    WidgetTester t, {
    bool desktop = false,
    bool edit = false,
    bool callback = true,
  }) async {
    debugForceDesktopUi = desktop;
    t.view.physicalSize = desktop
        ? const Size(1600, 1100)
        : const Size(440, 1900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AddRecordScreen(
                compact: true,
                horizontal: desktop,
                editEntry: edit ? repos.records.getById('old') : null,
                onSaved: callback
                    ? () {
                        saved++;
                        if (db.watch.isRunning) {
                          successRequestUs = db.watch.elapsedMicroseconds;
                        }
                        if (failUi) throw StateError('UI follow-up fault');
                      }
                    : null,
              ),
            ),
          ),
        ),
      ),
    );
    await settle(t);
    expect(t.takeException(), isNull);
  }

  Future<void> fill(
    WidgetTester t, {
    bool selected = true,
    bool local = false,
  }) async {
    await t.enterText(
      find.byKey(const Key('rec-name')),
      selected ? 'محمد' : (local ? name : 'اسم جديد'),
    );
    await settle(t);
    if (selected) {
      await t.tap(find.byKey(const Key('entry-patient-search')));
      await settle(t);
      await t.pump();
      await t.tap(find.byKey(const Key('entry-hit-$patientId')));
      await settle(t);
    } else if (local) {
      await t.enterText(find.byKey(const Key('rec-phone')), phone);
    }
    await t.enterText(find.byKey(const Key('rec-amount')), '100');
  }

  VoidCallback submit(WidgetTester t, [String key = 'rec-save']) =>
      t.widget<ButtonStyleButton>(find.byKey(Key(key))).onPressed!;
  Future<void> disposeWidget(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 7));
  }

  void evidence(String label, int frameUs) {
    stdout.writeln(
      'TASK4 $label submit_us=0 preflight_us=${db.preflightUs} commit_us=${db.commitUs} '
      'success_request_us=$successRequestUs sampled_success_frame_us=$frameUs queries=${db.queries} rows=${db.rowsRead} '
      'writes=${db.writes} transactions=${db.transactions} candidates=${db.candidateReads} '
      'callbacks=$saved kicks=$kicks cold_requests=${engine.requests}',
    );
  }

  void rejectArchiveWrites() {
    PatientArchiveStore(repos.settings).archive(name, 'ع1', phone);
    db.execute(
      "CREATE TRIGGER fail_archive BEFORE UPDATE ON settings "
      "WHEN OLD.id LIKE 'patient.archived:%' BEGIN SELECT RAISE(ABORT, 'archive fault'); END",
    );
  }

  test('read-only transaction state tracks nested success and rollback', () {
    expect((raw as dynamic).isInTransaction, false);
    raw.transaction(() {
      expect((raw as dynamic).isInTransaction, true);
      expect(
        () => raw.transaction(() => throw StateError('nested')),
        throwsStateError,
      );
      expect((raw as dynamic).isInTransaction, true);
    });
    expect((raw as dynamic).isInTransaction, false);
  });

  test('standalone archive fault returns committed warning and logs error', () {
    rejectArchiveWrites();
    final before = errorsThisRun;
    final dynamic result = saveNewRecord(repos, cfg, input());
    expect(result.followUpWarning, isNotEmpty);
    expect(errorsThisRun, before + 1);
    expect(repos.records.getById(result.entryId as String), isNotNull);
    expect(repos.debts.getAll(), hasLength(1));
  });

  test('outer archive fault propagates and rolls back replacement', () {
    rejectArchiveWrites();
    final before = repos.records.getAll();
    expect(
      () => db.transaction(() {
        saveNewRecord(repos, cfg, input());
        db.softDelete('records', 'old');
      }),
      throwsA(predicate((e) => e.toString().contains('archive fault'))),
    );
    expect(repos.records.getAll(), before);
    expect(repos.debts.getAll(), isEmpty);
  });

  for (final changed in [false, true]) {
    testWidgets('resume only an unchanged visit draft, changed=$changed', (
      t,
    ) async {
      final memory = LocalDb.open(':memory:');
      final session = Repositories(memory);
      session.patients.upsert({
        'id': patientId,
        'name': name,
        'phone': phone,
        'file_code': '133AB',
      });
      session.records.upsert({
        'id': 'old',
        'name': name,
        'patient_name': name,
        'patient_id': patientId,
        'phone': phone,
        'date': getCurrentDate(),
        'clinic': 'ع1',
        'service': 'حشو',
        'amount': 70,
        'payment': 'كاش',
      });
      container.dispose();
      container = ProviderContainer(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
          reposProvider.overrideWithValue(session),
          localDbProvider.overrideWithValue(memory),
          writableClinicsProvider.overrideWithValue(['ع1']),
          appConfigProvider.overrideWithValue(cfg),
        ],
      );
      repos = session;
      await mount(t, edit: true);
      await t.enterText(find.byKey(const Key('rec-amount')), '125');
      await settle(t);
      await disposeWidget(t);
      if (changed) {
        final old = session.records.getById('old')!;
        session.records.upsertLocal({...old, 'amount': 75}, base: old);
      }
      await mount(t, edit: true);
      expect(find.text('مسودة تعديل الزيارة'), findsOneWidget);
      if (changed) {
        expect(find.text('استكمال المسودة'), findsNothing);
        await t.tap(find.text('الاحتفاظ بالمسودة'));
        await settle(t);
        expect(session.records.getById('old')!['amount'], 75);
        expect(find.text('125'), findsNothing);
      } else {
        await t.tap(find.text('استكمال المسودة'));
        await settle(t);
        expect(find.text('125'), findsOneWidget);
        submit(t)();
        await settle(t);
        expect(saved, 1);
        expect(session.records.getAll().single['amount'], 125);
        expect(
          memory.query(
            "SELECT key FROM sync_meta WHERE key LIKE 'local.visit.edit.%'",
          ),
          isEmpty,
        );
      }
      await disposeWidget(t);
      memory.close();
    });
  }

  testWidgets('an edit cannot replace a newer visit after the day dialog', (
    t,
  ) async {
    repos.settings.set('dayclose:${getCurrentDate()}', {'closedAt': 1});
    await mount(t, edit: true);
    submit(t)();
    await settle(t);
    expect(find.byKey(const Key('closed-day-continue')), findsOneWidget);
    final original = repos.records.getById('old')!;
    repos.records.upsertLocal({...original, 'amount': 95}, base: original);
    await t.tap(find.byKey(const Key('closed-day-continue')));
    await settle(t);
    expect(saved, 0);
    expect(repos.records.getAll().single['amount'], 95);
    expect(find.textContaining('تغيّرت الزيارة'), findsOneWidget);
    await disposeWidget(t);
  });

  testWidgets(
    'replacing a visit retains one receipt and its collection details',
    (t) async {
      repos.records.upsertLocal({
        'id': 'receipt',
        'isAnalysis': 1,
        'analysisOf': 'old',
        'patient_id': patientId,
        'clinic': 'ع1',
        'date': getCurrentDate(),
        'name': name,
        'amount': 81.45,
        'payment': 'تحويل',
        'incomeDate': '2025-03-09',
        'analysisName': 'التحاليل الثلاثية',
      });
      await mount(t, edit: true);
      await t.enterText(find.byKey(const Key('rec-amount')), '110');
      submit(t)();
      await settle(t);
      expect(saved, 1);
      final rows = repos.records.getAll();
      expect(rows, hasLength(2));
      final receipt = repos.records.getById('receipt')!;
      final visit = rows.singleWhere((r) => r['id'] != 'receipt');
      expect(visit['amount'], 110);
      expect(visit['id'], isNot('old'));
      expect(receipt['analysisOf'], visit['id']);
      expect(receipt['amount'], 81.45);
      expect(receipt['payment'], 'تحويل');
      expect(receipt['incomeDate'], '2025-03-09');
      await disposeWidget(t);
    },
  );

  for (final desktop in [false, true]) {
    testWidgets('double unchanged-date edit across await desktop=$desktop', (
      t,
    ) async {
      repos.settings.set('dayclose:${getCurrentDate()}', {'closedAt': 1});
      await mount(t, desktop: desktop, edit: true);
      // الدين والدفعة يمران عبر حقول النموذج الفعلية.
      await t.tap(find.byKey(Key(desktop ? 'rec-debt-toggle' : 'rec-debt')));
      await settle(t);
      await t.enterText(find.byKey(const Key('rec-firstpay')), '20');
      db.start();
      kicks = 0;
      final action = submit(t);
      action();
      await settle(t); // حوار اليوم المقفل: انتظار حقيقي قبل الحفظ.
      action(); // اختصار/استدعاء قديم لا يتجاوز الحارس بعد إعادة البناء.
      await settle(t);
      expect(find.byKey(const Key('closed-day-continue')), findsOneWidget);
      expect(
        t
            .widget<ButtonStyleButton>(find.byKey(const Key('rec-save')))
            .onPressed,
        isNull,
      );
      await t.tap(find.byKey(const Key('closed-day-continue')));
      await settle(t);
      evidence('edit desktop=$desktop', db.watch.elapsedMicroseconds);
      expect(saved, 1);
      final visits = repos.records.getAll();
      expect(visits.where((r) => !jsTruthy(r['isDebtPayment'])), hasLength(1));
      expect(visits.where((r) => jsTruthy(r['isDebtPayment'])), hasLength(1));
      expect(repos.debts.getAll().single['paidAmount'], 20);
      expect(repos.debts.getAll().single['remaining'], 50);
      expect(
        raw.queryFirst(
          "SELECT _deleted FROM records WHERE id='old'",
        )!['_deleted'],
        1,
      );
      expect(
        raw.query("SELECT * FROM audit_events WHERE action='record.replace'"),
        hasLength(1),
      );
      expect(engine.requests, 0);
      await disposeWidget(t);
    });
  }

  testWidgets('invalid new name never consults cold server; guard releases', (
    t,
  ) async {
    await mount(t);
    await t.enterText(find.byKey(const Key('rec-name')), 'اسم جديد');
    submit(t)();
    await settle(t);
    expect(engine.requests, 0);
    expect(saved, 0);
    expect(find.textContaining('أكبر من صفر'), findsOneWidget);
    expect(
      t.widget<ButtonStyleButton>(find.byKey(const Key('rec-save'))).onPressed,
      isNotNull,
    );
    await disposeWidget(t);
  });

  for (final local in [false, true]) {
    testWidgets('selected/local identity no cold request local=$local', (
      t,
    ) async {
      await mount(t);
      await fill(t, selected: !local, local: local);
      db.start();
      kicks = 0;
      submit(t)();
      await settle(t);
      evidence('add local=$local', db.watch.elapsedMicroseconds);
      expect(engine.requests, 0);
      expect(saved, 1);
      await disposeWidget(t);
    });
  }

  for (final mode in ['closing', 'more', 'standalone']) {
    testWidgets('$mode generates only needed next-entry candidate', (t) async {
      await mount(t, callback: mode != 'standalone');
      await fill(t);
      db.start();
      submit(t, mode == 'more' ? 'rec-save-more' : 'rec-save')();
      await settle(t);
      evidence('add $mode', db.watch.elapsedMicroseconds);
      expect(db.candidateReads, mode == 'closing' ? 0 : 1);
      if (mode != 'closing') {
        final field = t.widget<TextField>(find.byKey(const Key('rec-name')));
        expect(field.controller!.text, isEmpty);
        expect(field.focusNode!.hasFocus, true);
        expect(
          t
              .widget<TextField>(find.byKey(const Key('rec-file-code')))
              .controller!
              .text,
          isNotEmpty,
        );
      }
      expect(saved, mode == 'closing' ? 1 : 0);
      await disposeWidget(t);
    });
  }

  testWidgets('offline new identity commits locally without a cold request', (
    t,
  ) async {
    container.read(onlineProvider.notifier).state = false;
    await mount(t);
    await fill(t, selected: false);
    submit(t)();
    await settle(t);
    expect(engine.requests, 0);
    expect(saved, 1);
    expect(repos.records.getAll(), hasLength(2));
    await disposeWidget(t);
  });

  testWidgets(
    'new identity retains six-second precheck and disables both buttons',
    (t) async {
      await mount(t);
      await fill(t, selected: false);
      final action = submit(t);
      db.start();
      kicks = 0;
      action();
      await t.pump();
      expect(engine.requests, 1);
      expect(
        t
            .widget<ButtonStyleButton>(find.byKey(const Key('rec-save')))
            .onPressed,
        isNull,
      );
      expect(
        t
            .widget<ButtonStyleButton>(find.byKey(const Key('rec-save-more')))
            .onPressed,
        isNull,
      );
      action();
      await t.pump(const Duration(milliseconds: 5999));
      expect(saved, 0);
      expect(engine.requests, 1);
      await t.pump(const Duration(milliseconds: 1));
      await settle(t);
      evidence(
        'add new-name six-second virtual wait',
        db.watch.elapsedMicroseconds,
      );
      expect(saved, 1);
      expect(
        repos.patients
            .getAll()
            .where((r) => r['name'] == 'اسم جديد')
            .single['file_code'],
        isNotEmpty,
      );
      await disposeWidget(t);
    },
  );

  testWidgets(
    'changing identity during consultation cancels the pending save',
    (t) async {
      await mount(t);
      await fill(t, selected: false);
      submit(t)();
      await t.pump();
      expect(engine.requests, 1);
      await t.enterText(find.byKey(const Key('rec-name')), 'اسم مختلف');
      await t.pump(const Duration(seconds: 6));
      await settle(t);
      expect(saved, 0);
      expect(repos.records.getAll(), hasLength(1));
      expect(find.textContaining('تغيّرت بيانات الزيارة'), findsOneWidget);
      await disposeWidget(t);
    },
  );

  testWidgets(
    'cold consultation merges identity before current-save code allocation',
    (t) async {
      await mount(t);
      await fill(t, selected: false);
      submit(t)();
      await t.pump();
      expect(engine.requests, 1);
      expect(saved, 0);
      // المحرك الحقيقي يدمج الصف قبل إكمال بحث الاسم؛ نحاكي الحد نفسه هنا.
      repos.patients.upsert({
        'id': 'server-registry-id',
        'name': 'اسم جديد',
        'phone': '',
        'file_code': '999ZZ',
      });
      // الوعد أُنشئ في setUp خارج ساعة الودجت الوهمية؛ نحرره في نطاقه.
      await t.runAsync(() async {
        engine.response.complete([]);
        await engine.response.future;
      });
      await settle(t);
      expect(saved, 1);
      final added = repos.records
          .getAll()
          .where((r) => r['id'] != 'old')
          .single;
      expect(added['patient_id'], 'server-registry-id');
      expect(repos.patients.getAll(), hasLength(2));
      expect(
        repos.patients.getById('server-registry-id')!['file_code'],
        '999ZZ',
      );
      await disposeWidget(t);
    },
  );

  testWidgets('cancelling precommit dialog releases guard for next attempt', (
    t,
  ) async {
    repos.settings.set('dayclose:${getCurrentDate()}', {'closedAt': 1});
    await mount(t, edit: true);
    submit(t)();
    await settle(t);
    await t.tap(find.text('تراجع'));
    await settle(t);
    expect(saved, 0);
    expect(
      t.widget<ButtonStyleButton>(find.byKey(const Key('rec-save'))).onPressed,
      isNotNull,
    );
    submit(t)();
    await settle(t);
    await t.tap(find.byKey(const Key('closed-day-continue')));
    await settle(t);
    expect(saved, 1);
    await disposeWidget(t);
  });

  for (final analysis in [false, true]) {
    testWidgets('independent add timing analysis=$analysis', (t) async {
      if (Platform.environment['LARGE_VISIT_SAVE'] == '1') {
        db.execute("""
          WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<5000)
          INSERT INTO patients(id,name) SELECT i, 'أحمد علي ' || i FROM n
        """);
        db.execute("""
          WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<20000)
          INSERT INTO records(id,patient_name,date,clinic,data)
          SELECT i,'أحمد علي ' || i,'2020-01-01','ع1',
            json_object('id',i,'name','أحمد علي ' || i) FROM n
        """);
      }
      await mount(t);
      await fill(t);
      if (analysis) {
        await t.tap(find.byKey(const Key('rec-analysis-toggle')));
        await settle(t);
      }
      db.start();
      kicks = 0;
      submit(t)();
      await settle(t);
      evidence('add selected analysis=$analysis', db.watch.elapsedMicroseconds);
      expect(
        db.rowsRead,
        lessThan(100),
        reason: 'Save must not read historical rows',
      );
      expect(saved, 1);
      expect(
        repos.records.getAll().where((r) => jsTruthy(r['isAnalysis'])),
        hasLength(analysis ? 1 : 0),
      );
      await disposeWidget(t);
    });
  }

  testWidgets('independent unchanged-date edit timing no dialog', (t) async {
    await mount(t, edit: true);
    db.start();
    kicks = 0;
    final action = submit(t);
    action();
    action(); // Future<bool> للحارس يفصل الاستدعاء عن الالتزام.
    await settle(t);
    evidence('edit no-dialog', db.watch.elapsedMicroseconds);
    expect(saved, 1);
    expect(repos.records.getAll(), hasLength(1));
    expect(repos.records.getAll().single['id'], isNot('old'));
    await disposeWidget(t);
  });

  for (final edit in [false, true]) {
    testWidgets('transaction failure no success edit=$edit', (t) async {
      db.execute(
        "CREATE TRIGGER fail_visit BEFORE INSERT ON records BEGIN SELECT RAISE(ABORT, 'visit fault'); END",
      );
      await mount(t, edit: edit);
      if (!edit) await fill(t);
      submit(t)();
      await settle(t);
      expect(saved, 0);
      expect(repos.records.getAll().single['id'], 'old');
      expect(find.textContaining('لم تُسجَّل الزيارة'), findsOneWidget);
      expect(find.text('تم حفظ السجل'), findsNothing);
      await disposeWidget(t);
    });
  }

  for (final fault in ['archive', 'code', 'code-throw', 'preference', 'UI']) {
    testWidgets('committed $fault fault never claims not saved', (t) async {
      if (fault == 'archive') rejectArchiveWrites();
      if (fault == 'code') {
        repos.patients.upsert({
          'id': patientId,
          'name': name,
          'phone': phone,
          'file_code': '',
        });
      }
      await mount(t);
      await fill(t);
      db.failCode = fault == 'code';
      db.failCodeLookup = fault == 'code-throw';
      db.failPreference = fault == 'preference';
      failUi = fault == 'UI';
      db.start();
      submit(t)();
      await settle(t);
      expect(repos.records.getAll(), hasLength(2));
      expect(find.textContaining('لم تُسجَّل الزيارة'), findsNothing);
      if (fault == 'code') {
        expect(find.textContaining('حُفظت الزيارة'), findsOneWidget);
        expect(repos.patients.getById(patientId)!['file_code'], isEmpty);
      } else if (fault != 'preference') {
        expect(find.textContaining('تم الحفظ'), findsOneWidget);
      }
      expect(saved, 1);
      expect(db.preferenceFaults, fault == 'preference' ? 1 : 0);
      expect(db.codeFaults, fault.startsWith('code') ? 1 : 0);
      db.failCodeLookup = false;
      await disposeWidget(t);
    });
  }

  testWidgets(
    'outer replacement archive failure keeps original without success',
    (t) async {
      rejectArchiveWrites();
      await mount(t, edit: true);
      submit(t)();
      await settle(t);
      expect(saved, 0);
      expect(repos.records.getAll().single['id'], 'old');
      expect(repos.debts.getAll(), isEmpty);
      expect(find.textContaining('لم تُسجَّل الزيارة'), findsOneWidget);
      await disposeWidget(t);
    },
  );

  testWidgets('replacement deletion fault rolls back new entry and audit', (
    t,
  ) async {
    db.execute(
      "CREATE TRIGGER fail_delete BEFORE UPDATE ON records "
      "WHEN OLD.id='old' AND NEW._deleted=1 BEGIN SELECT RAISE(ABORT, 'delete fault'); END",
    );
    await mount(t, edit: true);
    submit(t)();
    await settle(t);
    expect(saved, 0);
    expect(repos.records.getAll().single['id'], 'old');
    expect(raw.query('SELECT * FROM audit_events'), isEmpty);
    expect(find.textContaining('لم تُسجَّل الزيارة'), findsOneWidget);
    await disposeWidget(t);
  });

  test(
    'durable debt/payment/audit/dirty survive reopen with blocked ordinary sync',
    () async {
      // المحرك الحقيقي في دورة دفع محجوبة، لا عدّ الركلات بوصفها دورات.
      syncFlags.fastFirstSync = false;
      final server = _BlockedServer();
      repos.records.upsertLocal({...repos.records.getById('old')!});
      final context = SyncContext(db: db, repos: repos, transport: server);
      final ordinary = SyncEngine(context);
      var completed = false;
      final cycle = ordinary.syncNow().then((_) => completed = true);
      await server.entered.future;
      raw.setSyncKicker(() {
        kicks++;
        ordinary.kickSync();
      });
      db.start();
      final result = saveNewRecord(repos, cfg, input());
      expect(completed, false);
      expect(server.pushes, 1);
      context.invalidate();
      final stopped = ordinary.stopEngine();
      raw.close();
      closed = true;
      final reopened = LocalDb.open('${tmp.path}/clinic.db');
      addTearDown(reopened.close);
      final durable = Repositories(reopened);
      expect(durable.records.getById(result.entryId)!['amount'], 100);
      expect(durable.debts.getById(result.debtId!)!['remaining'], 80);
      expect(
        durable.records
            .getAll()
            .where((r) => jsTruthy(r['isDebtPayment']))
            .single['amount'],
        20,
      );
      expect(
        reopened.query(
          "SELECT * FROM audit_events WHERE action='record.add' AND pushed=0",
        ),
        hasLength(1),
      );
      for (final table in ['records', 'debts', 'patients']) {
        expect(
          reopened.query('SELECT * FROM $table WHERE _dirty=1'),
          isNotEmpty,
        );
      }
      expect(reopened.queryFirst('PRAGMA synchronous')!.values.single, 2);
      // لا يلمس الرد المتأخر القاعدة المغلقة؛ لا اعتماد لحفظنا على اكتماله.
      server.release.complete();
      await cycle;
      await stopped;
      expect(server.pushes, 1);
    },
  );
}
