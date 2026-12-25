import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/active_patient_local_reader.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/account_epoch.dart';
import 'package:flutter_test/flutter_test.dart';

const _owner = 'synthetic-owner';
const _clinic = 'clinic-a';
const _patient = 'exact-id';

void main() {
  late LocalDb db;
  late Repositories repos;
  late ActivePatientCache cache;
  var permitted = true;

  setUp(() {
    db = LocalDb.open(':memory:')..setOwnerUid(_owner);
    repos = Repositories(db);
    cache = ActivePatientCache(db);
    permitted = true;
    repos.patients.upsert({
      'id': _patient, 'patient_id': _patient, 'name': 'مريض اختباري',
      'phone': '000', 'file_code': 'synthetic',
      'clinic_id': _clinic, 'notes': 'do-not-project',
      'treatmentPlan': {'secret': 'do-not-project'},
      '_hlc': '1700000000000:1:server', 'server_seq': 1,
    });
  });
  tearDown(() => db.close());

  ActivePatientLocalReader? open({
    bool financeAllowed = true, bool xraysAllowed = true,
    bool reviewNotesAllowed = false,
    String? generation, String clinic = _clinic,
  }) => ActivePatientLocalReader.open(
    db: db, ownerUid: _owner, clinicId: clinic, patientId: _patient,
    generation: generation ??
        (cache.activity(clinicId: clinic, patientId: _patient)?['generation']
            as String? ?? 'missing'),
    isScopeCurrent: () => permitted, financeAllowed: financeAllowed,
    xraysAllowed: xraysAllowed, reviewNotesAllowed: reviewNotesAllowed,
  );

  void visit(String id, {
    String pid = _patient, String? clinic = _clinic,
    String owner = _owner, bool dirty = false,
    String service = 'فحص', String notes = 'do-not-project',
  }) {
    final row = <String, Object?>{
      'id': id, 'patient_id': pid, 'patient_name': 'مريض اختباري',
      'clinic_id': clinic, 'clinic': clinic, 'owner_uid': owner,
      'date': '2026-12-01', 'service': service,
      'amount': 40, 'payment': 'cash', 'notes': notes,
      'medicalDetails': {'secret': 'do-not-project'},
      if (!dirty) 'server_seq': 10,
      if (!dirty) '_hlc': '1700000000000:10:server',
    };
    if (dirty) {
      repos.records.upsertLocal(row);
    } else {
      repos.records.upsert(row);
    }
  }

  test('read-only opening neither activates nor persists a patient', () {
    expect(open(), isNull);
    visit('already-synced');
    expect(open(), isNull);
    expect(cache.listActive(), isEmpty);
  });

  test('actual local commit immediately visible with version and pending flags', () {
    visit('pending', dirty: true);
    final reader = open()!;
    final activity = cache.activity(clinicId: _clinic, patientId: _patient);
    final basic = reader.readBasic()!;
    expect(basic.fields.keys.toSet(), {'name', 'phone', 'file_code'});
    expect(basic.revision.hasLocalAcknowledgement, isTrue);
    final page = reader.readPage(ActiveLocalSection.records)!;
    expect(page.complete, isFalse);
    final pending = page.visibleRows.single;
    expect(pending.id, 'pending');
    expect(pending.fields.keys.toSet(), {'date', 'service', 'amount', 'payment'});
    expect(pending.revision.dirty, isTrue);
    expect(pending.revision.hasLocalAcknowledgement, isFalse);
    expect(pending.revision.hlc, isNotEmpty);
    expect(pending.revision.serverSeq, isNull);
    // A read cannot extend retention or advance any pending server version.
    expect(cache.activity(clinicId: _clinic, patientId: _patient), activity);
    expect(repos.records.getById('pending')?['_dirty'], 1);
  });

  test('review note projection is opt-in, bounded and exact scoped', () {
    visit('active', dirty: true);
    visit('review', service: 'مراجعة', notes: 'synthetic confirmed note');
    visit('long', service: 'مراجعة', notes: List.filled(2001, 'x').join());
    visit('foreign', pid: 'other-patient', service: 'مراجعة', notes: 'foreign private');
    visit('other-clinic', clinic: 'clinic-b', service: 'مراجعة', notes: 'foreign clinic');
    final normal = open()!;
    expect(normal.readPage(ActiveLocalSection.records)!.visibleRows
      .every((row) => !row.fields.containsKey('review_note')), isTrue);
    normal.close();
    final allowed = open(reviewNotesAllowed: true)!;
    final rows = {
      for (final row in allowed.readPage(ActiveLocalSection.records)!.visibleRows)
        row.id: row.fields,
    };
    expect(rows.keys.toSet(), {'active','review','long'});
    expect(rows['active']!.containsKey('review_note'), isFalse);
    expect(rows['review']!['review_note'], 'synthetic confirmed note');
    expect(rows['long']!['review_note'], '${List.filled(2000, 'x').join()}…');
    expect(rows['review']!.containsKey('data'), isFalse);
    expect(rows['review']!.containsKey('medicalDetails'), isFalse);
    permitted = false;
    expect(allowed.readPage(ActiveLocalSection.records), isNull);
  });

  test('bounded exact pages isolate clinic, account and aliases', () {
    visit('active-write', dirty: true);
    for (var i = 0; i < 45; i++) {
      visit('visit-${i.toString().padLeft(2, '0')}');
    }
    // Every decoy has the same visible name, including the foreign account,
    // missing clinic, another exact patient ID, and the legacy name alias.
    for (var i = 0; i < 100; i++) {
      visit('unrelated-$i', pid: 'other-$i');
    }
    visit('other-clinic', clinic: 'clinic-b');
    visit('no-clinic', clinic: null);
    visit('foreign', owner: 'foreign-owner');
    visit('alias', pid: 'مريض اختباري');
    final reader = open()!;
    final ids = <String>[];
    ActiveLocalCursor? cursor;
    do {
      final page = reader.readPage(ActiveLocalSection.records, cursor: cursor)!;
      expect(page.rows.length, lessThanOrEqualTo(20));
      expect(page.complete, isFalse);
      ids.addAll(page.rows.map((row) => row.id));
      cursor = page.next;
    } while (cursor != null);
    expect(ids, hasLength(46));
    expect(ids.toSet(), hasLength(46));
    expect(ids, everyElement(anyOf('active-write', startsWith('visit-'))));
    expect(() => reader.readPage(ActiveLocalSection.records, limit: 21),
        throwsArgumentError);
  });

  test('pending tombstones stay in page but cannot display stale payload', () {
    visit('dirty', dirty: true);
    visit('removed');
    repos.records.delete('removed');
    final page = open()!.readPage(ActiveLocalSection.records)!;
    final tombstone = page.rows.singleWhere((row) => row.id == 'removed');
    expect(tombstone.revision.deleted, isTrue);
    expect(tombstone.revision.dirty, isTrue);
    expect(tombstone.fields, isEmpty);
    expect(page.visibleRows.map((row) => row.id), ['dirty']);
    expect(repos.records.getByIdIncludingDeleted('removed')?['_dirty'], 1);
  });

  test('permission scope, owner and generation invalidate existing reader', () {
    visit('dirty', dirty: true);
    final reader = open()!;
    final first = reader.readPage(ActiveLocalSection.records, limit: 1)!;
    expect(first.next, isNotNull);
    final other = open()!;
    expect(() => other.readPage(ActiveLocalSection.records, cursor: first.next),
        throwsArgumentError);
    expect(() => reader.readPage(ActiveLocalSection.appointments,
        cursor: first.next), throwsArgumentError);

    permitted = false;
    expect(reader.readBasic(), isNull);
    expect(reader.readPage(ActiveLocalSection.records), isNull);
    permitted = true;
    expect(reader.readBasic(), isNull, reason: 'revoked reader cannot revive');
    final ownerReader = open()!;
    db.setOwnerUid('other-owner');
    expect(ownerReader.readBasic(), isNull);
    db.setOwnerUid(_owner);
    expect(ownerReader.readBasic(), isNull);
    final generationReader = open()!;
    db.execute('UPDATE active_patient_cache_activity SET generation = ?',
        ['changed']);
    expect(generationReader.readPage(ActiveLocalSection.records), isNull);

    final updated = open()!;
    db.execute('UPDATE patients SET clinic_id = ? WHERE id = ?',
        ['another-clinic', _patient]);
    expect(updated.readBasic(), isNull);
    expect(updated.readPage(ActiveLocalSection.records), isNull);
    expect(open(), isNull);
  });

  test('account epoch and route close permanently stale the reader', () {
    visit('dirty', dirty: true);
    final reader = open()!;
    bumpAccountEpoch();
    expect(reader.readBasic(), isNull);
    final second = open()!;
    second.close();
    expect(second.readPage(ActiveLocalSection.records), isNull);
  });

  test('financial and attachment permissions fail closed', () {
    visit('dirty', dirty: true);
    final reader = open(financeAllowed: false, xraysAllowed: false)!;
    final record = reader.readPage(ActiveLocalSection.records)!.visibleRows.single;
    expect(record.fields.keys.toSet(), {'date', 'service'});
    expect(reader.readPage(ActiveLocalSection.debts), isNull);
    expect(reader.readPage(ActiveLocalSection.xrays), isNull);
    expect(reader.readPage(ActiveLocalSection.appointments)!.rows, isEmpty);
  });
}
