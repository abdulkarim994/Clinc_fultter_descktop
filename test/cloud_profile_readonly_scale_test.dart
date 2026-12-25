import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/auth/auth_contracts.dart';
import 'package:dental_clinic_flutter/data/cloud/cloud_config.dart';
import 'package:dental_clinic_flutter/data/cloud/membership_transport.dart';
import 'package:dental_clinic_flutter/data/cloud/patient_visit_view.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/patients/cloud_patient_profile.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

class _ScaleAuth extends AuthController {
  @override
  AuthState build() => const SignedIn(AuthUser(
    uid: Phase3PatientFixture.owner, email: 'synthetic@example.invalid',
  ));
}

class _ScaleMembership extends MembershipController {
  @override
  MembershipState build() => const MembershipState(membership: Membership(
    tenantId: Phase3PatientFixture.owner, role: 'owner', clinics: [],
    active: true, leaseDays: 7, lastRenewedAt: null, epoch: 1, isOwner: true,
  ));
}

class _ScaleServer extends FakeSyncServer
    implements PatientExactSummaryTransport, PatientVisitViewTransport {
  final summaries = <String>[];
  int rawVisits = 0;

  @override
  Future<PatientExactSummary> fetchPatientExactSummary({
    required String actorId, required String tenantId,
    required String patientId, required String clinicId,
    required PatientSearchCancellation cancellation,
  }) async {
    expect(actorId, Phase3PatientFixture.owner);
    expect(tenantId, Phase3PatientFixture.owner);
    expect(clinicId, Phase3PatientFixture.clinic);
    summaries.add(patientId);
    return PatientExactSummary(
      id: patientId, name: 'Synthetic $patientId', phone: '', fileCode: '',
      exactVisibleVisitCount: 50, exactVisibleRecordCount: 50,
      hasUnlinkedNameMatches: false,
      grossCents: 10000, paidCents: 10000, remainingCents: 0,
    );
  }

  @override
  Future<PatientVisitViewPage> fetchPatientVisitView({
    required String patientId, required String tenantId, String? clinicId,
    PatientVisitViewCursor? after, int limit = 20,
    required PatientSearchCancellation cancellation,
  }) async {
    rawVisits++;
    throw StateError('Summary-only read must not request visits');
  }
}

void main() {
  testWidgets('100 distinct summary-only opens do not create permanent local patients',
      (tester) async {
    final fixture = Phase3PatientFixture();
    addTearDown(() {
      fixture.db.close();
      fixture.directory.deleteSync(recursive: true);
    });
    final server = _ScaleServer();
    final selection = ValueNotifier<String?>(null);
    addTearDown(selection.dispose);
    final before = fixture.repos.patientReads.revision;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        dbDirProvider.overrideWithValue(fixture.directory.path),
        localDbProvider.overrideWithValue(fixture.db),
        reposProvider.overrideWithValue(fixture.repos),
        authProvider.overrideWith(_ScaleAuth.new),
        membershipProvider.overrideWith(_ScaleMembership.new),
        cloudConfigProvider.overrideWithValue(const CloudConfig(
          supabaseUrl: 'https://preview.invalid', anonKey: 'test',
        )),
        transportProvider.overrideWithValue(server),
        onlineProvider.overrideWith((ref) => true),
        bookingAlertsRepositoryProvider.overrideWithValue(null),
        patientExactReadOnlyPreviewProvider.overrideWithValue(true),
        patientProfileHistoryFetcherProvider.overrideWithValue((_, _) async {
          throw StateError('Summary-only profile must not fetch full history');
        }),
      ],
      child: MaterialApp(home: ValueListenableBuilder<String?>(
        valueListenable: selection,
        builder: (context, id, _) => id == null
            ? const SizedBox.shrink()
            : PatientProfileScreen(
                key: ValueKey(id), patientName: 'Synthetic $id',
                patientId: id, clinic: Phase3PatientFixture.clinic,
              ),
      )),
    ));
    for (var i = 0; i < 100; i++) {
      final id = 'synthetic-$i';
      selection.value = id;
      await tester.pump();
      final expected = find.text('Synthetic $id');
      for (var attempt = 0; attempt < 10 && expected.evaluate().isEmpty; attempt++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const Key('pp-cloud-view-only')), findsOneWidget);
      expect(find.text('Synthetic $id'), findsOneWidget);
      expect(fixture.repos.patients.getById(id), isNull);
      expect(ActivePatientCache(fixture.db).isActive(
        clinicId: Phase3PatientFixture.clinic, patientId: id,
      ), isFalse);
      selection.value = null;
      await tester.pump();
    }
    expect(server.summaries, List.generate(100, (i) => 'synthetic-$i'));
    expect(server.rawVisits, 0);
    expect(fixture.repos.patients.getAll(), isEmpty);
    expect(ActivePatientCache(fixture.db).listActive(), isEmpty);
    expect(fixture.repos.patientReads.revision, before);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(seconds: 45)));
}
