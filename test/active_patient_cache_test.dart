import 'dart:io';

import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/records_repository.dart';
import 'package:dental_clinic_flutter/data/repositories/patients_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late ActivePatientCache cache;
  late RecordsRepository records;
  late String path;

  const visit = <String, Object?>{
    'id': 'visit-1',
    'patient_id': 'patient-1',
    'patient_name': 'مريض اختبار',
    'clinic': 'clinic-a',
    'date': '2026-12-25',
    'amount': 20,
  };

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('patient_activity_test');
    path = p.join(tmp.path, 'clinic.db');
    db = LocalDb.open(path)..setOwnerUid('owner-a');
    cache = ActivePatientCache(db);
    records = RecordsRepository(db);
  });

  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  Row? activity() =>
      cache.activity(clinicId: 'clinic-a', patientId: 'patient-1');

  test('server writes, reads, viewing and requeue never activate a profile', () {
    records.upsert(visit);
    expect(records.getById('visit-1'), isNotNull);
    cache.recordView(clinicId: 'clinic-a', patientId: 'patient-1');
    expect(activity(), isNull);
    records.markDirty('visit-1');
    expect(activity(), isNull);
    records.upsertLocal(records.getById('visit-1')!);
    expect(activity(), isNull);
  });

  test('actual edit activates, commits before sync kick and survives reopening', () {
    var kicks = 0;
    db.setSyncKicker(() {
      expect(db.isInTransaction, isFalse);
      expect(activity(), isNotNull);
      expect(records.getById('visit-1')?['_dirty'], 1);
      kicks++;
    });
    records.upsert(visit);
    records.updateLocal('visit-1', {'amount': 25});
    expect(kicks, 1);
    final first = activity()!;
    final mutation = first['last_mutation_ms'] as int;
    cache.recordView(
      clinicId: 'clinic-a', patientId: 'patient-1', atMs: mutation + 1000,
    );
    expect(activity()?['last_mutation_ms'], mutation);
    expect(activity()?['last_view_ms'], mutation + 1000);
    db.close();
    db = LocalDb.open(path)..setOwnerUid('owner-a');
    cache = ActivePatientCache(db);
    records = RecordsRepository(db);
    expect(activity()?['generation'], first['generation']);
    expect(activity()?['last_view_ms'], mutation + 1000);
    db.setOwnerUid('owner-b');
    expect(cache.listActive(), isEmpty);
    expect(activity(), isNull);
  });

  test('failed combined write rolls back both row and marker and never kicks', () {
    var kicks = 0;
    db.setSyncKicker(() => kicks++);
    expect(() => db.transaction(() {
      records.upsertLocal(visit);
      expect(activity(), isNotNull);
      throw StateError('cancel transaction');
    }), throwsStateError);
    expect(activity(), isNull);
    expect(records.getById('visit-1'), isNull);
    expect(kicks, 0);
  });

  test('registry mutation uses exact primary id, not legacy alias', () {
    final patients = PatientsRepository(db);
    patients.upsertLocal({
      'id': 'registry-opaque-id',
      'name': 'اختبار',
      'patient_id': 'legacy-alias',
      'clinic_id': 'clinic-a',
    });
    expect(cache.isActive(
        clinicId: 'clinic-a', patientId: 'registry-opaque-id'), isTrue);
    expect(cache.isActive(
        clinicId: 'clinic-a', patientId: 'legacy-alias'), isFalse);
  });

  test('delete of known visit is an actual mutation; unknown delete is not', () {
    records.delete('missing');
    expect(cache.listActive(), isEmpty);
    records.upsert(visit);
    records.delete('visit-1');
    expect(activity(), isNotNull);
    expect(records.getById('visit-1'), isNull);
    expect(records.getByIdIncludingDeleted('visit-1')?['_dirty'], 1);
  });
}
