// m399: real saver with strict fakes plus SQLite end-to-end code ownership tests.
import 'dart:convert';
import 'dart:io';
import 'package:sqlite3/sqlite3.dart' as sq;

import 'package:dental_clinic_flutter/core/file_code.dart';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart' show arNorm;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show patientsRevProvider;
import 'package:dental_clinic_flutter/features/patients/quick_visit_sheet.dart';
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

typedef JMap = Map<String, Object?>;

// Fail on unexpected calls: a missing fake must not look like a passing guard.
class _Rows {
  final rows = <String, JMap>{};
  int writes = 0;
  int calls = 0;
  dynamic call(Invocation i) {
    calls++;
    final args = i.positionalArguments;
    switch (i.memberName) {
      case #registryByNormName:
        return rows.values
            .where(
              (r) => arNorm('${r['name']}') == arNorm(args.first as String),
            )
            .map(JMap.from)
            .toList();
      case #getAll:
        return rows.values.map((r) => JMap.from(r)).toList();
      case #getById:
        final row = rows[args.first];
        return row == null ? null : JMap.from(row);
      // م470 — إغلاقُ روابط حارس السميّين (`twinIdentityIndex`) بالمعرّف.
      case #getByIds:
        final want = {for (final x in args.first as Iterable) '$x'};
        return [
          for (final r in rows.values)
            if (want.contains('${r['id']}')) JMap.from(r),
        ];
      case #getByPatient:
      case #getDebtsByPatient:
        return rows.values
            .where((r) => r['name'] == args.first)
            .map((r) => JMap.from(r))
            .toList();
      case #upsertLocal:
        final row = JMap.from(args.first as Map);
        rows['${row['id']}'] = {...?rows['${row['id']}'], ...row};
        writes++;
        return null;
      case #highestFileCodeSeq:
        return 200;
      case #fileCodeTaken:
        return rows.values.any((r) => r['file_code'] == args.first);
      case #setFileCodeManually:
        final id = args[0] as String;
        final code = args[1] as String;
        if (!rows.containsKey(id)) return SetFileCodeOutcome.noSuchPatient;
        if (rows.values.any((r) => r['id'] != id && r['file_code'] == code)) {
          return SetFileCodeOutcome.taken;
        }
        rows[id]!['file_code'] = code;
        writes++;
        return SetFileCodeOutcome.assigned;
      default:
        throw StateError('Unexpected repository call: ${i.memberName}');
    }
  }
}

class _Patients implements PatientsRepository {
  final store = _Rows();
  @override
  dynamic noSuchMethod(Invocation i) => store.call(i);
}

class _Records implements RecordsRepository {
  final store = _Rows();
  @override
  dynamic noSuchMethod(Invocation i) => store.call(i);
}

class _Debts implements DebtsRepository {
  final store = _Rows();
  @override
  dynamic noSuchMethod(Invocation i) => store.call(i);
}

class _Pros implements ProstheticsRepository {
  final store = _Rows();
  @override
  dynamic noSuchMethod(Invocation i) => store.call(i);
}

class _Settings implements SettingsRepository {
  final values = <String, Object?>{};
  int writes = 0;
  @override
  dynamic noSuchMethod(Invocation i) {
    switch (i.memberName) {
      case #get:
        return values[i.positionalArguments.first];
      case #set:
        values[i.positionalArguments[0] as String] = i.positionalArguments[1];
        writes++;
        return true;
      default:
        throw StateError('Unexpected settings call: ${i.memberName}');
    }
  }
}

class _Db implements LocalDb {
  final registry = LocalDb.open(':memory:');
  @override
  sq.Database get db => registry.db;
  @override
  String get deviceId => registry.deviceId;
  @override
  void Function(String table, Row? row)? guardMemberWrite;
  int _depth = 0;
  @override
  bool get isInTransaction => _depth > 0;
  late _Patients patients;
  int writes = 0;
  int transactions = 0;
  int _draftWrites = 0;
  int queries = 0;
  @override
  T transaction<T>(T Function() body) {
    final draftsBefore = _draftWrites;
    _depth++;
    try {
      return body();
    } finally {
      // A local draft flush is independent of any clinical transaction.
      if (_draftWrites == draftsBefore) transactions++;
      _depth--;
    }
  }

