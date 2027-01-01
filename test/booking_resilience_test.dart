import 'dart:async';

import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/notifications/clinic_delivery_acker.dart';
import 'package:dental_clinic_flutter/features/notifications/booking_receipt_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'helpers/fake_sync_server.dart';
import 'm2b_sync_engine_test.dart' show Device;

class _SlowServer extends FakeSyncServer {
  Completer<void>? gate;
  final started = Completer<void>();
  final writes = <String>[];
  bool dropReply = false;
  @override
  Future<PullPage> pullChanges({
    required int lower,
    int? pageTxid,
    required int pageSeq,
    int? upto,
    required int limit,
  }) async {
    if (gate != null) {
      if (!started.isCompleted) started.complete();
      await gate!.future;
    }
    return super.pullChanges(
      lower: lower,
      pageSeq: pageSeq,
      pageTxid: pageTxid,
      upto: upto,
      limit: limit,
    );
  }

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    final results = await super.applyChanges(ops);
    writes.addAll(ops.map((e) => e.opId));
    if (dropReply) {
      dropReply = false;
      throw TimeoutException('lost reply');
    }
    return results;
  }
}

class _Reads implements BookingAlertsRepository {
  bool offline = true;
  final calls = <String>[];
  final received = <String>[];
  @override
  Future<Set<String>> markReceivedMany(List<String> ids) async {
    if (offline) throw TimeoutException('unavailable');
    received.addAll(ids);
    return ids.toSet();
  }

  @override
  Future<BookingReadReceipt> markRead(String id, int revision) async {
    calls.add('$id-$revision');
    if (offline) throw TimeoutException('offline');
    return BookingReadReceipt(
      eventId: id,
      revision: revision,
      label: '',
      userId: 'actor',
      readAt: DateTime.utc(2027),
    );
  }

  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError();
}

