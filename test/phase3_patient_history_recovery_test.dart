import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/audit/audit_trail.dart';
import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show PatientHistoryOutcome;
import 'package:dental_clinic_flutter/features/patients/patient_profile_session.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

const _capped = PatientHistoryOutcome(merged: 2000, ok: true, capped: true);
const _offline = PatientHistoryOutcome(merged: 0, ok: false, capped: false);
const _completed = PatientHistoryOutcome(merged: 3, ok: true, capped: false);

PatientProfileSummary _summary() => PatientProfileSummary(
  totals: const PatientReadTotals(),
  analysisTotal: 0,
  visitCount: 0,
  visibleVisitCount: 0,
  headerPhone: '',
  effectiveIdentity: '',
  treatments: [],
);

Future<void> _settle() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.value();
  }
}

void main() {
  late Phase3PatientFixture fixture;
  setUp(() => fixture = Phase3PatientFixture());
  tearDown(() => fixture.dispose());

  void auditWrite() => recordAudit(
    fixture.db,
    action: AuditAction.viewPatient,
    entity: 'patients',
    entityId: 'synthetic-target',
  );

  void membership({bool expired = false, int epoch = 1, DateTime? renewedAt}) {
    fixture.db.execute(
      'INSERT OR REPLACE INTO sync_meta(key, value) VALUES (?, ?)',
      [
        'membership.cache',
        jsonEncode({
          'tenant_id': Phase3PatientFixture.owner,
          'role': 'clinic',
          'active': true,
          'clinics': [Phase3PatientFixture.clinic],
          'lease_days': 1,
          'epoch': epoch,
          'last_renewed_at': expired
              ? '2020-01-01T00:00:00Z'
              : (renewedAt ?? DateTime.now()).toUtc().toIso8601String(),
        }),
      ],
    );
  }

  for (final entry in {
    'capped': _capped,
    'offline': _offline,
    'completed transport only': _completed,
  }.entries) {
    test('history-only preserves ${entry.key} after audit revision', () async {
      membership();
      final history = Completer<PatientHistoryOutcome>();
      var summaries = 0, pages = 0, fetches = 0;
      final originalScope = fixture.scope();
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        originalScope,
        historyOnly: true,
        fetchHistory: () {
          fetches++;
          return history.future;
        },
        readSummary: (_) async {
          summaries++;
          return _summary();
        },
        readPage: (_, _) async {
          pages++;
          return PatientVisitPage(items: [], cursor: null, hasMore: false);
        },
      );
      addTearDown(session.dispose);
      expect(fetches, 0);
      auditWrite();
      expect(
        fixture.repos.patientReads.revision,
        isNot(originalScope.revision),
      );
      session.startHistoryAfterFirstFrame();
      session.startHistoryAfterFirstFrame();
      history.complete(entry.value);
      await _settle();

      expect(session.historyOutcome, same(entry.value));
      expect(session.isHistoryLoading, isFalse);
      expect(session.scope.revision, fixture.repos.patientReads.revision);
      expect(summaries, 0);
      expect(pages, 0);
      expect(fetches, 1);
    });
  }

  test(
    'history-only explicit loads and replacements never read snapshots',
    () async {
      var summaries = 0, pages = 0;
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        historyOnly: true,
        fetchHistory: () async => _completed,
        readSummary: (_) async {
          summaries++;
          return _summary();
        },
        readPage: (_, _) async {
          pages++;
          return PatientVisitPage(items: [], cursor: null, hasMore: false);
        },
      );
      addTearDown(session.dispose);
      await session.loadInitial();
      await session.loadMore();
      auditWrite();
      session.replaceScope(fixture.scope());
      session.replaceScope(fixture.scope(identity: 'p:other'));
      await session.loadInitial();
      expect(summaries, 0);
      expect(pages, 0);
      expect(session.summary, isNull);
      expect(session.items, isEmpty);
      expect(session.loading, isFalse);
    },
  );

  test(
    'snapshot recovery reloads bounded reads without losing source outcome',
    () async {
      final history = Completer<PatientHistoryOutcome>();
      var summaries = 0, pages = 0;
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        fetchHistory: () => history.future,
        readSummary: (_) async {
          summaries++;
          return _summary();
        },
        readPage: (_, _) async {
          pages++;
          return PatientVisitPage(items: [], cursor: null, hasMore: false);
        },
      );
      addTearDown(session.dispose);
      await session.loadInitial();
      session.startHistoryAfterFirstFrame();
      auditWrite();
      history.complete(_offline);
      await _settle();
      expect(session.historyOutcome, same(_offline));
      expect(session.isHistoryLoading, isFalse);
      expect(summaries, 2);
      expect(pages, 2);
    },
  );

  test(
    'same-target replaceScope retains pending and completed history once',
    () async {
      final history = Completer<PatientHistoryOutcome>();
      var fetches = 0;
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        historyOnly: true,
        fetchHistory: () {
          fetches++;
          return history.future;
        },
      );
      addTearDown(session.dispose);
      session.startHistoryAfterFirstFrame();
      auditWrite();
      session.replaceScope(fixture.scope());
      expect(session.isHistoryLoading, isTrue);
      history.complete(_capped);
      await _settle();
      expect(session.historyOutcome, same(_capped));
      auditWrite();
      session.replaceScope(fixture.scope());
      session.startHistoryAfterFirstFrame();
      expect(session.historyOutcome, same(_capped));
      expect(session.isHistoryLoading, isFalse);
      expect(fetches, 1);
    },
  );

  test(
    'snapshot recovery while history is pending retains its completion',
    () async {
      final oldSummary = Completer<PatientProfileSummary>();
      final history = Completer<PatientHistoryOutcome>();
      var summaries = 0;
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        fetchHistory: () => history.future,
        readSummary: (_) =>
            ++summaries == 1 ? oldSummary.future : Future.value(_summary()),
        readPage: (_, _) async =>
            PatientVisitPage(items: [], cursor: null, hasMore: false),
      );
      addTearDown(session.dispose);
      final initial = session.loadInitial();
      session.startHistoryAfterFirstFrame();
      auditWrite();
      oldSummary.complete(_summary());
      await initial;
      await _settle();
      expect(summaries, 2);
      expect(session.isHistoryLoading, isTrue);
      history.complete(_capped);
      await _settle();
      expect(session.historyOutcome, same(_capped));
      expect(session.isHistoryLoading, isFalse);
    },
  );

  test(
    'history error survives unrelated revision without snapshot reads',
    () async {
      final history = Completer<PatientHistoryOutcome>();
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        historyOnly: true,
        fetchHistory: () => history.future,
      );
      addTearDown(session.dispose);
      session.startHistoryAfterFirstFrame();
      auditWrite();
      final error = StateError('offline');
      history.completeError(error);
      await _settle();
      expect(session.historyError, same(error));
      expect(session.historyOutcome, isNull);
      expect(session.isHistoryLoading, isFalse);
    },
  );

  test(
    'same membership lease renewal preserves the pending source result',
    () async {
      membership(renewedAt: DateTime.now().subtract(const Duration(hours: 1)));
      final history = Completer<PatientHistoryOutcome>();
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        historyOnly: true,
        fetchHistory: () => history.future,
      );
      addTearDown(session.dispose);
      session.startHistoryAfterFirstFrame();
      membership();
      session.replaceScope(fixture.scope());
      history.complete(_offline);
      await _settle();
      expect(session.historyOutcome, same(_offline));
      expect(session.isHistoryLoading, isFalse);
    },
  );

  for (final change in [
    'owner',
    'database',
    'target',
    'identity',
    'target round trip',
    'dispose',
    'revoked',
    'expired',
    'membership epoch',
    'clinic removed',
  ]) {
    test('late history is rejected after $change change', () async {
      membership();
      final history = Completer<PatientHistoryOutcome>();
      final session = PatientProfileSession(
        fixture.repos.patientReads,
        fixture.scope(),
        historyOnly: true,
        fetchHistory: () => history.future,
      );
      addTearDown(session.dispose);
      session.startHistoryAfterFirstFrame();
      switch (change) {
        case 'owner':
          fixture.db.setOwnerUid('different-owner');
        case 'database':
          final other = Phase3PatientFixture();
          addTearDown(other.dispose);
          session.replaceScope(other.scope());
        case 'target':
          session.replaceScope(fixture.scope(patientId: 'other-target'));
        case 'identity':
          session.replaceScope(fixture.scope(identity: 'p:different'));
        case 'target round trip':
          session.replaceScope(fixture.scope(patientId: 'other-target'));
          session.replaceScope(fixture.scope());
        case 'dispose':
          session.dispose();
        case 'revoked':
          fixture.db.execute(
            "INSERT INTO sync_meta(key, value) VALUES ('membership.revoked', '1')",
          );
        case 'expired':
          membership(expired: true);
        case 'membership epoch':
          membership(epoch: 2);
        case 'clinic removed':
          fixture.db.execute(
            "UPDATE sync_meta SET value = replace(value, ?, ?) WHERE key = 'membership.cache'",
            [Phase3PatientFixture.clinic, 'Other Clinic'],
          );
      }
      history.complete(_capped);
      await _settle();
      expect(session.historyOutcome, isNull);
      expect(session.historyError, isNull);
      expect(session.isHistoryLoading, isFalse);
      expect(session.summary, isNull);
      expect(session.items, isEmpty);
    });
  }
}
