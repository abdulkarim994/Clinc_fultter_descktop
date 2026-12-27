import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart'
    show PatientHistoryOutcome;
import 'package:dental_clinic_flutter/features/patients/patient_visits_list.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/phase3_patient_fixture.dart';

void main() {
  testWidgets('10k local profile opens independently of remote history', (
    t,
  ) async {
    final f = Phase3PatientFixture();
    addTearDown(f.dispose);
    const id = 'synthetic-target',
        name = Phase3PatientFixture.name,
        clinic = Phase3PatientFixture.clinic;
    f.repos.patients.upsert({'id': id, 'name': name});
    f.db.execute(
      """WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<30000)
      INSERT INTO records(id,patient_id,patient_name,owner_uid,_deleted,data)
      SELECT 'other'||i,'n:'||i,'unrelated'||i,?,0,json_object('id','other'||i,'name','unrelated'||i,'clinic',?,'amount',1) FROM n""",
      [Phase3PatientFixture.owner, clinic],
    );
    f.db.execute(
      """WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<10000)
      INSERT INTO records(id,patient_id,patient_name,owner_uid,_deleted,data)
      SELECT 'visit-'||i,?,?,?,0,json_object('id','visit-'||i,'name',?,'patient_id',?,'clinic',?,'amount',5,'date','2026-12-01','service','حشو') FROM n""",
      [id, name, Phase3PatientFixture.owner, name, id, clinic],
    );
    final watch = Stopwatch()..start();
    var history = 0;
    final c = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(f.directory.path),
        localDbProvider.overrideWithValue(f.db),
        reposProvider.overrideWithValue(f.repos),
        patientProfileHistoryFetcherProvider.overrideWithValue((_, _) async {
          history++;
          return const PatientHistoryOutcome(
            merged: 0,
            ok: true,
            capped: false,
          );
        }),
      ],
    );
    addTearDown(c.dispose);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    for (final size in [const Size(390, 844), const Size(1100, 740)]) {
      t.view.physicalSize = size;
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(home: SizedBox()),
        ),
      );
      watch.reset();
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(
            home: PatientProfileScreen(
              patientName: name,
              patientId: id,
              clinic: clinic,
              identity: 'none',
            ),
          ),
        ),
      );
      final frame = watch.elapsedMilliseconds;
      expect(find.text(name), findsWidgets);
      expect(find.byKey(const Key('pp-summary-toggle')), findsNothing);
      for (int i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 20));
      }
      debugPrint(
        'profile-cost width=${size.width} firstFrame=$frame total=${watch.elapsedMilliseconds} ms',
      );
      expect(t.takeException(), isNull);
      final list = t.widget<PatientVisitsList>(find.byType(PatientVisitsList));
      expect(list.fullCount, 10000);
      expect(list.items, hasLength(20));
      expect(find.byKey(const Key('pp-summary-toggle')), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    }
    expect(history, 2);
  });
}
