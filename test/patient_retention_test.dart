import 'package:dental_clinic_flutter/data/sync/patient_retention.dart';
import 'package:dental_clinic_flutter/data/sync/space_maintenance.dart';
import 'package:dental_clinic_flutter/data/sync/local_window.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/finance/money_snapshots.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

void main() {
  late Phase3PatientFixture f;
  setUp(() => f = Phase3PatientFixture());
  tearDown(() => f.dispose());
  final today = DateTime(2027, 1, 21);
  LocalWindowEvictor service() => LocalWindowEvictor(
    f.repos,
    snapshots: MoneySnapshotPortAdapter.factoryFor(f.repos),
    config: () => {'localWindow': true},
    lastSyncOk: () => true,
    pendingPush: () => 0,
    fullHistory: () => true,
    canRestore: () => true,
    windowMonths: 1,
    now: () => today,
    bootAt: today.subtract(const Duration(minutes: 20)),
  );
  void insert(String id, {int dirty = 0, int seq = 20}) {
    f.insert(
      'records',
      id,
      {'patient_id': id, 'name': 'ليلى'},
      columns: {
        'patient_id': id,
        'clinic': 'A',
        'date': '2024-03-15',
        '_dirty': dirty,
        'server_seq': seq,
      },
    );
  }

  test(
    'a clean reread renews exactly 24 hours, even in a complete month',
    () async {
      final row = PullRow(
        entity: 'records',
        id: 'view',
        payload: const {},
        deleted: false,
        serverSeq: 20,
        txid: 1,
      );
      final tag = HistoryCopies.capture(f.db, [row])!;
      insert('view');
      tag.mark(f.db, now: today.subtract(const Duration(days: 2)));
      HistoryCopies.capture(f.db, [
        row,
      ])!.mark(f.db, now: today.subtract(const Duration(hours: 23)));
      expect(expiredCopies(f.db, 'records', '2024-03', today), isEmpty);
      expect(
        expiredCopies(
          f.db,
          'records',
          '2024-03',
          today.add(const Duration(hours: 1)),
        ),
        {'view'},
      );
      insert('other');
      final report = await service().onIdle();
      expect(report.deleted['records'], 1, reason: report.stopped);
      expect(f.repos.records.getById('view'), isNotNull);
      expect(f.repos.records.getById('other'), isNull);
    },
  );

  test(
    'write through local repository retains the exact patient and pins expire by calendar month',
    () {
      f.repos.patients.upsertLocal({'id': 'A', 'name': 'ليلى'});
      f.repos.records.upsertLocal({
        'id': 'r',
        'patient_id': 'B',
        'name': 'ليلى',
        'date': '2024-03-15',
        'clinic': 'A',
      });
      expect(editedPatients(f.db, '2000-01'), {'A', 'B'});
      expect(editedPatients(f.db, '2999-01'), isEmpty);
      expect(f.repos.records.getById('r')!['_dirty'], 1);
    },
  );
  test(
    'evict only known clean read copies, preserve edits, previous rows, and changed sequences',
    () async {
      final serviceUnderTest = service();
      expect(serviceUnderTest.windowStart(), '2026-12');
      insert('preexisting');
      const ids = ['cold', 'preexisting', 'changed', 'dirty', 'edited'];
      final copies = HistoryCopies.capture(f.db, [
        for (final id in ids)
          PullRow(
            entity: 'records',
            id: id,
            payload: const {},
            deleted: false,
            serverSeq: 20,
            txid: 1,
          ),
      ])!;
      for (final id in ids.where((id) => id != 'preexisting')) {
        insert(id);
      }
      copies.mark(f.db, now: today.subtract(const Duration(days: 3)));
      expect(
        expiredCopies(
          f.db,
          'records',
          '2024-03',
          today.subtract(const Duration(hours: 60)),
        ),
        isEmpty,
      );
      f.db.execute("UPDATE records SET server_seq=21 WHERE id='changed'");
      f.db.execute("UPDATE records SET _dirty=1 WHERE id='dirty'");
      retainPatientEdit(f.db, 'patients', {'id': 'edited'}, now: today);
      f.db.transaction(
        () =>
            addEvictedIndexInTx(f.db, [(entity: 'records', month: '2024-03')]),
      );
      final report = await serviceUnderTest.onIdle();
      expect(report.snapshotsBuilt, 0);
      expect(report.deleted['records'], 1, reason: report.stopped);
      expect(f.repos.records.getById('cold'), isNull);
      for (final id in ids.skip(1)) {
        expect(f.repos.records.getById(id), isNotNull);
      }
      expect(
        evictedIndex(f.db),
        contains((entity: 'records', month: '2024-03')),
      );
      expect((await serviceUnderTest.onIdle()).deleted['records'] ?? 0, 0);
    },
  );
}
