import 'dart:async';
import 'dart:convert';

import 'package:dental_clinic_flutter/data/repositories/patient_read_repository.dart'
    show PatientReadScope;
import 'package:dental_clinic_flutter/data/repositories/repositories.dart'
    show Repositories;
import 'package:dental_clinic_flutter/features/patients/patient_profile_export_guard.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

const _target = 'synthetic-target/clinic-a/identity-a';

void _membership(
  Phase3PatientFixture fixture, {
  List<String> clinics = const [Phase3PatientFixture.clinic],
  bool active = true,
  DateTime? renewed,
}) {
  fixture.db.execute(
    'INSERT OR REPLACE INTO sync_meta(key, value) VALUES (?, ?)',
    [
      'membership.cache',
      jsonEncode({
        'tenant_id': Phase3PatientFixture.owner,
        'role': 'clinic',
        'active': active,
        'clinics': clinics,
        'lease_days': 7,
        'last_renewed_at': (renewed ?? DateTime.now())
            .toUtc()
            .toIso8601String(),
      }),
    ],
  );
}

Phase3PatientFixture _fixture() {
  final fixture = Phase3PatientFixture();
  fixture.repos.patients.upsert({
    'id': 'synthetic-target',
    'name': Phase3PatientFixture.name,
  });
  _membership(fixture);
  return fixture;
}

PatientReadScope _changedScope(
  PatientReadScope scope, {
  String? ownerUid,
  String? patientId,
  String? name,
  String? clinic,
  String? identity,
  Object? revision,
}) => PatientReadScope(
  databaseIdentity: scope.databaseIdentity,
  ownerUid: ownerUid ?? scope.ownerUid,
  patientId: patientId ?? scope.patientId,
  name: name ?? scope.name,
  clinic: clinic ?? scope.clinic,
  identity: identity ?? scope.identity,
  revision: revision ?? scope.revision,
);

/// Deterministic helper-boundary harness, NOT the patient screen/PDF pipeline.
/// Mutable inputs intentionally model reading current providers after an await.
class _SuspendedExport {
  _SuspendedExport(this.repositories, this.scope);

  Repositories repositories;
  PatientReadScope? scope;
  String targetKey = _target;
  bool permitted = true;
  final resume = Completer<void>();
  var exported = 0;

  Future<void> run() async {
    final fence = PatientProfileExportFence(
      repositories: repositories,
      scope: scope!,
      targetKey: targetKey,
    );
    await resume.future;
    if (fence.permits(
      repositories: repositories,
      scope: scope,
      targetKey: targetKey,
      permitted: permitted,
    )) {
      exported++;
    }
  }

  Future<void> finish(Future<void> pending) async {
    expect(exported, 0, reason: 'export remains suspended before release');
    resume.complete();
    await pending;
  }
}

