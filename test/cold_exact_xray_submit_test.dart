import 'dart:async';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/data/cloud/patient_appointment_preflight.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/xrays/cold_exact_xray_submit.dart';
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/phase3_patient_fixture.dart';

const actor = Phase3PatientFixture.owner;
const clinic = Phase3PatientFixture.clinic;
const pid = 'exact-xray-registry';
const intent = ColdExactXrayIntent(
  mutationId: 'qa-photo-mutation-0001',
  actorId: actor, patientId: pid, clinicId: clinic,
  fileName: 'synthetic.jpg',
);

PatientAppointmentRegistryProof proof() => PatientAppointmentRegistryProof.decode({
  'version': 1, 'actor': actor, 'tenant': actor, 'scope': 'exact_owner_registry',
  'registry': {
    'entity': 'patients', 'id': pid, 'clinic_id': clinic,
    '_hlc': '1760000000000:0:synthetic-server',
    '_origin': 'synthetic', '_deleted': false, 'server_seq': 4, 'txid': 3,
    'payload': {
      'id': pid, 'name': 'Synthetic Target', 'clinic_id': clinic,
      'phone': '0910000000', 'patient_id': 'unresolved-legacy-alias',
    },
  },
}, actorId: actor, patientId: pid, clinicId: clinic);

class _Transport extends FakeSyncServer implements PatientAppointmentPreflightTransport {
  int registryReads = 0;
  int historyReads = 0;
  final pending = Completer<PatientAppointmentRegistryProof>();
  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId, required String patientId, required String clinicId,
    required PatientSearchCancellation cancellation,
  }) {
    expect((actorId, patientId, clinicId), (actor, pid, clinic));
    registryReads++;
    return pending.future;
  }
  @override
  Future<List<PullRow>> fetchPatientHistory({String? key, String? name}) async {
    historyReads++;
    throw StateError('No history read allowed');
  }
}

void main() {
  late Phase3PatientFixture fixture;
  late _Transport transport;
  late SyncContext sync;
  late XrayStore store;
  late StorageMeter meter;
  late Uint8List bytes;
  late bool mayCommit;
  late PatientSearchCancellation cancellation;

  setUp(() {
    fixture = Phase3PatientFixture();
    transport = _Transport();
    sync = SyncContext(db: fixture.db, repos: fixture.repos,
        transport: transport, isOnline: () => true);
    store = XrayStore(repos: fixture.repos, baseDir: fixture.directory.path,
        uid: actor, encryptionKey: 'c' * 64);
    meter = StorageMeter(fixture.db);
    bytes = Uint8List.fromList(img.encodeJpg(img.Image(width: 16, height: 16)));
    cancellation = PatientSearchCancellation();
    mayCommit = true;
  });
  tearDown(() {
    store.close();
    fixture.db.close();
    fixture.directory.deleteSync(recursive: true);
  });

  Future<ColdExactXrayCommit> save({Uint8List? image}) => submitColdExactXray(
    context: sync, store: store, meter: meter, intent: intent,
    bytes: image ?? bytes, mayCommitNow: () => mayCommit,
    cancellation: cancellation,
  );

  bool isActive() => ActivePatientCache(fixture.db)
      .isActive(clinicId: clinic, patientId: pid);
  void verifyNothingSaved() {
    expect(fixture.repos.patients.getById(pid), isNull);
    expect(fixture.repos.xrays.getAll(), isEmpty);
    expect(store.fileBytes(intent.temporaryKey), isNull);
    expect(store.localThumbnailBytes(intent.temporaryKey), isNull);
    expect(isActive(), isFalse);
  }

  test('confirmed exact image creates no historical rows; one verified registry, pending image, activity, and receipt', () async {
    verifyNothingSaved();
    final saving = save();
    expect(transport.registryReads, 1);
    verifyNothingSaved();
    transport.pending.complete(proof());
    final committed = await saving;
    expect(committed.alreadySaved, isFalse);
    expect(committed.serverConfirmed, isFalse);
    expect(transport.historyReads, 0);
    final image = fixture.repos.xrays.getAll().single;
    expect(image['id'], intent.temporaryKey);
    expect(image['patient_id'], pid);
    expect(image['clinic_id'], clinic);
    expect(image['_dirty'], 1);
    expect(image['upload_status'], 'pending');
    expect(image['checksum'], isNotEmpty);
    expect(image['bytes'], store.fileBytes(intent.temporaryKey)!.length);
    expect(store.localThumbnailBytes(intent.temporaryKey), isNotEmpty);
    expect(fixture.repos.patients.getById(pid)!['_dirty'], 0);
    expect(fixture.repos.patients.getById(pid)!['patient_id'], 'unresolved-legacy-alias');
    expect(isActive(), isTrue);
    expect(fixture.db.query(
        "SELECT id FROM audit_events WHERE action='xray.add' AND entity_id=?",
        [intent.temporaryKey]), hasLength(1));
    final repeated = await save();
    expect(repeated.alreadySaved, isTrue);
    expect(transport.registryReads, 1);
    expect(fixture.repos.xrays.getAll(), hasLength(1));
    final changed = Uint8List.fromList(img.encodeJpg(img.Image(width: 24, height: 16)));
    await expectLater(save(image: changed), throwsStateError);
    expect(fixture.repos.xrays.getAll(), hasLength(1));
  });

  test('local audit failure rolls back registry, row, active marker, and vault files', () async {
    fixture.db.execute('CREATE TRIGGER deny_xray_audit BEFORE INSERT ON audit_events '
        'BEGIN SELECT RAISE(IGNORE); END');
    final saving = save();
    final assertion = expectLater(saving, throwsStateError);
    transport.pending.complete(proof());
    await assertion;
    verifyNothingSaved();
  });

  test('permission changes during preflight leave no durable data', () async {
    final saving = save();
    final assertion = expectLater(saving, throwsA(anything));
    mayCommit = false;
    transport.pending.complete(proof());
    await assertion;
    verifyNothingSaved();
  });
}
