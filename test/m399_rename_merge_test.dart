import 'dart:convert';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/merge/config_tombs.dart';
import 'package:dental_clinic_flutter/features/patients/patient_merge.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/treatment_plan_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late LocalDb db;
  late Repositories repos;
  setUp(() {
    syncFlags.resetForTest();
    syncFlags.phoneIdentity = true;
    db = LocalDb.open(':memory:');
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    syncFlags.resetForTest();
  });

  String patient(
    String name,
    String phone, {
    String? code = '143XJ19',
    String? id,
  }) {
    final pid = id ?? patientKeyFor(name: name, phone: phone)!;
    repos.patients.upsertLocal({
      'id': pid,
      'patient_id': pid,
      'name': name,
      'phone': phone,
      'file_code': code,
      'notes': 'saved notes',
      'phone2': '0999',
      'last_visit': '2026-09-01',
      'unknownDomain': {
        'nested': [1, 'preserved'],
      },
    });
    return pid;
  }

  void record(
    String id,
    String name,
    String phone,
    String pid, {
    String clinic = 'A',
  }) {
    repos.records.upsertLocal({
      'id': id,
      'name': name,
      'patient_id': pid,
      'phone': phone,
      'clinic': clinic,
      'amount': 143.19,
      'paid': 19.43,
      'debtId': 'debt-r',
      'notes': 'record notes',
    });
  }

  String dump() {
    final out = <String, Object?>{};
    for (final r in db.query(
      "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
    )) {
      final t = '${r['name']}';
      out[t] = db.query('SELECT * FROM "$t"');
    }
    return jsonEncode(out);
  }

  test('display name never aliases an unrelated arbitrary registry ID', () {
    final bob = patient('Bob', '0922', id: 'Alice');
    final alice = patient('Alice', '0911', id: 'real-alice');
    record('alice', 'Alice', '0911', alice);
    record('bob', 'Bob', '0922', bob);
    final res = editPatientCascadeDetailed(
      repos,
      origName: 'Alice',
      newName: 'Alicia',
    );
    expect(res.blocked, false);
    expect(repos.records.getById('alice')!['name'], 'Alicia');
    expect(repos.records.getById('bob')!['patient_id'], bob);
    expect(repos.patients.getById(bob)!['name'], 'Bob');
  });

  test('display name matching only an unrelated ID fails closed', () {
    patient('Bob', '0922', id: 'Alice');
    final before = dump();
    final res = editPatientCascadeDetailed(
      repos,
      origName: 'Alice',
      newName: 'Alicia',
    );
    expect(res.blocked, true);
    expect(dump(), before);
  });

  test(
    'explicit source ID is authoritative even when it resembles another name',
    () {
      final bob = patient('Bob', '0922', id: 'Alice');
      patient('Alice', '0911', id: 'real-alice');
      record('bob', 'Bob', '0922', bob);
      final res = editPatientCascadeDetailed(
        repos,
        origName: 'Alice',
        newName: 'Robert',
        sourcePatientId: bob,
      );
      expect(res.blocked, false);
      expect(repos.records.getById('bob')!['name'], 'Robert');
    },
  );

  for (final change in [
    'source registry reuse',
    'source child reuse',
    'target rename',
    'target rename reverted',
    'target tombstone',
    'target chain',
    'incoming chain',
    'linked owner',
    'linked phone',
    'config edit',
    'stage edit',
  ]) {
    test('undo conflict preflight preserves every byte: $change', () {
      final a = patient('Old', '0911', code: '150AB');
      final b = patient('New', '0922', code: '150AB');
      record('r', 'Old', '0911', a);
      repos.settings.set('app.config', {
        'patientMedical': {
          'Old|A|0911': {'notes': 'source'},
        },
      });
      repos.settings.set('tp:Old|A|0911:stage', {
        'id': 'stage',
        'title': 'first',
      });
      final merged = mergePatients(repos, from: a, into: b, keptCode: '150AB');
      expect(merged.outcome, MergeOutcome.done);
      switch (change) {
        case 'source registry reuse':
          patient('Different', '0999', id: a);
        case 'source child reuse':
          record('new-source-row', 'Old', '0911', a);
        case 'target rename':
          repos.patients.updateLocal(b, {'name': 'Changed'});
        case 'target rename reverted':
          repos.patients.updateLocal(b, {'name': 'Changed'});
          repos.patients.updateLocal(b, {'name': 'New'});
        case 'target tombstone':
          repos.patients.delete(b);
        case 'target chain':
          final c = patient('Third', '0933', code: '150AB');
          expect(
            mergePatients(repos, from: b, into: c, keptCode: '150AB').outcome,
            MergeOutcome.done,
          );
        case 'incoming chain':
          final c = patient('Third', '0933', code: '150AB');
          expect(
            mergePatients(repos, from: c, into: b, keptCode: '150AB').outcome,
            MergeOutcome.done,
          );
        case 'linked owner':
          repos.records.updateLocal('r', {'patient_id': 'another-patient'});
        case 'linked phone':
          repos.records.updateLocal('r', {'phone': '0999'});
        case 'config edit':
          repos.settings.set('app.config', {
            'patientMedical': {
              'New|A|0922': {'notes': 'later clinical note'},
            },
          });
        case 'stage edit':
          repos.settings.set('tp:New|A|0922:stage', {
            'id': 'stage',
            'title': 'later',
          });
      }
      final before = dump();
      var kicks = 0;
      db.setSyncKicker(() => kicks++);
      final undone = unmergePatients(repos, mergeId: merged.mergeId!);
      expect(undone.outcome.name, 'conflict');
      expect(unmergeOutcomeMessage(undone.outcome), contains('لم يتغير'));
      expect(undone.rows, 0);
      expect(dump(), before);
      expect(kicks, 0);
    });
  }

  test(
    'undo retains later registry metadata and unrelated configuration edits',
    () {
      final a = patient('Old', '0911', code: '150AB');
      final b = patient('New', '0922', code: '150AB');
      record('r', 'Old', '0911', a);
      final merged = mergePatients(repos, from: a, into: b, keptCode: '150AB');
      repos.patients.updateLocal(b, {
        'notes': 'later notes',
        'last_visit': '2027-01-01',
        'unknownDomain': {'later': true},
      });
      repos.settings.set('app.config', {'unrelated': 'later'});
      expect(
        unmergePatients(repos, mergeId: merged.mergeId!).outcome,
        UnmergeOutcome.done,
      );
      final current = repos.patients.getById(b)!;
      expect(current['notes'], 'later notes');
      expect(current['last_visit'], '2027-01-01');
      expect(current['unknownDomain'], {'later': true});
      expect((repos.settings.get('app.config') as Map)['unrelated'], 'later');
    },
  );

  for (final table in [
    'records',
    'prosthetics',
    'debts',
    'appointments',
    'xrays',
    'queue',
    'inherited',
  ]) {
    test(
      'registryless sibling protects ambiguous config and metadata: $table',
      () {
        final a = patient('Same', '0911');
        record('mine', 'Same', '0911', a);
        final row = <String, Object?>{
          'id': 'sibling',
          'name': 'Same',
          'patient_name': 'Same',
          'phone': '0922',
          'clinic': 'B',
        };
        switch (table) {
          case 'records':
            repos.records.upsertLocal(row);
          case 'prosthetics':
            repos.prosthetics.upsertLocal(row);
          case 'debts':
            repos.debts.upsertLocal(row);
          case 'appointments':
            repos.appointments.upsertLocal(row);
          case 'xrays':
            repos.xrays.upsertLocal(row);
          case 'queue':
            repos.queue.upsertLocal(row);
          case 'inherited':
            repos.debts.upsertLocal({
              ...row,
              'name': 'Parent',
              'patient_name': 'Parent',
            });
            repos.queue.upsertLocal({
              'id': 'child',
              'name': 'Same',
              'debtId': 'sibling',
              'clinic': 'A',
            });
        }
        final protected = {
          'notes': 'ambiguous',
          'unknown': [1, 2],
        };
        // `1` is a presence marker, NOT an expired timestamp. Since v30,
        // set(app.config) ignores unmanaged _tombs: these legacy witnesses
        // must originate in the archived blob, not a new managed-row write.
        final legacy = markItemDeleted(
          markMapKeyDeleted({}, 'patientMedical', 'unrelated'),
          planTombPath('Same|A'),
          'deleted-stage',
        );
        repos.settings.setBaseline('app.config', legacy);
        expect(repos.settings.get('app.config'), legacy);
        repos.settings.set('app.config', {
          'patientMedical': {
            'Same': protected,
            'Same|A': protected,
            'Same|A|0911': {'notes': 'mine'},
            'Other|B|0933': {'notes': 'unrelated medical'},
          },
          'treatmentPlans': {
            'Same': protected,
            'Same|A': protected,
            'Other|B|0933': protected,
          },
        });
        // Current deletions are independently stamped settings rows. Exercise
        // these too, rather than proving preservation of legacy metadata only.
        repos.settings.configSetLeaf([
          'patientMedical',
          'Deleted|B|0944',
          'notes',
        ], 'deleted medical');
        repos.settings.configRemoveLeaf([
          'patientMedical',
          'Deleted|B|0944',
          'notes',
        ]);
        repos.settings.set('tp:Same|A:stage', protected);
        repos.settings.set('tp:Same|A:deleted-stage', protected);
        repos.settings.softDelete('tp:Same|A:deleted-stage');
        final before = repos.settings.get('app.config') as Map;
        final beforeTombs = before[kConfigTombsKey] as Map;
        expect(beforeTombs, legacy[kConfigTombsKey]);
        expect(beforeTombs[mapKeyTombPath('patientMedical')], {'unrelated': 1});
        expect(beforeTombs[planTombPath('Same|A')], {'deleted-stage': 1});
        for (final kind in ['patientMedical', 'treatmentPlans']) {
          expect((before[kind] as Map)['Same'], protected);
          expect((before[kind] as Map)['Same|A'], protected);
        }
        // Only the selected phone-qualified medical rows may change. Compare
        // every other persisted settings row, including its HLC/dirty/delete
        // metadata, so an unrelated or ambiguous row cannot be silently stamped.
        List<Map<String, Object?>> protectedSettings() =>
            db.query('SELECT * FROM settings ORDER BY id').where((row) {
              final key = '${row['id']}';
              return !key.startsWith('cfg:s:patientMedical.Same|A|0911.') &&
                  !key.startsWith('cfg:s:patientMedical.New|A|0911.');
            }).toList();
        final protectedBefore = jsonEncode(protectedSettings());
        final deletedBefore = db.query(
          'SELECT * FROM settings WHERE _deleted = 1 ORDER BY id',
        );
        expect(deletedBefore, hasLength(2));
        for (final row in deletedBefore) {
          expect(row['_dirty'], 1);
          expect(row['_mod'], greaterThan(1));
          expect(row['_hlc'], isNotEmpty);
        }
        final res = editPatientCascadeDetailed(
          repos,
          origName: 'Same',
          newName: 'New',
          sourcePatientId: a,
          clinic: 'A',
        );
        expect(res.blocked, false);
        final cfg = repos.settings.get('app.config') as Map;
        for (final kind in ['patientMedical', 'treatmentPlans']) {
          expect((cfg[kind] as Map)['Same'], protected);
          expect((cfg[kind] as Map)['Same|A'], protected);
        }
        expect((cfg['patientMedical'] as Map)['New|A|0911'], {'notes': 'mine'});
        expect(repos.settings.get('tp:Same|A:stage'), protected);
        final tombs =
            (cfg[kConfigTombsKey] as Map)[mapKeyTombPath('patientMedical')]
                as Map;
        expect(tombs['unrelated'], 1);
        expect(tombs.containsKey('Same'), false);
        expect(tombs.containsKey('Same|A'), false);
        expect(cfg[kConfigTombsKey], beforeTombs);
        expect((cfg[kConfigTombsKey] as Map)[planTombPath('Same|A')], {
          'deleted-stage': 1,
        });
        expect(jsonEncode(protectedSettings()), protectedBefore);
        expect(
          (cfg['patientMedical'] as Map).containsKey('Same|A|0911'),
          false,
        );
        final movedSource = db.queryFirst(
          'SELECT * FROM settings WHERE id = ?',
          ['cfg:s:patientMedical.Same|A|0911.notes'],
        )!;
        expect(movedSource['_deleted'], 1);
        expect(movedSource['_dirty'], 1);
        expect(movedSource['_mod'], greaterThan(1));
        expect(movedSource['_hlc'], isNotEmpty);
      },
    );
  }

  test('queued stage aliases collide before any rename write', () {
    final a = patient('Old', '0911');
    record('r', 'Old', '0911', a);
    repos.settings.set('tp:Old:stage', {'title': 'bare'});
    repos.settings.set('tp:Old|A:stage', {'title': 'clinic'});
    final before = dump();
    var kicks = 0;
    db.setSyncKicker(() => kicks++);
    final res = editPatientCascadeDetailed(
      repos,
      origName: 'Old',
      newName: 'New',
      sourcePatientId: a,
      clinic: 'A',
    );
    expect(res.blocked, true);
    expect(dump(), before);
    expect(kicks, 0);
  });

  for (final targetPhone in ['0922', '']) {
    test(
      'preview warns for actual phone-remapped medical collision: $targetPhone',
      () {
        final a = patient('Old', '0911', code: '150AB');
        final b = patient('New', targetPhone, code: '150AB');
        final dest = targetPhone.isEmpty ? 'New|A' : 'New|A|$targetPhone';
        repos.settings.set('app.config', {
          'patientMedical': {
            'Old|A|0911': {'notes': 'source'},
            dest: {'notes': 'target'},
          },
        });
        final before = dump();
        expect(previewMerge(repos, from: a, into: b).medicalConflict, true);
        expect(dump(), before);
      },
    );
  }

  for (final legacy in [false, true]) {
    test(
      'undo rejects unverifiable historical journal legacy=$legacy without writes',
      () {
        final a = patient('Old', '0911', code: '150AB');
        final b = patient('New', '0922', code: '150AB');
        record('r', 'Old', '0911', a);
        final merged = mergePatients(
          repos,
          from: a,
          into: b,
          keptCode: '150AB',
        );
        final journal = db.queryFirst(
          'SELECT payload FROM merge_log WHERE id = ?',
          [merged.mergeId],
        )!;
        final payload = jsonDecode('${journal['payload']}') as Map;
        payload.remove('appliedRegistry');
        if (legacy) payload.remove('version');
        db.execute('UPDATE merge_log SET payload = ? WHERE id = ?', [
          jsonEncode(payload),
          merged.mergeId,
        ]);
        final before = dump();
        expect(
          unmergePatients(repos, mergeId: merged.mergeId!).outcome.name,
          'conflict',
        );
        expect(dump(), before);
      },
    );
  }

  for (final action in ['merge', 'undo']) {
    test('nested caught $action failure propagates without stale sync kick', () {
      final a = patient('Old', '0911', code: '150AB');
      final b = patient('New', '0922', code: '150AB');
      record('r', 'Old', '0911', a);
      String? mergeId;
      if (action == 'undo') {
        mergeId = mergePatients(
          repos,
          from: a,
          into: b,
          keptCode: '150AB',
        ).mergeId;
      }
      db.execute(
        "CREATE TRIGGER fail_journal BEFORE ${action == 'merge' ? 'INSERT' : 'UPDATE'} ON merge_log BEGIN SELECT RAISE(ABORT, 'injected'); END",
      );
      final before = dump();
      var kicks = 0;
      db.setSyncKicker(() => kicks++);
      expect(
        () => db.transaction(() {
          if (action == 'merge') {
            mergePatients(repos, from: a, into: b, keptCode: '150AB');
          } else {
            unmergePatients(repos, mergeId: mergeId!);
          }
        }),
        throwsA(anything),
      );
      expect(dump(), before);
      expect(kicks, 0);
      db.transaction(() {});
      expect(kicks, 0);
    });
  }

  for (final nested in [false, true]) {
    test('read-only rename merge undo are write-free nested=$nested', () {
      final a = patient('Old', '0911', code: '150AB');
      final b = patient('New', '0922', code: '150AB');
      record('r', 'Old', '0911', a);
      final merged = mergePatients(repos, from: a, into: b, keptCode: '150AB');
      final c = patient('Third', '0933', code: '150AB');
      db.execute('INSERT OR REPLACE INTO metadata(key,value) VALUES (?,?)', [
        'license.cache',
        jsonEncode({'enforce': true, 'status': 'expired'}),
      ]);
      final before = dump();
      var kicks = 0;
      db.setSyncKicker(() => kicks++);
      void check() {
        expect(
          editPatientCascadeDetailed(
            repos,
            origName: 'New',
            newName: 'Renamed',
            sourcePatientId: b,
          ).blocked,
          true,
        );
        expect(
          mergePatients(repos, from: b, into: c, keptCode: '150AB').outcome,
          MergeOutcome.readOnly,
        );
        expect(
          unmergePatients(repos, mergeId: merged.mergeId!).outcome,
          UnmergeOutcome.readOnly,
        );
      }

      if (nested) {
        db.transaction(check);
      } else {
        check();
      }
      expect(dump(), before);
      expect(kicks, 0);
    });
  }

  test(
    '143XJ19 modern PID rename preserves all six tables, domain metadata and financial links',
    () {
      final a = patient('أحمد', '0919292281');
      record('r', 'أحمد', '0919292281', a);
      repos.debts.upsertLocal({
        'id': 'debt-r',
        'name': 'أحمد',
        'patient_id': a,
        'recordId': 'r',
        'total_amount': 230.19,
        'paid_amount': 30.19,
        'remaining': 200,
        'phone': '0919292281',
        'clinic': 'A',
      });
      repos.prosthetics.upsertLocal({
        'id': 'p',
        'name': 'أحمد',
        'patient_id': a,
        'phone': '0919292281',
        'total': 500,
        'clinic': 'A',
      });
      repos.appointments.upsertLocal({
        'id': 'ap',
        'name': 'أحمد',
        'patient_id': a,
        'phone': '0919292281',
        'clinic': 'A',
      });
      repos.xrays.upsertLocal({
        'id': 'x',
        'patient_name': 'أحمد',
        'name': 'front view',
        'patient_id': a,
        'phone': '0919292281',
        'clinic': 'A',
      });
      repos.queue.upsertLocal({
        'id': 'q',
        'name': 'أحمد',
        'patient_id': a,
        'phone': '0919292281',
        'clinic': 'A',
      });
      final orig = repos.patients.getById(a)!;
      var kicks = 0;
      db.setSyncKicker(() => kicks++);
      final result = editPatientCascadeDetailed(
        repos,
        origName: 'أحمد',
        newName: 'أحمد الجديد',
        sourcePatientId: a,
        clinic: 'A',
      );
      final b = patientKeyFor(name: 'أحمد الجديد', phone: '0919292281')!;
      expect(result.blocked, false);
      expect(result.rows, 6);
      expect(result.destinationPatientId, b);
      expect(result.fileCodeMoved, true);
      expect(kicks, 1);
      expect(repos.patients.getById(a), isNull);
      final next = repos.patients.getById(b)!;
      for (final k in [
        'file_code',
        'notes',
        'phone2',
        'last_visit',
        'unknownDomain',
      ]) {
        expect(next[k], orig[k], reason: k);
      }
      expect(next['_hlc'], isNot(orig['_hlc']));
      expect(repos.records.getById('r')!['patient_id'], b);
      expect(repos.records.getById('r')!['amount'], 143.19);
      expect(repos.records.getById('r')!['debtId'], 'debt-r');
      expect(repos.debts.getById('debt-r')!['recordId'], 'r');
      expect(repos.debts.getById('debt-r')!['remaining'], 200);
      expect(repos.xrays.getById('x')!['name'], 'front view');
      expect(repos.xrays.getById('x')!['patient_name'], 'أحمد الجديد');
    },
  );

  for (final code in <String?>['144AB', '', null, 'invalid', '150AB']) {
    test(
      'rename target always blocked, including equal/missing/invalid code $code',
      () {
        final a = patient('From', '0911', code: '150AB');
        patient('Into', '0922', code: code);
        record('r', 'From', '0911', a);
        final before = dump();
        final res = editPatientCascadeDetailed(
          repos,
          origName: 'From',
          newName: 'Into',
          phone: '0922',
          sourcePatientId: a,
        );
        expect(res.blocked, true);
        expect(res.rows, 0);
        expect(res.message, isNotEmpty);
        expect(dump(), before);
        expect(
          () => editPatientCascade(
            repos,
            origName: 'From',
            newName: 'Into',
            phone: '0922',
            sourcePatientId: a,
          ),
          throwsArgumentError,
        );
        expect(dump(), before);
      },
    );
  }

  test('phone-only change collision blocked before writes', () {
    final a = patient('Same', '0911');
    patient('Same', '0922');
    record('r', 'Same', '0911', a);
    final before = dump();
    expect(
      editPatientCascadeDetailed(
        repos,
        origName: 'Same',
        newName: 'Same',
        phone: '0922',
        sourcePatientId: a,
      ).blocked,
      true,
    );
    expect(dump(), before);
  });

  test('same phone different name is not itself a destination', () {
    final a = patient('First', '0911');
    final unrelated = patient('Unrelated', '0911');
    record('r', 'First', '0911', a);
    record('other', 'Unrelated', '0911', unrelated);
    expect(
      editPatientCascadeDetailed(
        repos,
        origName: 'First',
        newName: 'Renamed',
        sourcePatientId: a,
      ).blocked,
      false,
    );
    expect(repos.records.getById('other')!['patient_id'], unrelated);
  });

  test(
    'normalization-collapse destination with exact separate ID is blocked',
    () {
      final a = patient('سالم', '0911', id: 'opaque-a');
      patient('أحمد', '0911', id: 'opaque-b');
      record('r', 'سالم', '0911', a);
      final before = dump();
      expect(
        editPatientCascadeDetailed(
          repos,
          origName: 'سالم',
          newName: 'احمد',
          sourcePatientId: a,
        ).blocked,
        true,
      );
      expect(dump(), before);
    },
  );

  test(
    'ambiguous source rejects; exact PID never sweeps a normalized sibling',
    () {
      final a = patient('سالم', '0911', id: 'opaque-a');
      final b = patient('سالم', '0911', id: 'opaque-b');
      record('a', 'سالم', '0911', a);
      record('b', 'سالم', '0911', b);
      final before = dump();
      expect(
        editPatientCascadeDetailed(
          repos,
          origName: 'سالم',
          newName: 'جديد',
        ).blocked,
        true,
      );
      expect(dump(), before);
      expect(
        editPatientCascadeDetailed(
          repos,
          origName: 'سالم',
          newName: 'جديد',
          sourcePatientId: a,
        ).rows,
        1,
      );
      expect(repos.records.getById('b')!['patient_id'], b);
    },
  );

  test(
    'sourcePhone selects old identity and old phone treatment keys move to new phone',
    () {
      final a = patient('Same', '0911');
      final b = patient('Same', '0922');
      record('a', 'Same', '0911', a);
      record('b', 'Same', '0922', b);
      repos.settings.set('app.config', {
        'patientMedical': {
          'Same|A|0911': {'notes': 'mine'},
          'Same|A|0922': {'notes': 'other'},
          'Same|A': {'notes': 'ambiguous legacy'},
        },
      });
      final stage = TreatmentPlanStore(
        repos.settings,
      ).add('Same', 'A', 'mine', phone: '0911');
      final res = editPatientCascadeDetailed(
        repos,
        origName: 'Same',
        newName: 'New',
        sourcePhone: '0911',
        phone: '0933',
        clinic: 'A',
      );
      expect(res.blocked, false);
      expect(repos.records.getById('b')!['patient_id'], b);
      final med =
          (repos.settings.get('app.config') as Map)['patientMedical'] as Map;
      expect(med['New|A|0933'], {'notes': 'mine'});
      expect(med['Same|A|0922'], {'notes': 'other'});
      expect(med['Same|A'], {'notes': 'ambiguous legacy'});
      expect(repos.settings.get('tp:New|A|0933:${stage.id}'), isNotNull);
      expect(repos.settings.get('tp:Same|A|0911:${stage.id}'), isNull);
    },
  );

  test('medical destination key collision is preflight, not overwrite', () {
    final a = patient('Old', '0911');
    record('r', 'Old', '0911', a);
    repos.settings.set('app.config', {
      'patientMedical': {
        'Old|A|0911': {'notes': 'mine'},
        'New|A|0911': {'notes': 'not mine'},
      },
    });
    final before = dump();
    expect(
      editPatientCascadeDetailed(
        repos,
        origName: 'Old',
        newName: 'New',
        sourcePatientId: a,
        clinic: 'A',
      ).blocked,
      true,
    );
    expect(dump(), before);
  });

  test(
    'clinic-scoped rename retains registry used in another clinic and same code in both views',
    () {
      final a = patient('Old', '0911');
      record('a', 'Old', '0911', a);
      record('b', 'Old', '0911', a, clinic: 'B');
      final res = editPatientCascadeDetailed(
        repos,
        origName: 'Old',
        newName: 'New',
        sourcePatientId: a,
        clinic: 'A',
      );
      expect(res.blocked, false);
      expect(repos.patients.getById(a)!['file_code'], '143XJ19');
      expect(
        repos.patients.getById(res.destinationPatientId)!['file_code'],
        '143XJ19',
      );
      expect(repos.records.getById('b')!['patient_id'], a);
      expect(repos.records.getById('b')!['name'], 'Old');
    },
  );

  // م413 — العقد تعمّم بطلب المالك: لم يعد مرفوضاً اختلافُ الرقمين. الرقم
  // الباقي هو الذي اختاره المالك ويطابق أحد الملفين. هذه الحلقة توثّق كل
  // حالة بنتيجتها الجديدة الصحيحة، وتُبقي الشاهدَ السالب الحقيقي (رقمٌ لا
  // يطابق أيَّ ملفٍّ يُرفض بلا كتابة).
  for (final scenario
      in <
        ({
          String? codeA,
          String? codeB,
          String kept,
          MergeOutcome want,
          String? wantCode, // رقم الوجهة بعد الدمج عند النجاح
        })
      >[
        // رقمان مختلفان صالحان، اختار المالك رقمَ المصدر ⇒ يندمج به.
        (
          codeA: '150AB',
          codeB: '151CD',
          kept: '150AB',
          want: MergeOutcome.done,
          wantCode: '150AB',
        ),
        // حاملٌ + بلا رقم ⇒ يرث رقم الحامل.
        (
          codeA: '150AB',
          codeB: '',
          kept: '150AB',
          want: MergeOutcome.done,
          wantCode: '150AB',
        ),
        (
          codeA: '',
          codeB: '150AB',
          kept: '150AB',
          want: MergeOutcome.done,
          wantCode: '150AB',
        ),
        // كلاهما بلا رقم ⇒ يندمجان بلا رقم.
        (
          codeA: null,
          codeB: null,
          kept: '',
          want: MergeOutcome.done,
          wantCode: null,
        ),
        // رقمان غير صالحين = بلا رقمٍ صالحٍ يُطبَّق؛ الكاتب لا يخترع رقماً،
        // فيبقى الحقل الخام على حاله (لم يُغيَّر).
        (
          codeA: 'invalid',
          codeB: 'invalid',
          kept: '',
          want: MergeOutcome.done,
          wantCode: 'invalid',
        ),
        // 🔴 الشاهد السالب الحقيقي: رقمٌ لا يطابق أيَّ ملفٍّ ⇒ رفضٌ ذرّي.
        (
          codeA: '150AB',
          codeB: '151CD',
          kept: '999ZZ',
          want: MergeOutcome.codeMismatch,
          wantCode: null,
        ),
        // الوجهة لها رقمٌ والمختار فارغ ⇒ مرفوض (لا نمحو رقماً قائماً بلا اختيار).
        (
          codeA: '',
          codeB: '150AB',
          kept: '',
          want: MergeOutcome.codeMismatch,
          wantCode: null,
        ),
      ]) {
    test(
      'explicit merge ${scenario.want == MergeOutcome.done ? "applies" : "rejects"} '
      'codes (${scenario.codeA}, ${scenario.codeB}) kept=${scenario.kept} atomically',
      () {
        final a = patient('From', '0911', code: scenario.codeA);
        final b = patient('Into', '0922', code: scenario.codeB);
        record('r', 'From', '0911', a);
        final before = dump();
        final res = mergePatients(
          repos,
          from: a,
          into: b,
          keptCode: scenario.kept,
        );
        expect(res.outcome, scenario.want);
        if (scenario.want == MergeOutcome.done) {
          expect(
            repos.patients.getById(b)!['file_code'],
            scenario.wantCode,
            reason: 'الرقم الباقي هو المختار',
          );
          expect(repos.records.getById('r')!['patient_id'], b);
        } else {
          expect(dump(), before, reason: 'الرفض ذرّيٌّ — لا كتابة');
        }
      },
    );
  }

  test(
    'equal valid explicit merge handles real IDs, retains financial values, undo exact IDs and audit',
    () {
      final a = patient('سالم المرزوقي', '0911', code: '150AB');
      final b = patient('سالم المرزوقى', '0922', code: '150ab');
      final c = patient('سالم المرزوقي', '0933', code: '151CD');
      record('a', 'سالم المرزوقي', '0911', a);
      record('b', 'سالم المرزوقى', '0922', b);
      record('c', 'سالم المرزوقي', '0933', c);
      final old = repos.records.getById('a')!;
      final third = repos.records.getById('c');
      repos.settings.set('app.config', {
        'patientMedical': {
          'سالم المرزوقي|A|0911': {'notes': 'source'},
          'سالم المرزوقى|A|0922': {'notes': 'target'},
        },
      });
      final stage = TreatmentPlanStore(
        repos.settings,
      ).add('سالم المرزوقي', 'A', 'plan', phone: '0911');
      expect(previewMerge(repos, from: a, into: b).rows, 1);
      final result = mergePatients(repos, from: a, into: b, keptCode: '150AB');
      expect(result.outcome, MergeOutcome.done);
      expect(repos.records.getById('a')!['patient_id'], b);
      expect(repos.records.getById('a')!['amount'], old['amount']);
      expect(repos.records.getById('b')!['patient_id'], b);
      expect(repos.records.getById('c'), third);
      expect(repos.patients.getById(a), isNull);
      record('after', 'سالم المرزوقى', '0922', b);
      repos.records.updateLocal('a', {'amount': 999.50});
      final undo = unmergePatients(repos, mergeId: result.mergeId!);
      expect(undo.outcome, UnmergeOutcome.done);
      expect(repos.patients.getById(a)!['id'], a);
      expect(repos.patients.getById(a)!['file_code'], '150AB');
      expect(repos.records.getById('a')!['patient_id'], a);
      expect(repos.records.getById('a')!['phone'], '0911');
      expect(repos.records.getById('a')!['amount'], 999.50);
      expect(repos.records.getById('a')!['_audit'], old['_audit']);
      expect(repos.records.getById('after')!['patient_id'], b);
      expect(repos.records.getById('c'), third);
      expect(
        repos.settings.get('tp:سالم المرزوقي|A|0911:${stage.id}'),
        isNotNull,
      );
      expect(repos.settings.get('tp:سالم المرزوقى|A|0922:${stage.id}'), isNull);
      final med =
          (repos.settings.get('app.config') as Map)['patientMedical'] as Map;
      expect(med['سالم المرزوقي|A|0911'], {'notes': 'source'});
      expect(med['سالم المرزوقى|A|0922'], {'notes': 'target'});
    },
  );

  test(
    'injected registry failure rolls back all preceding child writes and kicks',
    () {
      final a = patient('Old', '0911');
      record('r', 'Old', '0911', a);
      db.execute(
        "CREATE TRIGGER fail_patient BEFORE INSERT ON patients BEGIN SELECT RAISE(ABORT, 'injected'); END",
      );
      final before = dump();
      var kicks = 0;
      db.setSyncKicker(() => kicks++);
      expect(
        () => editPatientCascadeDetailed(
          repos,
          origName: 'Old',
          newName: 'New',
          sourcePatientId: a,
        ),
        throwsA(anything),
      );
      expect(dump(), before);
      expect(kicks, 0);
    },
  );

  test('merge journal failure rolls back merge, codes, config and audit', () {
    final a = patient('Old', '0911', code: '150AB');
    final b = patient('New', '0922', code: '150AB');
    record('r', 'Old', '0911', a);
    db.execute(
      "CREATE TRIGGER fail_merge BEFORE INSERT ON merge_log BEGIN SELECT RAISE(ABORT, 'injected'); END",
    );
    final before = dump();
    final result = mergePatients(repos, from: a, into: b, keptCode: '150AB');
    expect(result.outcome, MergeOutcome.failed);
    expect(dump(), before);
  });

  test('undo journal failure rolls back restoration', () {
    final a = patient('Old', '0911', code: '150AB');
    final b = patient('New', '0922', code: '150AB');
    record('r', 'Old', '0911', a);
    final merged = mergePatients(repos, from: a, into: b, keptCode: '150AB');
    expect(merged.outcome, MergeOutcome.done);
    db.execute(
      "CREATE TRIGGER fail_undo BEFORE UPDATE ON merge_log BEGIN SELECT RAISE(ABORT, 'injected'); END",
    );
    final before = dump();
    expect(
      unmergePatients(repos, mergeId: merged.mergeId!).outcome,
      UnmergeOutcome.failed,
    );
    expect(dump(), before);
  });

  test('flag OFF legacy uncoded rename remains supported', () {
    syncFlags.phoneIdentity = false;
    final a = patient('Old', '0911', code: null);
    record('r', 'Old', '0911', a);
    final res = editPatientCascadeDetailed(
      repos,
      origName: 'Old',
      newName: 'New',
    );
    expect(res.blocked, false);
    expect(res.destinationPatientId, 'New');
    expect(repos.patients.getById('New')!['notes'], 'saved notes');
    expect(repos.records.getById('r')!['patient_id'], 'New');
  });

  test(
    'flag OFF explicit merge names remains supported only for equal valid codes',
    () {
      syncFlags.phoneIdentity = false;
      final a = patient('Old', '0911', code: '150AB');
      patient('New', '0922', code: '150AB');
      record('r', 'Old', '0911', a);
      expect(
        mergePatients(
          repos,
          from: 'Old',
          into: 'New',
          keptCode: '150AB',
        ).outcome,
        MergeOutcome.done,
      );
    },
  );

  test('phone-only success remints registry and keeps code', () {
    final a = patient('Same', '0911');
    record('r', 'Same', '0911', a);
    final res = editPatientCascadeDetailed(
      repos,
      origName: 'Same',
      newName: 'Same',
      sourcePatientId: a,
      phone: '0922',
    );
    expect(res.blocked, false);
    expect(
      res.destinationPatientId,
      patientKeyFor(name: 'Same', phone: '0922'),
    );
    expect(repos.patients.getById(a), isNull);
    expect(
      repos.patients.getById(res.destinationPatientId)!['file_code'],
      '143XJ19',
    );
    expect(repos.records.getById('r')!['patient_id'], res.destinationPatientId);
  });

  test('source ID and wrong sourcePhone do not sweep another patient', () {
    final a = patient('Same', '0911');
    final b = patient('Same', '0922');
    record('a', 'Same', '0911', a);
    record('b', 'Same', '0922', b);
    final before = dump();
    final res = editPatientCascadeDetailed(
      repos,
      origName: 'Same',
      newName: 'New',
      sourcePatientId: a,
      sourcePhone: '0922',
    );
    expect(res.blocked, true);
    expect(dump(), before);
  });

  test('exact linked parent ownership includes phone-less debt/payment', () {
    final a = patient('Same', '0911');
    final b = patient('Same', '0922');
    record('a', 'Same', '0911', a);
    record('b', 'Same', '0922', b);
    repos.debts.upsertLocal({
      'id': 'linked-debt',
      'name': 'Same',
      'recordId': 'a',
      'total_amount': 100,
      'remaining': 70,
      'clinic': 'A',
    });
    repos.records.upsertLocal({
      'id': 'pay',
      'name': 'Same',
      'debtId': 'linked-debt',
      'amount': 30,
      'clinic': 'A',
    });
    final res = editPatientCascadeDetailed(
      repos,
      origName: 'Same',
      newName: 'New',
      sourcePatientId: a,
    );
    expect(res.blocked, false);
    expect(
      repos.debts.getById('linked-debt')!['patient_id'],
      res.destinationPatientId,
    );
    expect(
      repos.records.getById('pay')!['patient_id'],
      res.destinationPatientId,
    );
    expect(repos.records.getById('pay')!['amount'], 30);
    expect(repos.records.getById('b')!['patient_id'], b);
  });

  test('other clinic medical/plan-only usage also retains registry', () {
    final a = patient('Old', '0911');
    record('a', 'Old', '0911', a);
    repos.settings.set('app.config', {
      'patientMedical': {
        'Old|B|0911': {'notes': 'B'},
      },
    });
    TreatmentPlanStore(repos.settings).add('Old', 'B', 'B plan', phone: '0911');
    final res = editPatientCascadeDetailed(
      repos,
      origName: 'Old',
      newName: 'New',
      sourcePatientId: a,
      clinic: 'A',
    );
    expect(res.blocked, false);
    expect(repos.patients.getById(a)!['file_code'], '143XJ19');
    expect(
      repos.patients.getById(res.destinationPatientId)!['file_code'],
      '143XJ19',
    );
    expect((repos.settings.get('app.config') as Map)['patientMedical'], {
      'Old|B|0911': {'notes': 'B'},
    });
  });

  test(
    'ambiguous same-name same-phone configuration blocks exact-ID rename',
    () {
      final a = patient('Same', '0911', id: 'opaque-a');
      patient('Same', '0911', id: 'opaque-b');
      record('a', 'Same', '0911', a);
      repos.settings.set('app.config', {
        'patientMedical': {
          'Same|A|0911': {'notes': 'unknown owner'},
        },
      });
      final before = dump();
      expect(
        editPatientCascadeDetailed(
          repos,
          origName: 'Same',
          newName: 'New',
          sourcePatientId: a,
        ).blocked,
        true,
      );
      expect(dump(), before);
    },
  );

  test('undo removes merge audit only and preserves subsequent edit audit', () {
    final a = patient('Old', '0911', code: '150AB');
    final b = patient('New', '0922', code: '150AB');
    record('r', 'Old', '0911', a);
    final merged = mergePatients(repos, from: a, into: b, keptCode: '150AB');
    expect(merged.outcome, MergeOutcome.done);
    final current = repos.records.getById('r')!;
    final laterAudit = {
      'field': 'amount',
      'old': '143.19',
      'new': '200',
      'at': 9999999999999,
    };
    repos.records.updateLocal('r', {
      'amount': 200,
      '_audit': [...(current['_audit'] as List), laterAudit],
    });
    expect(
      unmergePatients(repos, mergeId: merged.mergeId!).outcome,
      UnmergeOutcome.done,
    );
    expect(repos.records.getById('r')!['_audit'], [laterAudit]);
    expect(repos.records.getById('r')!['amount'], 200);
  });

  test(
    'exact-ID identity no-op is byte-identical and does not kick or stamp rows',
    () {
      final a = patient('Same', '0911');
      for (final table in [
        'records',
        'prosthetics',
        'debts',
        'appointments',
        'xrays',
        'queue',
      ]) {
        final row = <String, Object?>{
          'id': '$table-noop',
          'name': 'Same',
          'patient_name': 'Same',
          'patient_id': a,
          'phone': '0911',
          'clinic': 'A',
        };
        switch (table) {
          case 'records':
            repos.records.upsertLocal(row);
          case 'prosthetics':
            repos.prosthetics.upsertLocal(row);
          case 'debts':
            repos.debts.upsertLocal(row);
          case 'appointments':
            repos.appointments.upsertLocal(row);
          case 'xrays':
            repos.xrays.upsertLocal(row);
          case 'queue':
            repos.queue.upsertLocal(row);
        }
      }
      final before = dump();
      var kicks = 0;
      db.setSyncKicker(() => kicks++);
      final res = editPatientCascadeDetailed(
        repos,
        origName: 'Same',
        newName: 'Same',
        sourcePatientId: a,
      );
      expect(res.blocked, false);
      expect(res.rows, 0);
      expect(res.touched, 0);
      expect(res.fileCodeMoved, false);
      expect(res.destinationPatientId, a);
      expect(dump(), before);
      expect(kicks, 0);
    },
  );

  test(
    'blank clinic falls back to clinic_id for all six linked tables without crossing clinics',
    () {
      final a = patient('Old', '0911');
      void add(String table, String suffix, String clinicId) {
        final row = <String, Object?>{
          'id': '$table-$suffix',
          'name': 'Old',
          'patient_name': 'Old',
          'patient_id': a,
          'phone': '0911',
          'clinic': '',
          'clinic_id': clinicId,
        };
        switch (table) {
          case 'records':
            repos.records.upsertLocal(row);
          case 'prosthetics':
            repos.prosthetics.upsertLocal(row);
          case 'debts':
            repos.debts.upsertLocal(row);
          case 'appointments':
            repos.appointments.upsertLocal(row);
          case 'xrays':
            repos.xrays.upsertLocal(row);
          case 'queue':
            repos.queue.upsertLocal(row);
        }
      }

      for (final table in [
        'records',
        'prosthetics',
        'debts',
        'appointments',
        'xrays',
        'queue',
      ]) {
        add(table, 'a', 'A');
        add(table, 'b', 'B');
      }
      final res = editPatientCascadeDetailed(
        repos,
        origName: 'Old',
        newName: 'New',
        sourcePatientId: a,
        clinic: 'A',
      );
      expect(res.blocked, false);
      expect(res.rows, 6);
      for (final table in [
        'records',
        'prosthetics',
        'debts',
        'appointments',
        'xrays',
        'queue',
      ]) {
        final repo = switch (table) {
          'records' => repos.records,
          'prosthetics' => repos.prosthetics,
          'debts' => repos.debts,
          'appointments' => repos.appointments,
          'xrays' => repos.xrays,
          'queue' => repos.queue,
          _ => throw StateError('unknown table'),
        };
        final moved = repo.getById('$table-a')!;
        final untouched = repo.getById('$table-b')!;
        expect(moved['patient_id'], res.destinationPatientId, reason: table);
        expect(moved['patient_name'] ?? moved['name'], 'New', reason: table);
        expect(untouched['patient_id'], a, reason: table);
        expect(
          untouched['patient_name'] ?? untouched['name'],
          'Old',
          reason: table,
        );
      }
    },
  );

  test(
    'blank registry clinic falls back to clinic_id when deciding whether source remains',
    () {
      final a = patient('Old', '0911');
      repos.patients.updateLocal(a, {'clinic': '', 'clinic_id': 'A'});
      record('a', 'Old', '0911', a);
      final res = editPatientCascadeDetailed(
        repos,
        origName: 'Old',
        newName: 'New',
        sourcePatientId: a,
        clinic: 'A',
      );
      expect(res.blocked, false);
      expect(repos.patients.getById(a), isNull);
      expect(repos.patients.getById(res.destinationPatientId), isNotNull);
    },
  );

  test(
    'equal code merge into no-phone target clears old identity phone and undo restores it',
    () {
      final a = patient('Old', '0911', code: '150AB');
      final b = patient('New', '', code: '150AB');
      record('r', 'Old', '0911', a);
      final merged = mergePatients(repos, from: a, into: b, keptCode: '150AB');
      expect(merged.outcome, MergeOutcome.done);
      expect(repos.records.getById('r')!['phone'], '');
      expect(repos.records.getById('r')!['patient_id'], b);
      expect(
        unmergePatients(repos, mergeId: merged.mergeId!).outcome,
        UnmergeOutcome.done,
      );
      expect(repos.records.getById('r')!['phone'], '0911');
    },
  );
}