void main() {
  late Phase3PatientFixture fixture;

  setUp(() => fixture = _fixture());
  tearDown(() => fixture.dispose());

  test('unchanged current scope permits suspended helper completion', () async {
    final request = _SuspendedExport(fixture.repos, fixture.scope());
    final pending = request.run();
    // The screen derives a new scope after awaiting; value equality, not scope
    // instance identity, must permit an unchanged snapshot.
    request.scope = fixture.scope();
    await request.finish(pending);
    expect(request.exported, 1);
  });

  test(
    'DB replacement with equal revision blocks suspended completion',
    () async {
      final replacement = _fixture();
      addTearDown(replacement.dispose);
      expect(replacement.scope().revision, fixture.scope().revision);
      expect(
        identical(
          replacement.scope().databaseIdentity,
          fixture.scope().databaseIdentity,
        ),
        isFalse,
      );
      final request = _SuspendedExport(fixture.repos, fixture.scope());
      final pending = request.run();
      request.repositories = replacement.repos;
      request.scope = replacement.scope();
      await request.finish(pending);
      expect(request.exported, 0);
    },
  );

  test(
    'new repository facade on same DB blocks suspended completion',
    () async {
      final request = _SuspendedExport(fixture.repos, fixture.scope());
      final pending = request.run();
      request.repositories = Repositories(fixture.db);
      await request.finish(pending);
      expect(request.exported, 0);
    },
  );

  test('owner change blocks suspended completion with stale scope', () async {
    final request = _SuspendedExport(fixture.repos, fixture.scope());
    final pending = request.run();
    fixture.db.setOwnerUid('another-owner');
    await request.finish(pending);
    expect(request.exported, 0);
  });

  test('clinic revocation blocks suspended completion', () async {
    final request = _SuspendedExport(fixture.repos, fixture.scope());
    final pending = request.run();
    _membership(fixture, clinics: const []);
    request.scope = fixture.scope();
    await request.finish(pending);
    expect(request.exported, 0);
  });

  test('global membership revocation blocks suspended completion', () async {
    final request = _SuspendedExport(fixture.repos, fixture.scope());
    final pending = request.run();
    fixture.db.execute(
      'INSERT OR REPLACE INTO sync_meta(key, value) VALUES (?, ?)',
      ['membership.revoked', '1'],
    );
    await request.finish(pending);
    expect(request.exported, 0);
  });

  test(
    'revision change blocks completion even with freshly derived scope',
    () async {
      final request = _SuspendedExport(fixture.repos, fixture.scope());
      final pending = request.run();
      fixture.db.execute('INSERT INTO sync_meta(key, value) VALUES (?, ?)', [
        'export-test-revision',
        'changed',
      ]);
      request.scope = fixture.scope();
      await request.finish(pending);
      expect(request.exported, 0);
    },
  );

  test('target change blocks suspended completion', () async {
    final request = _SuspendedExport(fixture.repos, fixture.scope());
    final pending = request.run();
    request.targetKey = 'another-target';
    await request.finish(pending);
    expect(request.exported, 0);
  });

  test('current print permission false blocks suspended completion', () async {
    final request = _SuspendedExport(fixture.repos, fixture.scope());
    final pending = request.run();
    request.permitted = false;
    await request.finish(pending);
    expect(request.exported, 0);
  });

  test('assignment hold blocks an export already in progress', () async {
    final request = _SuspendedExport(fixture.repos, fixture.scope());
    final pending = request.run();
    fixture.db.execute(
      "INSERT OR REPLACE INTO sync_meta(key,value) VALUES ('membership.scope_hold','1')",
    );
    await request.finish(pending);
    expect(request.exported, 0);
  });

  test('lost current scope blocks suspended completion', () async {
    final request = _SuspendedExport(fixture.repos, fixture.scope());
    final pending = request.run();
    request.scope = null;
    await request.finish(pending);
    expect(request.exported, 0);
  });

  test('expired lease fails live validation with unchanged revision', () async {
    _membership(
      fixture,
      renewed: DateTime.now().subtract(const Duration(days: 8)),
    );
    final scope = fixture.scope();
    final request = _SuspendedExport(fixture.repos, scope);
    final pending = request.run();
    expect(fixture.scope().revision, scope.revision);
    await request.finish(pending);
    expect(request.exported, 0);
  });

  test('unpermitted clinic fails live validation at equal revision', () {
    _membership(fixture, clinics: const [Phase3PatientFixture.parentClinic]);
    final scope = fixture.scope();
    final fence = PatientProfileExportFence(
      repositories: fixture.repos,
      scope: scope,
      targetKey: _target,
    );
    expect(
      fence.permits(
        repositories: fixture.repos,
        scope: scope,
        targetKey: _target,
        permitted: true,
      ),
      isFalse,
    );
  });

  test('malformed membership validation fails closed without throwing', () {
    fixture.db.execute('UPDATE sync_meta SET value = ? WHERE key = ?', [
      'not-json',
      'membership.cache',
    ]);
    final scope = fixture.scope();
    final fence = PatientProfileExportFence(
      repositories: fixture.repos,
      scope: scope,
      targetKey: _target,
    );
    expect(
      fence.permits(
        repositories: fixture.repos,
        scope: scope,
        targetKey: _target,
        permitted: true,
      ),
      isFalse,
    );
  });

  test('all captured scope components must match the current scope', () {
    final scope = fixture.scope(identity: 'p:0911');
    final fence = PatientProfileExportFence(
      repositories: fixture.repos,
      scope: scope,
      targetKey: _target,
    );
    for (final changed in [
      _changedScope(scope, ownerUid: 'different-owner'),
      _changedScope(scope, patientId: 'different-patient'),
      _changedScope(scope, name: 'Different name'),
      _changedScope(scope, clinic: Phase3PatientFixture.parentClinic),
      _changedScope(scope, identity: 'p:0922'),
      _changedScope(scope, revision: Object()),
      PatientReadScope(
        databaseIdentity: Object(),
        ownerUid: scope.ownerUid,
        patientId: scope.patientId,
        name: scope.name,
        clinic: scope.clinic,
        identity: scope.identity,
        revision: scope.revision,
      ),
    ]) {
      expect(
        fence.permits(
          repositories: fixture.repos,
          scope: changed,
          targetKey: _target,
          permitted: true,
        ),
        isFalse,
      );
    }
  });
}
