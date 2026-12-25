import 'dart:convert';
import 'dart:io';

import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_field.dart';
import 'package:dental_clinic_flutter/features/records/record_saver.dart';
import 'package:flutter_test/flutter_test.dart';

import 'perf/m222_counting_db.dart';

class _BoundaryDb extends CountingDb {
  _BoundaryDb(super.inner);
  void Function()? atTransaction;
  int transactions = 0;

  @override
  T transaction<T>(T Function() body) {
    transactions++;
    return super.transaction(() {
      final hook = atTransaction;
      atTransaction = null;
      hook?.call();
      return body();
    });
  }
}

class _Registry {
  _Registry(this.rows);
  final List<Map<String, Object?>> rows;
  int scans = 0;
  Map<String, Object?>? getById(String id) {
    for (final row in rows) {
      if (row['id'] == id) return row;
    }
    return null;
  }

  List<Map<String, Object?>> registryByNormName(String name) {
    scans++;
    return rows;
  }
}

class _Repos {
  _Repos(this.patients);
  final _Registry patients;
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late _BoundaryDb boundary;
  late Repositories repos;
  const name = 'سالم';
  const phone = '0912345678';

  setUp(() {
    syncFlags.resetForTest();
    syncFlags.phoneIdentity = true;
    tmp = Directory.systemTemp.createTempSync('m399_');
    db = LocalDb.open('${tmp.path}/clinic.db');
    boundary = _BoundaryDb(db);
    repos = Repositories(boundary);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  String seed({
    String? id,
    String n = name,
    String ph = phone,
    String code = '150AB',
    bool deleted = false,
  }) {
    final key = id ?? patientKeyFor(name: n, phone: ph)!;
    db.execute(
      'INSERT INTO patients(id, name, phone, file_code, _deleted, data) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        key,
        n,
        ph,
        code,
        deleted ? 1 : 0,
        jsonEncode({
          'medical': {
            'notes': ['keep untouched'],
          },
        }),
      ],
    );
    return key;
  }

  SaveRecordInput input({
    String n = name,
    String ph = phone,
    String selected = '',
    String expected = '',
    bool edited = false,
    String service = 'حشو',
    bool debt = false,
  }) => SaveRecordInput(
    name: n,
    phone: ph,
    date: '2026-06-15',
    amount: 200,
    clinic: 'ع1',
    service: service,
    payment: 'كاش',
    isDebt: debt,
    firstPay: debt ? 50 : 0,
    labValue: 30,
    selectedPatientId: selected,
    expectedFileCode: expected,
    fileCodeEdited: edited,
    analysis: const AnalysisInput(
      name: 'اختبار مخبري',
      price: 25,
      payment: 'كاش',
    ),
    report: const {
      'teeth': [11, 12],
    },
  );

  Map<String, Object?> snapshot() => {
    for (final table in [
      'patients',
      'records',
      'prosthetics',
      'debts',
      'settings',
      'metadata',
    ])
      table: db.query('SELECT * FROM $table ORDER BY 1'),
  };

  void refused(SaveRecordInput f) {
    final before = jsonEncode(snapshot());
    final transactions = boundary.transactions;
    final writes = boundary.writes;
    expect(() => saveNewRecord(repos, const {}, f), throwsArgumentError);
    expect(
      jsonEncode(snapshot()),
      before,
      reason: 'No record, analysis, debt, registry, code or metadata writes',
    );
    expect(boundary.transactions, transactions, reason: 'Reject in preflight');
    expect(boundary.writes, writes);
  }

  for (final service in ['حشو', 'تركيبات']) {
    for (final edited in [false, true]) {
      test('same-key differing code rejects $service (edited=$edited)', () {
        final id = seed();
        repos.records.upsert({
          'id': 'old',
          'name': name,
          'phone': phone,
          'patient_id': id,
          'amount': 45,
          'report': {
            'teeth': [18],
          },
        });
        refused(
          input(
            expected: '151CD',
            edited: edited,
            service: service,
            debt: true,
          ),
        );
      });
    }
  }

  test(
    'explicit selection and matching normalized code saves every linked row',
    () {
      final id = seed(id: 'server-patient-1');
      seed(id: 'server-patient-2', code: '151CD');
      final otherBefore = repos.patients.getById('server-patient-2');
      final result = saveNewRecord(
        repos,
        const {},
        input(
          selected: id,
          expected: '١٥٠ab',
          ph: '+218 91 234 5678',
          debt: true,
        ),
      );
      expect(result.debtId, isNotNull);
      final rows = [...repos.records.getAll(), ...repos.debts.getAll()];
      expect(rows.length, 4);
      expect(rows.every((r) => r['patient_id'] == id), isTrue);
      expect(repos.patients.getAll().length, 2);
      expect(repos.patients.getById(id)?['file_code'], '150AB');
      expect(repos.patients.getById(id)?['medical'], {
        'notes': ['keep untouched'],
      });
      expect(repos.patients.getById('server-patient-2'), otherBefore);
    },
  );

  test('freshly suggested actual code permits ordinary existing visit', () {
    final id = seed();
    final expected = suggestedFileCode(
      repos,
      name: name,
      phone: phone,
      fingerprint: 'device',
      cachedCandidate: '999ZZ',
    );
    expect(expected, '150AB');
    saveNewRecord(repos, const {}, input(expected: expected));
    expect(repos.records.getAll().first['patient_id'], id);
    expect(repos.patients.getById(id)?['file_code'], '150AB');
  });

  test('selected existing patient also rejects a conflicting code', () {
    final id = seed();
    refused(input(selected: id, expected: '151CD'));
  });

  test('missing explicit id never falls back to name/phone', () {
    seed();
    refused(input(selected: 'stale-id', expected: '150AB'));
  });

  test('deleted explicit id rejects', () {
    final id = seed(deleted: true);
    refused(input(selected: id));
  });

  test('selected name changed rejects', () {
    final id = seed(n: 'مريض آخر');
    refused(input(selected: id));
  });

  test('selected phone changed or cleared rejects', () {
    final id = seed(ph: '0922222222');
    refused(input(selected: id));
    refused(input(selected: id, ph: ''));
  });

  test('key occupied by explicitly different phone rejects evidence save', () {
    syncFlags.phoneIdentity = false;
    seed();
    refused(input(ph: '0922222222', expected: '151CD'));
  });

  test('same phone but different names remain independent', () {
    final id = seed();
    final before = repos.patients.getById(id);
    saveNewRecord(repos, const {}, input(n: 'هدى', expected: '151CD'));
    final newId = patientKeyFor(name: 'هدى', phone: phone)!;
    expect(
      repos.records.getAll().every((r) => r['patient_id'] == newId),
      isTrue,
    );
    expect(repos.patients.getAll().length, 2);
    expect(repos.patients.getById(id), before);
  });

  test('same name different phones remain independent', () {
    final id = seed();
    final before = repos.patients.getById(id);
    saveNewRecord(repos, const {}, input(ph: '0922222222', expected: '151CD'));
    expect(repos.patients.getAll().length, 2);
    expect(repos.patients.getById(id), before);
  });

  for (final selected in [false, true]) {
    test('uncoded legacy id remains usable (explicit=$selected)', () {
      final id = seed(id: name, code: '');
      saveNewRecord(
        repos,
        const {},
        input(selected: selected ? id : '', expected: '151CD'),
      );
      expect(repos.patients.getAll().length, 1);
      expect(
        repos.records.getAll().every((r) => r['patient_id'] == id),
        isTrue,
      );
      expect(repos.patients.getById(id)?['file_code'], '');
    });
  }

  test('uncoded and phoneless selected patient remains usable', () {
    final id = seed(id: name, ph: '', code: '');
    saveNewRecord(
      repos,
      const {},
      input(selected: id, ph: '', expected: '151CD'),
    );
    expect(repos.records.getAll().first['patient_id'], id);
  });

  test('legacy name/phone-only API remains compatible', () {
    final id = seed();
    saveNewRecord(repos, const {}, input(debt: true));
    expect(repos.records.getAll().length, 3);
    expect(repos.patients.getById(id)?['file_code'], '150AB');
  });

  test(
    'ambiguous registry fallback refuses rather than first-match guessing',
    () {
      seed(id: 'server-a');
      seed(id: 'server-b', code: '151CD');
      refused(input(expected: '150AB'));
    },
  );

  test('automatic taken candidate does not select its unrelated owner', () {
    final id = seed(n: 'هدى');
    final before = repos.patients.getById(id);
    saveNewRecord(repos, const {}, input(expected: '150AB'));
    expect(repos.patients.getById(id), before);
    expect(repos.patients.getAll().length, 2);
  });

  test('explicit taken code rejects before a new patient visit', () {
    seed(n: 'هدى');
    refused(input(expected: '150AB', edited: true, debt: true));
  });

  test('transaction-boundary collision recheck refuses before writes', () {
    final before = jsonEncode(snapshot());
    boundary.atTransaction = () => seed(code: '150AB');
    expect(
      () =>
          saveNewRecord(repos, const {}, input(expected: '151CD', debt: true)),
      throwsArgumentError,
    );
    expect(jsonEncode(snapshot()), before);
    expect(boundary.writes, 0);
  });

  for (final edited in [false, true]) {
    test('post-save helper preserves established code (edited=$edited)', () {
      final id = seed();
      final before = jsonEncode(snapshot());
      final out = applyFileCodeAfterSave(
        repos,
        name: name,
        phone: phone,
        typed: '151CD',
        edited: edited,
        fingerprint: 'device',
      );
      expect(out.code, '150AB');
      expect(out.message, contains('بلا تغيير'));
      expect(jsonEncode(snapshot()), before);
      // Dedicated manual code-change API remains allowed.
      expect(
        fileCodeOutcomeIsSuccess(
          repos.patients.setFileCodeManually(id, '151CD'),
        ),
        isTrue,
      );
    });
  }

  test(
    'post-save helper preserves malformed but nonempty established code',
    () {
      seed(code: 'old-card');
      final before = jsonEncode(snapshot());
      final out = applyFileCodeAfterSave(
        repos,
        name: name,
        phone: phone,
        typed: '151CD',
        edited: true,
        fingerprint: 'device',
      );
      expect(out.code, 'old-card');
      expect(jsonEncode(snapshot()), before);
    },
  );

  test('post-save helper can assign a genuinely uncoded row', () {
    final id = seed(code: '');
    final out = applyFileCodeAfterSave(
      repos,
      name: name,
      phone: phone,
      typed: '151CD',
      edited: true,
      fingerprint: 'device',
    );
    expect(out.code, '151CD');
    expect(repos.patients.getById(id)?['file_code'], '151CD');
  });

  test(
    'patientRowFor rejects conflicting phone for by-name and sole fallback',
    () {
      seed(id: name);
      for (final deep in [false, true]) {
        expect(
          patientRowFor(repos, name: name, phone: '0922222222', deep: deep),
          isNull,
        );
      }
      db.execute('UPDATE patients SET id = ?', ['server-id']);
      expect(patientRowFor(repos, name: name, phone: '0922222222'), isNull);
    },
  );

  test(
    'patientRowFor canonical phone match returns a copy and refuses ambiguity',
    () {
      final source = <String, Object?>{
        'id': 'server-id',
        'name': name,
        'phone': '+218 91 234 5678',
        'file_code': '150AB',
      };
      final registry = _Registry([source]);
      final fake = _Repos(registry);
      expect(
        patientRowFor(fake, name: name, phone: phone, deep: false),
        isNull,
      );
      expect(registry.scans, 0, reason: 'deep:false is cheap');
      final row = patientRowFor(fake, name: name, phone: '٠٩١٢٣٤٥٦٧٨');
      expect(row?['id'], 'server-id');
      row!['file_code'] = '999ZZ';
      expect(source['file_code'], '150AB', reason: 'Returned map is a copy');
      registry.rows.add({...source, 'id': 'server-id-2'});
      expect(patientRowFor(fake, name: name, phone: phone), isNull);
    },
  );
  for (final selected in [false, true]) {
    test(
      'real end-to-end uncoded custom S vs phoneless name-key N (selected=$selected)',
      () {
        final s = seed(id: 'custom-S', code: '');
        final n = seed(id: name, ph: '', code: '');
        final beforeN = repos.patients.getById(n);
        final result = saveNewRecord(
          repos,
          const {},
          input(selected: selected ? s : '', expected: '151CD', debt: true),
        );
        expect(result.patientId, s);
        final out = applyFileCodeAfterSave(
          repos,
          patientId: result.patientId,
          name: name,
          phone: phone,
          typed: '151CD',
          edited: false,
          fingerprint: 'device',
        );
        expect(out.code, '151CD');
        expect(repos.patients.getById(s)?['file_code'], '151CD');
        expect(repos.patients.getById(n), beforeN);
        expect(repos.patients.getAll(), hasLength(2));
        expect(
          [
            ...repos.records.getAll(),
            ...repos.debts.getAll(),
          ].every((r) => r['patient_id'] == s),
          isTrue,
        );
      },
    );
  }

  for (final evidence in ['', '151CD']) {
    for (final nameKey in [false, true]) {
      test(
        'blank phone never adopts phone-bearing row (code=$evidence nameKey=$nameKey)',
        () {
          seed(id: nameKey ? name : 'custom-S', code: '');
          refused(input(ph: '', expected: evidence));
          expect(
            () => saveNewRecord(
              repos,
              const {},
              input(ph: '', expected: evidence),
            ),
            throwsA(
              isA<ArgumentError>().having(
                (e) => e.message.toString(),
                'actionable message',
                contains('اختر المريض صراحة'),
              ),
            ),
          );
          if (!nameKey) {
            seed(id: name, ph: '', code: '');
            refused(input(ph: '', expected: evidence));
            final result = saveNewRecord(
              repos,
              const {},
              input(ph: '', selected: name, expected: evidence),
            );
            expect(
              result.patientId,
              name,
              reason: 'Explicit phoneless selection is valid',
            );
          }
        },
      );
    }
  }

  test(
    'uncoded original no-code visit remains usable without identity evidence',
    () {
      final id = seed(id: name, ph: '', code: '');
      final result = saveNewRecord(repos, const {}, input(ph: ''));
      expect(result.patientId, id);
      expect(repos.patients.getAll(), hasLength(1));
      expect(
        repos.records.getAll().first['patient_id'],
        id,
        reason: 'م410: الصف الجديد يحمل وجهة registry الدقيقة حتى بلا هاتف',
      );
    },
  );

  test(
    'ordinary creation still supports no expected code and returns exact row id',
    () {
      final result = saveNewRecord(repos, const {}, input());
      expect(result.patientId, patientKeyFor(name: name, phone: phone));
      expect(repos.patients.getById(result.patientId!), isNotNull);
    },
  );

  test('no-code legacy API cannot overwrite mismatching occupied key', () {
    syncFlags.phoneIdentity = false;
    seed();
    refused(input(ph: '0922222222'));
  });

  test('derived key does not mask another exact-phone identity', () {
    seed();
    seed(id: 'custom-twin', code: '');
    refused(input());
    refused(input(expected: '150AB'));
  });

  for (final bad in ['missing', 'empty', 'phone', 'name', 'deleted']) {
    test('exact post-save identity $bad cannot fall back to another row', () {
      final id = seed(id: 'custom-S', code: '');
      seed(id: name, ph: '', code: '');
      if (bad == 'phone') {
        db.execute('UPDATE patients SET phone = ? WHERE id = ?', [
          '0922222222',
          id,
        ]);
      }
      if (bad == 'name') {
        db.execute('UPDATE patients SET name = ? WHERE id = ?', ['آخر', id]);
      }
      if (bad == 'deleted') {
        db.execute('UPDATE patients SET _deleted = 1 WHERE id = ?', [id]);
      }
      final before = jsonEncode(snapshot());
      final out = applyFileCodeAfterSave(
        repos,
        patientId: bad == 'missing'
            ? 'missing'
            : bad == 'empty'
            ? ''
            : id,
        name: name,
        phone: phone,
        typed: '151CD',
        edited: false,
        fingerprint: 'device',
      );
      expect(out.code, isEmpty);
      expect(out.message, contains('لم يُغيّر رقم أي ملف'));
      expect(jsonEncode(snapshot()), before);
    });
  }

  test(
    'deep lookup prefers custom exact phone over blank legacy, rejects exact duplicates',
    () {
      seed(id: name, ph: '', code: '149ZZ');
      final id = seed(id: 'custom-S');
      expect(patientRowFor(repos, name: name, phone: phone)?['id'], id);
      seed();
      expect(patientRowFor(repos, name: name, phone: phone), isNull);
    },
  );

  test(
    'blank lookup never adopts a phone-bearing name row; live lookup never scans',
    () {
      final registry = _Registry([
        {'id': name, 'name': name, 'phone': phone, 'file_code': '150AB'},
        {'id': 'custom-blank', 'name': name, 'phone': ''},
      ]);
      final fake = _Repos(registry);
      expect(patientRowFor(fake, name: name, deep: false), isNull);
      expect(registry.scans, 0);
      expect(patientRowFor(fake, name: name), isNull);
    },
  );

  test('exact post-save handoff does no identity scan', () {
    final registry = _Registry([
      {'id': 'S', 'name': name, 'phone': phone, 'file_code': '150AB'},
      {'id': name, 'name': name, 'phone': '', 'file_code': ''},
    ]);
    final out = applyFileCodeAfterSave(
      _Repos(registry),
      patientId: 'S',
      name: name,
      phone: '+218 91 234 5678',
      typed: '150AB',
      edited: false,
      fingerprint: 'device',
    );
    expect(out.code, '150AB');
    expect(registry.scans, 0);
  });
}
