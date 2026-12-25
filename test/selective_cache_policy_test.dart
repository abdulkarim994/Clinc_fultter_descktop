import 'package:dental_clinic_flutter/data/sync/selective_cache_policy.dart';
import 'package:flutter_test/flutter_test.dart';

final now = DateTime.utc(2026, 12, 25, 12);
final old = now.subtract(const Duration(days: 30));
const patient = (
  owner: 'owner',
  clinic: 'clinic',
  entity: 'patients',
  id: 'patient',
  serverSeq: 1,
  hlc: 'revision-1',
  deleted: false,
);
const visit = (
  owner: 'owner',
  clinic: 'clinic',
  entity: 'records',
  id: 'visit',
  serverSeq: 2,
  hlc: 'revision-2',
  deleted: false,
);

PatientCacheSnapshot snapshot({
  String owner = 'owner',
  String clinic = 'clinic',
  String patientId = 'patient',
  int epoch = 7,
  String generation = 'g1',
  DateTime? mutation,
  bool unknownMutation = false,
  bool complete = true,
  Set<CacheProtection> protections = const {},
  List<CacheRowRevision> rows = const [patient, visit],
}) =>
    PatientCacheSnapshot(
      owner: owner,
      clinic: clinic,
      patientId: patientId,
      accountEpoch: epoch,
      generation: generation,
      lastMutation: unknownMutation ? null : mutation ?? old,
      inventoryComplete: complete,
      protections: protections,
      rows: rows,
    );

CacheEligibility eligible(
  PatientCacheSnapshot s, {
  bool online = true,
  bool idle = true,
  String? owner = 'owner',
  String? clinic = 'clinic',
  int epoch = 7,
}) =>
    evaluateCacheCandidate(
      s,
      owner: owner,
      clinic: clinic,
      accountEpoch: epoch,
      now: now,
      online: online,
      idle: idle,
    );

CacheEligibility verified(
  List<CacheRowRevision>? proof, {
  PatientCacheSnapshot? before,
  PatientCacheSnapshot? current,
}) =>
    verifyCacheCandidate(
      before: before ?? snapshot(),
      current: current ?? snapshot(),
      exactServerRows: proof,
      owner: 'owner',
      clinic: 'clinic',
      accountEpoch: 7,
      now: now,
      online: true,
      idle: true,
    );

void main() {
  test('daily schedule is inclusive, conservative after clock rollback', () {
    expect(selectiveCacheCheckDue(now, null), isTrue);
    expect(selectiveCacheCheckDue(now, now.subtract(const Duration(hours: 24))),
        isTrue);
    expect(selectiveCacheCheckDue(now, now.subtract(const Duration(hours: 23))),
        isFalse);
    expect(selectiveCacheCheckDue(now, now.add(const Duration(minutes: 1))),
        isFalse);
  });

  test('30 days from committed mutation; unknown/future never eligible', () {
    expect(eligible(snapshot()), CacheEligibility.candidate);
    expect(eligible(snapshot(mutation: now.subtract(const Duration(days: 29)))),
        CacheEligibility.recentMutation);
    expect(eligible(snapshot(unknownMutation: true)),
        CacheEligibility.unknownMutation);
    expect(eligible(snapshot(mutation: now.add(const Duration(seconds: 1)))),
        CacheEligibility.unknownMutation);
  });

  test('budget cannot bypass protections or mutation age', () {
    expect(selectiveCacheBytesOverTarget(selectiveCacheTargetBytes), 0);
    expect(selectiveCacheBytesOverTarget(selectiveCacheTargetBytes + 2), 2);
    for (final flag in CacheProtection.values) {
      expect(eligible(snapshot(protections: {flag})),
          CacheEligibility.protected, reason: flag.name);
    }
    expect(eligible(snapshot(complete: false)), CacheEligibility.protected);
  });

  test('account, explicit row ownership, epoch, network and idle checks', () {
    expect(eligible(snapshot(), clinic: null), CacheEligibility.wrongOwner);
    expect(eligible(snapshot(), clinic: 'other'), CacheEligibility.wrongOwner);
    expect(eligible(snapshot(), owner: null), CacheEligibility.wrongOwner);
    expect(eligible(snapshot(), epoch: 8), CacheEligibility.wrongOwner);
    expect(eligible(snapshot(owner: 'other')), CacheEligibility.wrongOwner);
    expect(eligible(snapshot(), online: false), CacheEligibility.unavailable);
    expect(eligible(snapshot(), idle: false), CacheEligibility.unavailable);
  });

  test('a missing revision or duplicate inventory row is unsafe', () {
    expect(eligible(snapshot(rows: const [])), CacheEligibility.incompleteRevision);
    expect(eligible(snapshot(rows: const [patient, patient])),
        CacheEligibility.incompleteRevision);
    expect(eligible(snapshot(rows: [(
      owner: '',
      clinic: 'clinic', entity: 'records', id: 'visit', serverSeq: 0,
      hlc: '', deleted: false,
    )])), CacheEligibility.incompleteRevision);
  });

  test('complete explicit exact owner and revision proof passes preflight', () {
    expect(verified([visit, patient]), CacheEligibility.candidate);
  });

  test('missing, duplicate, stale, deleted, extra and wrong scope proofs fail', () {
    CacheRowRevision wrongVisit({
      String owner = 'owner',
      String clinic = 'clinic',
      int serverSeq = 2,
      String hlc = 'revision-2',
      bool deleted = false,
    }) =>
        (
          owner: owner,
          clinic: clinic,
          entity: 'records',
          id: 'visit',
          serverSeq: serverSeq,
          hlc: hlc,
          deleted: deleted,
        );
    for (final proof in <List<CacheRowRevision>?>[
      null,
      [],
      [patient],
      [patient, patient],
      [patient, visit, visit],
      [patient, wrongVisit(serverSeq: 1)],
      [patient, wrongVisit(hlc: 'other-hlc')],
      [patient, wrongVisit(deleted: true)],
      [patient, wrongVisit(owner: 'other')],
      [patient, wrongVisit(clinic: 'other')],
    ]) {
      expect(verified(proof), CacheEligibility.unconfirmedRemotely);
    }
  });

  test('a new mutation, protection or revision while fetching invalidates proof', () {
    expect(verified([patient, visit], current: snapshot(mutation: now)),
        CacheEligibility.recentMutation);
    expect(verified([patient, visit], current: snapshot(protections: {CacheProtection.open})),
        CacheEligibility.protected);
    expect(verified([patient, visit], current: snapshot(rows: [patient])),
        CacheEligibility.changedLocally);
    expect(verified([patient, visit], current: snapshot(patientId: 'other')),
        CacheEligibility.changedLocally);
    expect(verified([patient, visit], current: snapshot(generation: 'g2')),
        CacheEligibility.changedLocally);
    expect(verified([patient, visit], current: snapshot(epoch: 8)),
        CacheEligibility.wrongOwner);
  });
}
