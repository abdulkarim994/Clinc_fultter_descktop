import 'dart:async';

import 'package:dental_clinic_flutter/data/search/patient_search_session.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter/foundation.dart' show FlutterError, FlutterErrorDetails;
import 'package:flutter_test/flutter_test.dart';

PatientSearchRow row(int n, {int bucket = 1, String clinic = 'A'}) =>
    PatientSearchRow(
      id: 'p${n.toString().padLeft(3, '0')}',
      name: 'same name',
      fileCode: 'file-$n',
      clinicId: clinic,
      bucket: bucket,
      sortKey: n.toString().padLeft(3, '0'),
    );

List<String> ids(Iterable<PatientSearchHit> hits) =>
    hits.map((h) => h.id).toList();

class Pages implements UnifiedPatientSearchTransport {
  Pages(this.rows);
  final List<PatientSearchRow> rows;
  final List<PatientSearchCursor?> cursors = [];
  bool fail = false;
  bool repeat = false;
  bool oversized = false;

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) async {
    cursors.add(after);
    if (fail) {
      return const PatientSearchResult.failed(PatientSearchFailure.unreachable);
    }
    final start = after == null || repeat
        ? 0
        : rows.indexWhere(
                (r) => r.id == after.id && r.sortKey == after.sortKey,
              ) +
              1;
    return PatientSearchResult.ok(
      rows.skip(start).take(limit + (oversized ? 1 : 0)).toList(),
    );
  }
}