void main() {
  test('receipt survives reopening, remains scoped and stores no names', () {
    final d = Device('checks', FakeSyncServer());
    addTearDown(d.dispose);
    d.db.setOwnerUid('owner');
    const read = BookingAlertEvent(
      eventId: 'ev',
      entity: 'appointments',
      bookingId: 'a',
      clinicId: 'c',
      revision: 1,
      eventSeq: 45,
      status: 'read',
      subject: 'Sensitive subject',
    );
    final cache = BookingReceiptCache('owner', d.db);
    cache.accept({}, [read]);
    final restored = BookingReceiptCache('owner', d.db);
    final snapshot = restored.load('appointments', ['a']);
    expect(snapshot['a']?.isRead, true);
    expect(snapshot['a']?.subject, isNull);
    expect(restored.load('queue_patients', ['a']), isEmpty);
    const cancelled = BookingAlertEvent(
      eventId: 'ev2',
      entity: 'appointments',
      bookingId: 'a',
      clinicId: 'c',
      revision: 2,
      eventSeq: 46,
      status: 'sent',
      bookingStatus: 'cancelled',
    );
    restored.accept(snapshot, [cancelled, read]);
    expect(snapshot['a']?.eventId, 'ev2');
    expect(snapshot['a']?.isRead, false);
    d.db.setOwnerUid('other');
    expect(restored.load('appointments', ['a']), isEmpty);
    expect(
      BookingReceiptCache('other', d.db).load('appointments', ['a']),
      isEmpty,
    );
  });
  test(
    'read survives exit offline and cannot cross account boundaries',
    () async {
      final d = Device('reads', FakeSyncServer());
      addTearDown(d.dispose);
      final repo = _Reads();
      BookingAckQueue open() => BookingAckQueue(
        repo,
        db: d.db,
        uid: 'actor',
        storageKey: 'test.read',
      );
      d.db.setOwnerUid('actor');
      final q = open();
      q.enqueue([
        const BookingAlertEvent(
          eventId: 'e',
          entity: 'appointments',
          bookingId: 'b',
          clinicId: 'c',
          revision: 2,
        ),
      ]);
      await Future<void>.delayed(Duration.zero);
      q.dispose();
      d.db.setOwnerUid('other');
      expect(open().pending, isEmpty);
      repo.offline = false;
      d.db.setOwnerUid('actor');
      final replay = open();
      await Future<void>.delayed(Duration.zero);
      expect(replay.pending, isEmpty);
      expect(repo.calls, ['e-2', 'e-2']);
      replay.dispose();
      expect(open().pending, isEmpty);
    },
  );
  test(
    'late inbox after restart acknowledges only the rendered clinic and version',
    () async {
      final d = Device('delay', FakeSyncServer());
      addTearDown(d.dispose);
      d.db.setOwnerUid('actor');
      final repo = _Reads()..offline = false;
      BookingAckQueue open() =>
          BookingAckQueue(repo, db: d.db, uid: 'actor', storageKey: 'slow');
      final today = getCurrentDate();
      final first = open();
      first.rememberDisplayed({
        first.displayKey('appointments', 'b', 'A', false): 9,
      }, today);
      first.dispose();
      final reopened = open();
      addTearDown(reopened.dispose);
      BookingAlertEvent event(
        String id, {
        String clinic = 'A',
        int seq = 8,
        String status = 'scheduled',
      }) => BookingAlertEvent(
        eventId: id,
        entity: 'appointments',
        bookingId: 'b',
        clinicId: clinic,
        revision: seq,
        bookingDate: today,
        bookingStatus: status,
      );
      expect(
        reopened.resolveDisplayed([
          event('other-clinic', clinic: 'B'),
          event('future', seq: 10),
          event('cancel', status: 'cancelled'),
        ]),
        isEmpty,
      );
      expect(repo.calls, isEmpty);
      expect(reopened.resolveDisplayed([event('seen')]), {'b'});
      await Future<void>.delayed(Duration.zero);
      expect(repo.calls, ['seen-8']);
      expect(reopened.resolveDisplayed([event('seen')]), isEmpty);
      expect(open().resolveDisplayed([event('seen')]), isEmpty);
    },
  );

  test(
    'Windows tray retry across restarts is delivery, never a read',
    () async {
      final d = Device('tray', FakeSyncServer());
      addTearDown(d.dispose);
      d.db.setOwnerUid('actor');
      final repo = _Reads();
      BookingAckQueue open() => BookingAckQueue(
        repo,
        db: d.db,
        uid: 'actor',
        storageKey: 'tray',
        deliveryOnly: true,
      );
      final first = open();
      first.delivered('posted');
      await Future<void>.delayed(Duration.zero);
      first.dispose();
      repo.offline = false;
      final next = open();
      addTearDown(next.dispose);
      await Future<void>.delayed(Duration.zero);
      expect(repo.received, ['posted']);
      expect(repo.calls, isEmpty);
      expect(next.pending, isEmpty);
    },
  );
  for (final lose in [false, true]) {
    test(
      'new booking bypasses a stalled read, lost response = $lose',
      () async {
        syncFlags.resetForTest();
        final s = _SlowServer();
        final d = Device('slow', s);
        final receipt = Completer<void>();
        addTearDown(() async {
          s.gate?.complete();
          await d.engine.stopEngine();
          d.dispose();
          syncFlags.resetForTest();
        });
        await d.sync();
        s.gate = Completer<void>();
        s.dropReply = lose;
        d.engine.startEngine();
        d.ctx.onLedgerReceipt = (entities) {
          if (entities.contains('appointments') && !receipt.isCompleted) {
            receipt.complete();
          }
        };
        unawaited(d.sync());
        await s.started.future.timeout(const Duration(seconds: 2));
        d.repos.appointments.upsertLocal({
          'id': 'new',
          'name': 'test',
          'date': '2027-01-01',
          'clinic': 'A',
        });
        await receipt.future.timeout(const Duration(seconds: 4));
        expect(getPendingCount(d.ctx), 0);
        expect(s.rows['appointments']!.length, 1);
        expect(s.writes.toSet().length, 1);
        expect(s.writes.length, lose ? 2 : 1);
      },
    );
  }
}
