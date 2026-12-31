import 'package:dental_clinic_flutter/features/appointments/booking_identity.dart';
import 'package:dental_clinic_flutter/features/records/home_logic.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/fake_sync_server.dart';
import 'm2b_sync_engine_test.dart' show Device;

class _Server extends FakeSyncServer {
  static const instant = '2026-12-31T10:40:01.511Z';
  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    for (final op in ops.where((o) => o.entity == 'expenses')) {
      op.row.remove('ledgerPending');
      op.row.addAll({
        'ledgerUtc': instant,
        'ledgerOffset': 120,
        'created_at': instant,
      });
    }
    final acks = await super.applyChanges(ops);
    return [
      for (final ack in acks)
        if (ack.id == 'cost')
          ApplyAck(
            opId: ack.opId,
            id: ack.id,
            applied: ack.applied,
            appliedHlc: ack.appliedHlc,
            serverSeq: ack.serverSeq,
            ledgerUtc: instant,
            ledgerOffset: 120,
          )
        else
          ack,
    ];
  }
}

void main() {
  late Device a, b;
  late _Server api;
  setUp(() {
    api = _Server();
    a = Device('a', api);
    b = Device('b', api);
    a.db.setOwnerUid('a');
    b.db.setOwnerUid('a');
  });
  tearDown(() {
    a.dispose();
    b.dispose();
  });
  test(
    'creation clock survives edit, second device and empty cache refill',
    () async {
      final stamped = <String>{};
      a.ctx.onLedgerReceipt = stamped.addAll;
      final expenses = a.repos.expenses;
      String clock(Device d) => ledgerTimeLabel(
        ledgerCreationTime(d.repos.expenses.getById('cost')!),
      );
      expenses.upsertLocal({
        'id': 'cost',
        'amount': 99.99,
        'date': '2026-12-31',
        'title': 'expense',
      });
      expect(clock(a), '—');
      await a.sync();
      expect(stamped, contains('expenses'));
      expect(clock(a), '12:40');
      await b.sync();
      expect(clock(b), '12:40');
      b.repos.expenses.updateLocal('cost', {'title': 'after'});
      expect(clock(b), '12:40');
      await b.sync();
      await a.sync();
      expect(clock(a), '12:40');
      final c = Device('new', api);
      addTearDown(c.dispose);
      c.db.setOwnerUid('a');
      await c.sync();
      expect(clock(c), '12:40');
      expect(c.repos.expenses.getById('cost')!['title'], 'after');
    },
  );
  test('UTC and centre offset, never a modification time', () {
    expect(
      ledgerTimeLabel(
        ledgerCreationTime({'created_at': '2026-12-31 10:53:00', '_mod': 123}),
      ),
      '12:53',
    );
    expect(
      ledgerTimeLabel(
        ledgerCreationTime({
          'ledgerUtc': _Server.instant,
          'ledgerOffset': -210,
        }),
      ),
      '07:10',
    );
    expect(ledgerCreationTime({'_mod': 123}), 0);
  });
  for (final queue in [true, false]) {
    test(
      'free booking stays detached until explicit registration queue=$queue',
      () async {
        final source = queue ? a.repos.queue : a.repos.appointments;
        final dest = queue ? b.repos.queue : b.repos.appointments;
        source.upsertLocal({
          'id': 'appt',
          if (queue) 'patient_name': 'Hana' else 'name': 'Hana',
          'phone': '0911111111',
          'clinic': 'one',
          'date': '2026-12-31',
          ...bookingLink(''),
        });
        final row = source.getById('appt')!;
        expect(row['patient_id'], '');
        await a.sync();
        await b.sync();
        expect(dest.getById('appt')!['patient_id'], '');
        expect(b.repos.patients.getAll(), isEmpty);
        final pid = registerBooking(
          b.repos,
          dest.getById('appt')!,
          queue: queue,
        );
        expect(
          () => registerBooking(b.repos, row, queue: queue),
          throwsStateError,
        );
        await b.sync();
        await a.sync();
        expect(source.getById('appt')!['patient_id'], pid);
        expect(a.repos.patients.getAll().single['id'], pid);
        expect(selectedRegistryId(a.repos, 'Hana'), pid);
        expect(a.repos.records.getAll(), isEmpty);
      },
    );
  }
}