void main() {
  test('thin directory requests exactly 20 per action, never local history, then global search',
      () async {
    final remote = Pages(List.generate(45, row));
    final limits = <int>[];
    final cursors = <PatientSearchCursor?>[];
    final s = PatientSearchSession(
      transport: () => remote,
      isOnline: () => true,
      directoryEnabled: () => true,
      remoteDirectoryPage: (after, limit, cancellation) async {
        limits.add(limit);
        cursors.add(after);
        final start = after == null ? 0 :
            remote.rows.indexWhere((r) => r.id == after.id) + 1;
        return PatientSearchResult.ok(remote.rows.skip(start).take(limit).toList());
      },
      debounce: Duration.zero,
    );
    addTearDown(s.dispose);
    await s.runNow('');
    expect(s.directoryActive, isTrue);
    expect(ids(s.hits), List.generate(20, (i) => row(i).id));
    expect(limits, [20]);
    expect(cursors.single, isNull);
    s.loadMoreNearEnd(600);
    await Future<void>.delayed(Duration.zero);
    expect(limits, [20]);
    s.loadMoreNearEnd(100);
    s.loadMoreNearEnd(100);
    await Future<void>.delayed(Duration.zero);
    expect(ids(s.hits), List.generate(40, (i) => row(i).id));
    expect(limits, [20, 20]);
    expect(cursors.last?.id, row(19).id);
    await s.loadMore();
    expect(ids(s.hits), List.generate(45, (i) => row(i).id));
    expect(limits, [20, 20, 20]);
    expect(s.hasMore, isFalse);
    await s.runNow('أحمد');
    expect(s.directoryActive, isFalse);
    expect(remote.cursors, [null]);
    expect(limits, [20, 20, 20]);
  });

  test('scoped search uses server-proven rows and never silently falls back',
      () async {
    final old = Pages([row(999, clinic: 'B')]);
    final scoped = Pages(List.generate(45, row));
    var failScoped = false;
    final s = PatientSearchSession(
      transport: () => old,
      isOnline: () => true,
      clinicFilter: () => 'A',
      remoteScopedPage: (query, after, limit, cancellation) async {
        if (failScoped) {
          return const PatientSearchResult.failed(
            PatientSearchFailure.unreachable,
          );
        }
        return scoped.searchPatientsV2(
          query: query, after: after, limit: limit,
        );
      },
      debounce: Duration.zero,
    );
    addTearDown(s.dispose);
    await s.runNow('أحمد');
    expect(ids(s.hits), List.generate(20, (i) => row(i).id));
    await s.loadMore();
    expect(ids(s.hits), List.generate(40, (i) => row(i).id));
    await s.loadMore();
    expect(ids(s.hits), List.generate(45, (i) => row(i).id));
    expect(old.cursors, isEmpty);
    expect(scoped.cursors.length, 3);
    failScoped = true;
    await s.runNow('محمد');
    expect(s.hits, isEmpty);
    expect(s.failure, PatientSearchFailure.unreachable);
    expect(old.cursors, isEmpty);
  });

  test(
    'scroll continuation adds twenty, preserves first page and stops on failure',
    () async {
      final remote = Pages(List.generate(45, row));
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        debounce: Duration.zero,
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      expect(s.hits.length, 20);
      s.loadMoreNearEnd(500);
      await Future<void>.delayed(Duration.zero);
      expect(remote.cursors.length, 1);
      s.loadMoreNearEnd(100);
      s.loadMoreNearEnd(100);
      await Future<void>.delayed(Duration.zero);
      expect(s.hits.length, 40);
      expect(remote.cursors.length, 2);
      expect(ids(s.hits), List.generate(40, (i) => row(i).id));
      remote.fail = true;
      s.loadMoreNearEnd(500);
      s.loadMoreNearEnd(0);
      await Future<void>.delayed(Duration.zero);
      expect(s.failure, PatientSearchFailure.unreachable);
      expect(s.hits.length, 40);
      final count = remote.cursors.length;
      s.loadMoreNearEnd(0);
      await Future<void>.delayed(Duration.zero);
      expect(remote.cursors.length, count);
      remote.fail = false;
      await s.retry();
      expect(s.hits.length, 45);
      expect(s.hasMore, isFalse);
    },
  );

  test('cancellation is synchronous, idempotent and request-local', () async {
    final a = PatientSearchCancellation();
    final b = PatientSearchCancellation();
    a.cancel();
    a.cancel();
    expect(a.isCancelled, isTrue);
    expect(b.isCancelled, isFalse);
    await a.whenCancelled;
  });

  for (final count in [0, 1, 19, 20, 21, 40, 41, 45]) {
    test('thin local-only ordered IDs at $count boundary', () async {
      final data = List.generate(count, row);
      final requests = <PatientSearchCursor?>[];
      final s = PatientSearchSession(
        transport: () => null,
        isOnline: () => false,
        localPageSearch: (_, after, limit) {
          requests.add(after);
          final start = after == null
              ? 0
              : data.indexWhere((r) => r.id == after.id) + 1;
          expect(limit, inInclusiveRange(2, 50));
          return PatientSearchResult.ok(data.skip(start).take(limit).toList());
        },
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      expect(
        ids(s.hits),
        List.generate(count < 20 ? count : 20, (i) => row(i).id),
      );
      var budget = 20;
      while (s.hasMore) {
        await s.loadMore();
        budget += 20;
        expect(
          ids(s.hits),
          List.generate(count < budget ? count : budget, (i) => row(i).id),
        );
      }
      expect(ids(s.hits), List.generate(count, (i) => row(i).id));
      final calls = requests.length;
      await s.loadMore();
      expect(requests.length, calls);
    });
  }

  test('local callback error is not empty success and is retryable', () async {
    var fail = true;
    final s = PatientSearchSession(
      transport: () => null,
      isOnline: () => false,
      localPageSearch: (_, after, limit) {
        if (fail) throw StateError('DB unavailable');
        return PatientSearchResult.ok([row(1)]);
      },
    );
    addTearDown(s.dispose);
    await s.runNow('same');
    expect(s.status, PatientSearchStatus.error);
    fail = false;
    await s.retry();
    expect(ids(s.hits), [row(1).id]);
  });

  test(
    'offline remote failure does not block thin local continuation',
    () async {
      final remote = Pages([]);
      final data = List.generate(45, row);
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => false,
        localPageSearch: (_, after, limit) {
          final start = after == null
              ? 0
              : data.indexWhere((r) => r.id == after.id) + 1;
          return PatientSearchResult.ok(data.skip(start).take(limit).toList());
        },
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      expect(s.failure, PatientSearchFailure.offline);
      expect(ids(s.hits), List.generate(20, (i) => row(i).id));
      s.loadMoreNearEnd(0);
      await Future<void>.delayed(Duration.zero);
      expect(ids(s.hits), List.generate(40, (i) => row(i).id));
      // A second layout notification at the same boundary, even after the
      // synchronous local read finished, must not fetch a second page.
      s.loadMoreNearEnd(0);
      await Future<void>.delayed(Duration.zero);
      expect(ids(s.hits), List.generate(40, (i) => row(i).id));
      s.loadMoreNearEnd(500);
      s.loadMoreNearEnd(0);
      await Future<void>.delayed(Duration.zero);
      expect(ids(s.hits), List.generate(45, (i) => row(i).id));
      expect(s.hasMore, isFalse);
      expect(remote.cursors, isEmpty);
    },
  );

  test(
    'sparse raw pages drain at most four/action then remain reachable',
    () async {
      final remote = Pages(
        List.generate(101, (i) => row(i, clinic: i < 100 ? 'excluded' : 'A')),
      );
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        clinicFilter: () => 'A',
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      expect(remote.cursors.length, 4);
      expect(remote.cursors.map((c) => c?.id), [
        null,
        row(19).id,
        row(39).id,
        row(59).id,
      ]);
      expect(s.hits, isEmpty);
      expect(s.hasMore, isTrue);
      expect(s.status, isNot(PatientSearchStatus.noResults));
      await s.loadMore();
      expect(ids(s.hits), [row(100).id]);
      expect(s.hasMore, isFalse);
    },
  );

  test(
    'same-text scope swap clears retained rows without build-time notify',
    () async {
      var scope = 1;
      var valid = true;
      final remote = Pages([row(1)]);
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        scopeKey: () => scope,
        scopeValid: () => valid,
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      final old = s.token;
      var notifications = 0;
      s.addListener(() => notifications++);
      scope = 2;
      valid = false;
      expect(s.hits, isEmpty);
      expect(s.token, greaterThan(old));
      expect(notifications, 0);
      await Future<void>.value();
      expect(s.hits, isEmpty);
      valid = true;
      s.refreshScope();
      await Future<void>.delayed(Duration.zero);
      expect(ids(s.hits), [row(1).id]);
    },
  );

  test(
    'scoped cancellation rejects suspended results and disposes once',
    () async {
      var scope = 1;
      var disposed = 0;
      final remote = _CancellableGate();
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        scopeKey: () => scope,
        onDispose: () => disposed++,
      );
      final old = s.runNow('same');
      final firstSignal = remote.signals.single;
      scope = 2;
      s.refreshScope();
      expect(firstSignal.isCancelled, isTrue);
      await Future<void>.value();
      expect(remote.signals.length, 2);
      expect(remote.signals.last.isCancelled, isFalse);
      remote.gates.first.complete(PatientSearchResult.ok([row(99)]));
      await old;
      expect(s.hits, isEmpty);
      s.dispose();
      s.dispose();
      expect(disposed, 1);
      expect(remote.signals.last.isCancelled, isTrue);
      remote.gates.last.complete(PatientSearchResult.ok([row(2)]));
      await Future<void>.value();
      expect(s.hits, isEmpty);
    },
  );

  test(
    'reentrant listener supersession cannot dispatch a newer query twice',
    () async {
      final remote = Pages([row(1)]);
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
      );
      addTearDown(s.dispose);
      var changed = false;
      s.addListener(() {
        if (!changed) {
          changed = true;
          unawaited(s.runNow('replacement'));
        }
      });
      await s.runNow('original');
      await Future<void>.value();
      expect(remote.cursors.length, 1);
      expect(s.query, 'replacement');
    },
  );

  test(
    'listener can dispose synchronously without notifier assertion',
    () async {
      final errors = <FlutterErrorDetails>[];
      final previous = FlutterError.onError;
      FlutterError.onError = errors.add;
      addTearDown(() => FlutterError.onError = previous);
      final remote = Pages([row(1)]);
      var disposed = 0;
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        onDispose: () => disposed++,
      );
      s.addListener(s.dispose);
      await s.runNow('same');
      expect(disposed, 1);
      expect(s.hits, isEmpty);
      expect(remote.cursors, isEmpty);
      expect(errors, isEmpty);
    },
  );

  test('inherited nested notification safely disposes an in-flight session',
      () async {
    final errors = <FlutterErrorDetails>[];
    final previous = FlutterError.onError;
    FlutterError.onError = errors.add;
    addTearDown(() => FlutterError.onError = previous);
    final remote = _CancellableGate();
    var disposals = 0;
    final s = _ManualSearchSession(
      transport: () => remote,
      isOnline: () => true,
      onDispose: () => disposals++,
    );
    addTearDown(s.dispose);
    final pending = s.runNow('same');
    final signal = remote.signals.single;
    final oldToken = s.token;
    var notifications = 0;
    s.addListener(() {
      notifications++;
      if (notifications == 1) {
        s.emitChange();
      } else {
        s.dispose();
        expect(signal.isCancelled, isTrue);
        expect(s.token, greaterThan(oldToken));
        s.dispose();
      }
    });
    s.emitChange();
    expect(errors, isEmpty);
    expect(disposals, 1);
    expect(notifications, 2);
    s.emitChange();
    expect(notifications, 2);
    remote.gates.single.complete(PatientSearchResult.ok([row(99)]));
    await pending;
    expect(s.hits, isEmpty);
    expect(disposals, 1);
  });

  test(
    'same canonical identity is replaced, namesakes remain distinct',
    () async {
      final remote = Pages([
        row(1, bucket: 0),
        row(2, bucket: 0),
        row(3, bucket: 3),
      ]);
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        localPageSearch: (_, after, limit) => PatientSearchResult.ok([
          row(0, bucket: 0),
          row(1, bucket: 1),
          row(3, bucket: 1),
        ]),
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      expect(ids(s.hits), [row(0).id, row(1).id, row(2).id, row(3).id]);
      expect(s.hits.map((h) => h.isLocal), [true, false, false, false]);
      expect(s.hits.map((h) => h.fileCode), [
        'file-0',
        'file-1',
        'file-2',
        'file-3',
      ]);
    },
  );

  for (final interleaved in [false, true]) {
    test('two-stream ordered oracle 20/40/60 skew=$interleaved', () async {
      final locals = List.generate(45, (i) => row(interleaved ? i * 2 : i));
      final remotes = [
        ...List.generate(45, (i) => row(interleaved ? i * 2 + 1 : i + 100)),
        row(20), // Same canonical local identity, remote representation wins.
      ]..sort((a, b) => a.sortKey.compareTo(b.sortKey));
      final remote = Pages(remotes);
      var localCalls = 0;
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        localPageSearch: (_, after, limit) {
          localCalls++;
          final start = after == null
              ? 0
              : locals.indexWhere((r) => r.id == after.id) + 1;
          return PatientSearchResult.ok(
            locals.skip(start).take(limit).toList(),
          );
        },
      );
      addTearDown(s.dispose);
      // Independent numeric ordered universe, not session/comparator output.
      final universe = interleaved
          ? List.generate(90, (i) => row(i).id)
          : [
              ...List.generate(45, (i) => row(i).id),
              ...List.generate(45, (i) => row(i + 100).id),
            ];
      await s.runNow('same');
      expect(ids(s.hits), universe.take(20).toList());
      for (final budget in [40, 60]) {
        final calls = localCalls + remote.cursors.length;
        await s.loadMore();
        expect(ids(s.hits), universe.take(budget).toList());
        expect(
          localCalls + remote.cursors.length - calls,
          lessThanOrEqualTo(4),
        );
        expect(s.hits.firstWhere((h) => h.id == row(20).id).isLocal, isFalse);
      }
      if (!interleaved) {
        // The first remote page already contains all 15 remote IDs needed at
        // 60. Reading another before completing the local frontier overfills
        // the remote hidden queue when those speculative hits are displaced.
        expect(remote.cursors.length, 1);
      }
    });
  }

  test('legacy locals share ranked visible budget with server', () async {
    final remote = Pages(List.generate(25, (i) => row(i + 100, bucket: 3)));
    final s = PatientSearchSession(
      transport: () => remote,
      isOnline: () => true,
      localSearch: (_) => List.generate(
        25,
        (i) => PatientSearchHit(
          id: row(i).id,
          name: 'local',
          bucket: 0,
          sortKey: row(i).sortKey,
        ),
      ),
    );
    addTearDown(s.dispose);
    await s.runNow('same');
    expect(ids(s.hits), List.generate(20, (i) => row(i).id));
    expect(s.hasMore, isTrue);
    await s.loadMore();
    expect(ids(s.hits), [
      ...List.generate(25, (i) => row(i).id),
      ...List.generate(15, (i) => row(i + 100).id),
    ]);
  });

  test(
    'failed continuation preserves hits and retries attempted raw cursor',
    () async {
      final remote = Pages(List.generate(45, row));
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      remote.fail = true;
      await s.loadMore();
      expect(ids(s.hits), List.generate(20, (i) => row(i).id));
      expect(s.failure, PatientSearchFailure.unreachable);
      remote.fail = false;
      await s.retry();
      expect(remote.cursors.last?.id, row(19).id);
      expect(ids(s.hits), List.generate(40, (i) => row(i).id));
    },
  );

  test(
    'repeated raw page is explicit failure, not endless continuation',
    () async {
      final remote = Pages(List.generate(45, row))..repeat = true;
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      await s.loadMore();
      expect(s.failure, PatientSearchFailure.unreachable);
      expect(ids(s.hits), List.generate(20, (i) => row(i).id));
      expect(remote.cursors.length, lessThanOrEqualTo(5));
    },
  );

  test(
    'excluded six-page cursor cycle is bounded without cursor history cache',
    () async {
      var requests = 0;
      final s = PatientSearchSession(
        transport: () => null,
        isOnline: () => false,
        clinicFilter: () => 'A',
        localPageSearch: (_, after, limit) {
          requests++;
          final start = after == null
              ? 0
              : (int.parse(after.sortKey) + 1) % 120;
          return PatientSearchResult.ok(
            List.generate(limit, (i) => row(start + i, clinic: 'excluded')),
          );
        },
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      for (var action = 0; action < 4 && s.failure == null; action++) {
        final previous = requests;
        await s.loadMore();
        expect(requests - previous, lessThanOrEqualTo(4));
      }
      expect(s.failure, PatientSearchFailure.unreachable);
      expect(s.hits, isEmpty);
    },
  );

  test(
    'canonical presentation keys cannot collide through embedded separators',
    () async {
      final s = PatientSearchSession(
        transport: () => null,
        isOnline: () => false,
        localPageSearch: (_, after, limit) => const PatientSearchResult.ok([
          PatientSearchRow(
            id: 'a',
            name: 'one',
            clinicId: 'b\u0000c',
            bucket: 0,
            sortKey: 'one',
          ),
          PatientSearchRow(
            id: 'a\u0000b',
            name: 'two',
            clinicId: 'c',
            bucket: 0,
            sortKey: 'two',
          ),
        ]),
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      expect(ids(s.hits), ['a', 'a\u0000b']);
    },
  );

  test(
    'remote projection excludes sparse pages after raw cursor consumption',
    () async {
      final remote = Pages(List.generate(101, (i) => row(i, clinic: 'home')));
      var projected = 0;
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        clinicFilter: () => 'permitted',
        remoteRowProjection: (raw) {
          projected++;
          if (raw.id != row(100).id) return null;
          return PatientSearchRow(
            id: raw.id,
            name: raw.name,
            fileCode: raw.fileCode,
            clinicId: 'permitted',
            bucket: raw.bucket,
            sortKey: raw.sortKey,
          );
        },
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      expect(projected, 80); // Lookahead is never projected/consumed.
      expect(remote.cursors.map((c) => c?.sortKey), [
        null,
        '019',
        '039',
        '059',
      ]);
      expect(s.hits, isEmpty);
      expect(s.hasMore, isTrue);
      await s.loadMore();
      expect(ids(s.hits), [row(100).id]);
      expect(s.hits.single.clinicId, 'permitted');
      expect(projected, 101);
      expect(s.hasMore, isFalse);
    },
  );

  test(
    'remote projection error preserves rows and retries same raw page',
    () async {
      final remote = Pages(List.generate(45, row));
      var fail = false;
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        remoteRowProjection: (raw) {
          if (fail) throw StateError('permit projection unavailable');
          return raw;
        },
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      fail = true;
      await s.loadMore();
      expect(ids(s.hits), List.generate(20, (i) => row(i).id));
      expect(s.failure, PatientSearchFailure.unreachable);
      fail = false;
      await s.retry();
      expect(remote.cursors.last?.id, row(19).id);
      expect(ids(s.hits), List.generate(40, (i) => row(i).id));
    },
  );

  test(
    'projection cannot synthesize identity or rewrite opaque rank keys',
    () async {
      final remote = Pages([row(1)]);
      final s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        remoteRowProjection: (raw) => PatientSearchRow(
          id: 'synthetic-id',
          name: raw.name,
          clinicId: raw.clinicId,
          fileCode: raw.fileCode,
          bucket: raw.bucket,
          sortKey: 'reconstructed-key',
        ),
      );
      addTearDown(s.dispose);
      await s.runNow('same');
      expect(s.hits, isEmpty);
      expect(s.failure, PatientSearchFailure.unreachable);
    },
  );

  for (final local in [false, true]) {
    test(
      'oversized ${local ? 'local' : 'remote'} page fails atomically and retries raw cursor',
      () async {
        final data = List.generate(45, row);
        final remote = Pages(data);
        var oversized = false;
        final localCursors = <PatientSearchCursor?>[];
        final s = PatientSearchSession(
          transport: () => local ? null : remote,
          isOnline: () => true,
          localPageSearch: !local
              ? null
              : (_, after, limit) {
                  localCursors.add(after);
                  final start = after == null
                      ? 0
                      : data.indexWhere((r) => r.id == after.id) + 1;
                  return PatientSearchResult.ok(
                    data.skip(start).take(limit + (oversized ? 1 : 0)).toList(),
                  );
                },
        );
        addTearDown(s.dispose);
        await s.runNow('same');
        oversized = true;
        remote.oversized = true;
        await s.loadMore();
        expect(s.failure, PatientSearchFailure.unreachable);
        expect(ids(s.hits), List.generate(20, (i) => row(i).id));
        oversized = false;
        remote.oversized = false;
        await s.retry();
        expect((local ? localCursors : remote.cursors).last?.id, row(19).id);
        expect(ids(s.hits), List.generate(40, (i) => row(i).id));
      },
    );
  }

  for (final action in ['more', 'query']) {
    test(
      'scope change during $action cannot double initial sparse drain',
      () async {
        var scope = 0;
        var calls = 0;
        final data = List.generate(101, (i) => row(i, clinic: 'excluded'));
        final s = PatientSearchSession(
          transport: () => null,
          isOnline: () => false,
          scopeKey: () => scope,
          clinicFilter: () => 'A',
          debounce: Duration.zero,
          localPageSearch: (_, after, limit) {
            calls++;
            if (scope == 0) return const PatientSearchResult.ok([]);
            final start = after == null
                ? 0
                : data.indexWhere((r) => r.id == after.id) + 1;
            return PatientSearchResult.ok(
              data.skip(start).take(limit).toList(),
            );
          },
        );
        addTearDown(s.dispose);
        await s.runNow('same');
        final previous = calls;
        scope = 1;
        if (action == 'more') {
          await s.loadMore();
        } else {
          s.setQuery('changed');
        }
        await Future<void>.delayed(Duration.zero);
        expect(calls - previous, lessThanOrEqualTo(4));
        expect(s.hasMore, isTrue);
        expect(s.hits, isEmpty);
      },
    );
  }

  test('pageSize outside 1..49 is rejected', () {
    for (final n in [0, -1, 50, 100]) {
      expect(
        () => PatientSearchSession(
          transport: () => null,
          isOnline: () => false,
          pageSize: n,
        ),
        throwsArgumentError,
      );
    }
  });

  test(
    'generation changes before synchronous compatibility cancel hook',
    () async {
      final gate = Completer<PatientSearchResult>();
      final remote = _Gate(gate);
      late PatientSearchSession s;
      int? observed;
      s = PatientSearchSession(
        transport: () => remote,
        isOnline: () => true,
        onCancelInFlight: () => observed = s.token,
      );
      addTearDown(s.dispose);
      final old = s.runNow('old');
      final token = s.token;
      s.setQuery('');
      expect(observed, greaterThan(token));
      gate.complete(const PatientSearchResult.ok([]));
      await old;
      expect(s.hits, isEmpty);
    },
  );
}

class _ManualSearchSession extends PatientSearchSession {
  _ManualSearchSession({
    required super.transport,
    required super.isOnline,
    super.onDispose,
  });

  void emitChange() => notifyListeners();
}

class _Gate implements UnifiedPatientSearchTransport {
  _Gate(this.gate);
  final Completer<PatientSearchResult> gate;

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) => gate.future;
}

class _CancellableGate
    implements
        UnifiedPatientSearchTransport,
        CancellablePatientSearchTransport {
  final signals = <PatientSearchCancellation>[];
  final gates = <Completer<PatientSearchResult>>[];

  @override
  Future<PatientSearchResult> searchPatientsV2Cancellable({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
    required PatientSearchCancellation cancellation,
  }) {
    signals.add(cancellation);
    final gate = Completer<PatientSearchResult>();
    gates.add(gate);
    return gate.future;
  }

  @override
  Future<PatientSearchResult> searchPatientsV2({
    required String query,
    PatientSearchCursor? after,
    int limit = 21,
  }) => throw StateError('must use scoped capability');
}