  @override
  String? getOwnerUid() => null;
  // م470 — قراءاتُ الشاشة المقصورة تبني شرطَ الحساب (لا حسابَ هنا).
  @override
  OwnerClause ownerClause([String prefix = 'AND']) =>
      (sql: '', params: const []);
  @override
  List<JMap> query(String sql, [List<Object?> params = const []]) {
    queries++;
    if (sql.contains('p4_rank_local')) {
      for (final row in patients.store.rows.values) {
        registry.execute(
          'INSERT OR REPLACE INTO patients(id,name,phone,file_code,clinic_id) VALUES(?,?,?,?,?)',
          [row['id'], row['name'], row['phone'], row['file_code'], 'ع1'],
        );
      }
      return registry.query(sql, params);
    }
    if (sql.contains('FROM patients')) {
      return patients.store.rows.values
          .where(
            (r) => params.isEmpty || arNorm('${r['name']}') == params.first,
          )
          .map((r) => JMap.from(r))
          .toList();
    }
    return [];
  }

  @override
  JMap? queryFirst(String sql, [List<Object?> params = const []]) =>
      sql.contains('sync_meta') ? registry.queryFirst(sql, params) : null;
  @override
  void execute(String sql, [List<Object?> params = const []]) {
    if (sql.contains('audit_events')) {
      registry.execute(sql, params);
      return;
    }
    if (sql.contains('sync_meta') &&
        params.first.toString().startsWith('local.visit.')) {
      registry.execute(sql, params);
      _draftWrites++;
      return;
    }
    writes++;
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Repos implements Repositories {
  _Repos() {
    db.patients = patients;
  }
  @override
  final _Db db = _Db();
  @override
  final _Patients patients = _Patients();
  @override
  final _Records records = _Records();
  @override
  final _Debts debts = _Debts();
  @override
  final _Pros prosthetics = _Pros();
  @override
  final _Settings settings = _Settings();
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);

  String snapshot() => jsonEncode([
    patients.store.rows,
    records.store.rows,
    debts.store.rows,
    prosthetics.store.rows,
    settings.values,
    patients.store.writes,
    records.store.writes,
    debts.store.writes,
    prosthetics.store.writes,
    settings.writes,
    db.writes,
    db.transactions,
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const name = 'محمد الخالد';
  const phone = '0919292254';
  const id = 'legacy-registry-exact-id';
  const code = '133AB';
  late _Repos repos;
  late ProviderContainer container;
  int saved = 0;
  const cfg = <String, Object?>{
    'clinics': ['ع1'],
    'services': ['حشو'],
    'payments': ['كاش'],
    'servicePrices': {'حشو': 100},
  };

  setUp(() {
    syncFlags.resetForTest();
    syncFlags.phoneIdentity = true;
    saved = 0;
    repos = _Repos();
    final dbDir = Directory.systemTemp.createTempSync('m399-picker');
    addTearDown(() => dbDir.deleteSync(recursive: true));
    repos.patients.store.rows[id] = {
      'id': id,
      'name': name,
      'phone': phone,
      'file_code': code,
    };
    repos.records.store.rows['old'] = {
      'id': 'old',
      'patient_id': id,
      'name': name,
      'patient_name': name,
      'phone': phone,
      'clinic': 'ع1',
      'date': getCurrentDate(),
      'service': 'حشو',
      'amount': 70,
      'payment': 'كاش',
    };
    container = ProviderContainer(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(dbDir.path),
        reposProvider.overrideWithValue(repos),
        localDbProvider.overrideWithValue(repos.db),
        appConfigProvider.overrideWithValue(cfg),
        writableClinicsProvider.overrideWithValue(['ع1']),
        scopedDayReadsProvider.overrideWithValue(false),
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
    repos.db.registry.close();
    debugForceDesktopUi = null;
    syncFlags.resetForTest();
  });

  Future<void> settle(WidgetTester t) async {
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
  }

  Future<void> mount(
    WidgetTester t, {
    bool quick = false,
    String patientId = '',
    bool desktop = false,
    JMap? editEntry,
  }) async {
    debugForceDesktopUi = desktop;
    t.view.physicalSize = desktop
        ? const Size(1500, 1100)
        : const Size(440, 1900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: (context, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: Scaffold(
            body: quick
                ? Builder(
                    builder: (context) => TextButton(
                      key: const Key('open-quick'),
                      onPressed: () => showQuickVisitSheet(
                        context,
                        name: name,
                        patientId: patientId,
                        clinic: 'ع1',
                        phone: phone,
                        onFullOptions: () {},
                      ),
                      child: const Text('افتح'),
                    ),
                  )
                : SingleChildScrollView(
                    child: AddRecordScreen(
                      compact: true,
                      horizontal: desktop,
                      initialPatient: patientId.isEmpty
                          ? null
                          : {
                              'name': name,
                              'phone': phone,
                              'clinic': 'ع1',
                              'patient_id': patientId,
                            },
                      editEntry: editEntry,
                      onSaved: () => saved++,
                    ),
                  ),
          ),
        ),
      ),
    );
    await settle(t);
    if (quick) {
      await t.tap(find.byKey(const Key('open-quick')));
      await settle(t);
      await t.tap(find.byKey(const Key('qv-service')));
      await settle(t);
      await t.tap(find.text('حشو').last);
      await settle(t);
    }
    expect(t.takeException(), isNull);
  }

  Future<void> tap(WidgetTester t, String key) async {
    final f = find.byKey(Key(key));
    expect(f, findsOneWidget);
    await t.ensureVisible(f);
    await t.tap(f);
    await settle(t);
  }

  String text(WidgetTester t, String key) =>
      t.widget<TextField>(find.byKey(Key(key))).controller!.text;
  Future<void> select(WidgetTester t) async {
    await t.enterText(find.byKey(const Key('rec-name')), 'محمد');
    await settle(t);
    await tap(t, 'entry-patient-search');
    await t.tap(find.byKey(const Key('entry-hit-legacy-registry-exact-id')));
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox.shrink());
    await t.pump(const Duration(seconds: 5));
  }

  for (final desktop in [false, true]) {
    testWidgets(
      'typing a name and phone performs no patient or history reads (desktop=$desktop)',
      (t) async {
        await mount(t, desktop: desktop);
        int reads() =>
            repos.db.queries +
            repos.patients.store.calls +
            repos.records.store.calls +
            repos.prosthetics.store.calls +
            repos.debts.store.calls;
        final before = reads();
        for (final entry in {
          'rec-name': 'نور الهدى',
          'rec-phone': '0912345678',
        }.entries) {
          for (var i = 1; i <= entry.value.length; i++) {
            await t.enterText(
              find.byKey(Key(entry.key)),
              entry.value.substring(0, i),
            );
            await t.pump(const Duration(milliseconds: 50));
          }
        }
        await t.pump(const Duration(milliseconds: 600));
        expect(reads() - before, 0);
        expect(text(t, 'rec-name'), 'نور الهدى');
        expect(text(t, 'rec-phone'), '0912345678');
        await close(t);
      },
    );

    testWidgets(
      'add ${desktop ? 'desktop horizontal' : 'phone'} blocks differing code before any write',
      (t) async {
        await mount(t, desktop: desktop);
        await select(t);
        expect(text(t, 'rec-file-code'), code);
        await t.enterText(find.byKey(const Key('rec-amount')), '120');
        await t.enterText(find.byKey(const Key('rec-file-code')), '199ZZ');
        final before = repos.snapshot();
        final rev = container.read(patientsRevProvider);
        await tap(t, 'rec-save');
        expect(
          repos.snapshot(),
          before,
          reason: 'No visit/debt/patient/code writes',
        );
        expect(saved, 0);
        expect(container.read(patientsRevProvider), rev);
        expect(find.textContaining('لم تُحفظ الزيارة'), findsOneWidget);
        expect(text(t, 'rec-name'), name);
        expect(text(t, 'rec-file-code'), '199ZZ');
        expect(find.text('تم حفظ السجل'), findsNothing);
        await close(t);
      },
    );

    testWidgets(
      'quick ${desktop ? 'desktop' : 'phone'} blocks differing code and stays open',
      (t) async {
        await mount(t, quick: true, desktop: desktop);
        expect(text(t, 'qv-file-code'), code);
        await t.enterText(find.byKey(const Key('qv-file-code')), '199ZZ');
        final before = repos.snapshot();
        await tap(t, 'qv-save');
        expect(repos.snapshot(), before);
        expect(find.byKey(const Key('qv-save')), findsOneWidget);
        expect(find.textContaining('لم تُحفظ الزيارة'), findsOneWidget);
        expect(text(t, 'qv-file-code'), '199ZZ');
        expect(find.text('تمت إضافة الزيارة'), findsNothing);
        await close(t);
      },
    );
  }

  testWidgets(
    'explicit suggestion keeps exact registry id with phoneIdentity=true; repeated visits preserve code',
    (t) async {
      await mount(t);
      expect(syncFlags.phoneIdentity, isTrue);
      expect(patientKeyFor(name: name, phone: phone), isNot(id));
      for (var i = 0; i < 2; i++) {
        await select(t);
        expect(text(t, 'rec-phone'), phone);
        expect(text(t, 'rec-file-code'), code);
        await t.enterText(find.byKey(const Key('rec-amount')), '120');
        await tap(t, 'rec-save-more');
      }
      final visits = repos.records
          .getAll()
          .where((r) => r['id'] != 'old')
          .toList();
      expect(visits, hasLength(2));
      expect(
        visits.every((r) => r['patient_id'] == id && r['phone'] == phone),
        isTrue,
      );
      expect(repos.patients.getAll(), hasLength(1));
      expect(repos.patients.getById(id)?['file_code'], code);
      expect(t.takeException(), isNull);
      await close(t);
    },
  );

  testWidgets(
    'selection retains its exact id even if an ambiguous twin arrives later',
    (t) async {
      await mount(t);
      await select(t);
      repos.patients.store.rows['late-twin'] = {
        ...repos.patients.store.rows[id]!,
        'id': 'late-twin',
        'file_code': '155CD',
      };
      await t.enterText(find.byKey(const Key('rec-amount')), '120');
      await tap(t, 'rec-save');
      expect(
        saved,
        1,
        reason: 'Explicit id disambiguates; do not resolve by name again',
      );
      expect(repos.records.getAll().last['patient_id'], id);
      expect(repos.patients.getById('late-twin')?['file_code'], '155CD');
      await close(t);
    },
  );

  testWidgets(
    'code typed before selection is retained and rejected before writes',
    (t) async {
      await mount(t);
      await t.enterText(find.byKey(const Key('rec-file-code')), '199ZZ');
      await select(t);
      expect(text(t, 'rec-file-code'), '199ZZ');
      await t.enterText(find.byKey(const Key('rec-amount')), '120');
      final before = repos.snapshot();
      await tap(t, 'rec-save');
      expect(repos.snapshot(), before);
      expect(saved, 0);
      expect(find.textContaining('لم تُحفظ الزيارة'), findsOneWidget);
      await close(t);
    },
  );

  testWidgets(
    'typed existing identity refreshes stale auto candidate before save',
    (t) async {
      await mount(t);
      await t.enterText(find.byKey(const Key('rec-name')), name);
      await t.enterText(find.byKey(const Key('rec-phone')), phone);
      expect(
        text(t, 'rec-file-code'),
        isNot(code),
        reason: 'cheap lookup misses custom id',
      );
      await t.enterText(find.byKey(const Key('rec-amount')), '120');
      await tap(t, 'rec-save');
      expect(saved, 1);
      expect(repos.records.getAll().last['patient_id'], id);
      expect(repos.patients.getById(id)?['file_code'], code);
      await close(t);
    },
  );

  for (final desktop in [false, true]) {
    testWidgets('full options preserve the selected twin desktop=$desktop', (
      t,
    ) async {
      repos.patients.store.rows['other'] = {
        'id': 'other',
        'name': name,
        'phone': phone,
        'file_code': '222ZZ',
      };
      await mount(t, desktop: desktop, patientId: id);
      expect(text(t, 'rec-file-code'), code);
      await t.enterText(find.byKey(const Key('rec-amount')), '120');
      await tap(t, 'rec-save');
      expect(saved, 1);
      expect(repos.records.getAll().last['patient_id'], id);
      await close(t);
    });

    testWidgets(
      'quick keeps the selected twin and accepts only one tap desktop=$desktop',
      (t) async {
        repos.patients.store.rows['other'] = {
          'id': 'other',
          'name': name,
          'phone': phone,
          'file_code': '222ZZ',
        };
        await mount(t, quick: true, desktop: desktop, patientId: id);
        expect(text(t, 'qv-file-code'), code);
        final save = t
            .widget<FilledButton>(find.byKey(const Key('qv-save')))
            .onPressed!;
        save();
        save();
        await settle(t);
        expect(
          repos.records
              .getAll()
              .where((r) => r['id'] != 'old')
              .map((r) => r['patient_id']),
          [id],
        );
        expect(repos.patients.getById('other')?['file_code'], '222ZZ');
        await close(t);
      },
    );
  }

  testWidgets('quick refuses a save from the previous login', (t) async {
    await mount(t, quick: true, patientId: id);
    final save = t
        .widget<FilledButton>(find.byKey(const Key('qv-save')))
        .onPressed!;
    final before = repos.snapshot();
    container.read(accountEpochProvider.notifier).state++;
    save();
    await settle(t);
    expect(repos.snapshot(), before);
    await close(t);
  });

  testWidgets('quick refuses to fall back to the other file after deletion', (
    t,
  ) async {
    await mount(t, quick: true, patientId: id);
    repos.patients.store.rows.remove(id);
    repos.patients.store.rows['other'] = {
      'id': 'other',
      'name': name,
      'phone': phone,
      'file_code': code,
    };
    final before = repos.snapshot();
    await tap(t, 'qv-save');
    expect(repos.snapshot(), before);
    await close(t);
  });

  testWidgets(
    'quick captures exact original identity and saves existing code',
    (t) async {
      await mount(t, quick: true);
      await tap(t, 'qv-save');
      expect(repos.records.getAll().last['patient_id'], id);
      expect(repos.patients.getAll(), hasLength(1));
      expect(repos.patients.getById(id)?['file_code'], code);
      expect(find.byKey(const Key('qv-save')), findsNothing);
      await close(t);
    },
  );

  testWidgets(
    'quick retains displayed original code if registry changes while open',
    (t) async {
      await mount(t, quick: true);
      repos.patients.store.rows[id]!['file_code'] = '155CD';
      final before = repos.snapshot();
      await tap(t, 'qv-save');
      expect(repos.snapshot(), before);
      expect(text(t, 'qv-file-code'), code);
      expect(find.byKey(const Key('qv-save')), findsOneWidget);
      expect(find.textContaining('لم تُحفظ الزيارة'), findsOneWidget);
      await close(t);
    },
  );

  for (final key in ['rec-name', 'rec-phone']) {
    testWidgets('$key edit clears exact selection rather than reusing stale id', (
      t,
    ) async {
      await mount(t);
      await select(t);
      // A real text edit fires onChanged and releases selection. Re-entering
      // the identical value fires no event and MUST retain stale-id protection.
      // Use canonical-equivalent formatting rather than weakening that guard.
      final moved = {
        ...repos.patients.store.rows.remove(id)!,
        'id': 'moved-id',
      };
      repos.patients.store.rows['moved-id'] = moved;
      await t.enterText(
        find.byKey(Key(key)),
        key == 'rec-name' ? '$name ' : '+218 91 929 2254',
      );
      await t.enterText(find.byKey(const Key('rec-amount')), '120');
      await tap(t, 'rec-save');
      expect(saved, 1);
      expect(repos.records.getAll().last['patient_id'], 'moved-id');
      await close(t);
    });
  }

  for (final quick in [false, true]) {
    testWidgets(
      '${quick ? 'quick' : 'add suggestion'} refuses ambiguous same-name/phone registry',
      (t) async {
        repos.patients.store.rows['duplicate'] = {
          ...repos.patients.store.rows[id]!,
          'id': 'duplicate',
          'file_code': '155CD',
        };
        await mount(t, quick: quick);
        if (!quick) {
          // Typed identity without an explicit ID must not select a duplicate.
          await t.enterText(find.byKey(const Key('rec-name')), name);
          await t.enterText(find.byKey(const Key('rec-phone')), phone);
          await t.enterText(find.byKey(const Key('rec-amount')), '120');
        }
        final before = repos.snapshot();
        await tap(t, quick ? 'qv-save' : 'rec-save');
        expect(repos.snapshot(), before);
        expect(find.textContaining('أكثر من ملف'), findsOneWidget);
        expect(saved, 0);
        await close(t);
      },
    );
  }

  testWidgets(
    'edit hidden code retains original evidence and leaves old row when target code differs',
    (t) async {
      repos.patients.store.rows['other-id'] = {
        'id': 'other-id',
        'name': 'اسم آخر',
        'phone': phone,
        'file_code': '199ZZ',
      };
      await mount(t, editEntry: repos.records.getById('old'));
      expect(find.byKey(const Key('rec-file-code')), findsNothing);
      await t.enterText(find.byKey(const Key('rec-name')), 'اسم آخر');
      final before = repos.snapshot();
      await tap(t, 'rec-save');
      expect(
        repos.snapshot(),
        before,
        reason: 'No replacement and no delete cascade',
      );
      expect(repos.records.getById('old'), isNotNull);
      expect(saved, 0);
      expect(find.textContaining('لم تُحفظ الزيارة'), findsOneWidget);
      await close(t);
    },
  );
  testWidgets('unchanged phone text retains stale exact-id safeguard', (
    t,
  ) async {
    await mount(t);
    await select(t);
    repos.patients.store.rows['moved-id'] = {
      ...repos.patients.store.rows.remove(id)!,
      'id': 'moved-id',
    };
    await t.enterText(find.byKey(const Key('rec-phone')), phone);
    await t.enterText(find.byKey(const Key('rec-amount')), '120');
    final before = repos.snapshot();
    await tap(t, 'rec-save');
    expect(saved, 0);
    expect(repos.snapshot(), before);
    expect(find.textContaining('أعد اختيار المريض'), findsOneWidget);
    await close(t);
  });

  for (final typed in [false, true]) {
    testWidgets(
      'deliberate new phone refreshes auto code, preserves typed code (typed=$typed)',
      (t) async {
        await mount(t);
        await select(t);
        expect(text(t, 'rec-file-code'), code);
        if (typed) {
          await t.enterText(find.byKey(const Key('rec-file-code')), '199ZZ');
        }
        final original = repos.patients.getById(id);
        await t.enterText(find.byKey(const Key('rec-phone')), '0922222222');
        final candidate = text(t, 'rec-file-code');
        expect(
          candidate,
          isNot(code),
          reason: 'Do not carry selected patient code to new identity',
        );
        if (typed) expect(candidate, '199ZZ');
        await t.enterText(find.byKey(const Key('rec-amount')), '120');
        await tap(t, 'rec-save');
        expect(find.text('إنشاء مريض جديد'), findsOneWidget);
        await tap(t, 'twin-proceed');
        expect(saved, 1);
        final newId = patientKeyFor(name: name, phone: '0922222222')!;
        expect(repos.records.getAll().last['patient_id'], newId);
        expect(repos.patients.getById(newId)?['file_code'], candidate);
        expect(repos.patients.getById(id), original);
        await close(t);
      },
    );
  }

  for (final quick in [false, true]) {
    for (final legacyCode in ['', '999ZZ']) {
      testWidgets(
        'real repositories ${quick ? 'quick' : 'add selected'} uncoded custom S alone receives code beside legacy N ($legacyCode)',
        (t) async {
          final tmp = Directory.systemTemp.createTempSync('m399_ui_exact_');
          final db = LocalDb.open('${tmp.path}/clinic.db');
          final real = Repositories(db);
          addTearDown(() {
            db.close();
            tmp.deleteSync(recursive: true);
          });
          real.patients.upsert({
            'id': id,
            'name': name,
            'phone': phone,
            'file_code': '',
          });
          real.patients.upsert({
            'id': name,
            'name': name,
            'phone': '',
            'file_code': legacyCode,
          });
          real.records.upsert({
            'id': 'old',
            'patient_id': id,
            'name': name,
            'patient_name': name,
            'phone': phone,
            'clinic': 'ع1',
            'date': getCurrentDate(),
            'service': 'حشو',
            'amount': 70,
            'payment': 'كاش',
          });
          final beforeN = real.patients.getById(name);
          container.dispose();
          container = ProviderContainer(
            overrides: [
              staffAdminSession(),
              dbDirProvider.overrideWithValue(tmp.path),
              reposProvider.overrideWithValue(real),
              localDbProvider.overrideWithValue(db),
              appConfigProvider.overrideWithValue(cfg),
              writableClinicsProvider.overrideWithValue(['ع1']),
              scopedDayReadsProvider.overrideWithValue(false),
              moneyTablesProvider.overrideWith(
                (ref) => (
                  records: real.records.getAll(),
                  prosthetics: real.prosthetics.getAll(),
                  debts: real.debts.getAll(),
                ),
              ),
            ],
          );
          await mount(t, quick: quick);
          if (!quick) {
            await select(t);
            await t.enterText(find.byKey(const Key('rec-amount')), '120');
          }
          final candidate = text(t, quick ? 'qv-file-code' : 'rec-file-code');
          expect(normalizeFileCode(candidate), isNotNull);
          await tap(t, quick ? 'qv-save' : 'rec-save');
          if (quick) {
            expect(find.byKey(const Key('qv-save')), findsNothing);
          } else {
            expect(saved, 1);
          }
          final visits = real.records
              .getAll()
              .where((r) => r['id'] != 'old')
              .toList();
          expect(visits, hasLength(1));
          expect(visits.single['patient_id'], id);
          expect(real.patients.getById(id)?['file_code'], candidate);
          expect(
            real.patients.getById(name),
            beforeN,
            reason: 'No code or metadata write to unrelated N',
          );
          expect(real.patients.getAll(), hasLength(2));
          expect(t.takeException(), isNull);
          await close(t);
        },
      );
    }
  }
  testWidgets(
    'clearing selected phone requires explicit reselection before any write',
    (t) async {
      await mount(t);
      await select(t);
      await t.enterText(find.byKey(const Key('rec-phone')), '');
      await t.enterText(find.byKey(const Key('rec-amount')), '120');
      final before = repos.snapshot();
      await tap(t, 'rec-save');
      expect(saved, 0);
      expect(repos.snapshot(), before);
      expect(find.textContaining('اختر المريض صراحة'), findsOneWidget);
      expect(
        find.byKey(const Key('twin-proceed')),
        findsNothing,
        reason:
            'No misleading continue-as-same-person button for a blank phone',
      );
      await close(t);
    },
  );
}
