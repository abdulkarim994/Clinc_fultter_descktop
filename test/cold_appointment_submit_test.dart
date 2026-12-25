import 'dart:async';

import 'package:dental_clinic_flutter/data/cloud/patient_appointment_preflight.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/appointments/cold_appointment_submit.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/phase3_patient_fixture.dart';

const actor = Phase3PatientFixture.owner;
const clinic = Phase3PatientFixture.clinic;
const pid = 'exact-registry-id';
const booking = 'unique-appointment-id';
const date = '2026-12-25';
const hlc = '1760000000000:0:synthetic-server';

Map<String, Object?> proofJson() => {
  'version':1, 'actor':actor, 'tenant':actor, 'scope':'exact_owner_registry',
  'registry': {
    'id':pid, 'entity':'patients','clinic_id':clinic,
    '_hlc':hlc,'_deleted':false,'_origin':'synthetic-server',
    'server_seq':4,'txid':3,
    'payload':{
      'id':pid,'name':'اسم اختبار','phone':'0910000000',
      'patient_id':'legacy-alias','clinic_id':clinic,'clinic':clinic,
      'notes':'synthetic registry detail',
    },
  },
};

PatientAppointmentRegistryProof proof() =>
    PatientAppointmentRegistryProof.decode(proofJson(),actorId:actor,
      patientId:pid,clinicId:clinic);

class _Transport extends FakeSyncServer implements PatientAppointmentPreflightTransport {
  int registryCalls=0;
  int historyCalls=0;
  final pending=Completer<PatientAppointmentRegistryProof>();
  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId, required String patientId, required String clinicId,
    required PatientSearchCancellation cancellation,
  }) {
    expect(actorId,actor);
    expect(patientId,pid);
    expect(clinicId,clinic);
    registryCalls++;
    return pending.future;
  }

  @override
  Future<List<PullRow>> fetchPatientHistory({String? key,String? name}) async {
    historyCalls++;
    throw StateError('No history fetch allowed');
  }
}

void main() {
  late Phase3PatientFixture fixture;
  late _Transport transport;
  late SyncContext context;
  late bool permitted;
  late bool online;
  late PatientSearchCancellation cancellation;
  late int kicks;
  const intent = ColdAppointmentIntent(
    appointmentId:booking,patientId:pid,clinicId:clinic,actorId:actor,
    date:date,service:'synthetic',notes:'synthetic appointment',
  );

  setUp(() {
    fixture=Phase3PatientFixture();
    transport=_Transport();
    permitted=true;
    online=true;
    cancellation=PatientSearchCancellation();
    kicks=0;
    fixture.db.setSyncKicker(()=>kicks++);
    context=SyncContext(db:fixture.db,repos:fixture.repos,transport:transport,
      isOnline:()=>online);
  });

  tearDown(() {
    fixture.db.close();
    fixture.directory.deleteSync(recursive:true);
  });

  Future<ColdAppointmentCommit> save({ColdAppointmentIntent draft=intent}) =>
      submitColdUntimedAppointment(context:context,intent:draft,
        cancellation:cancellation,mayCommitNow:()=>permitted,
        today:DateTime(2026,12,25));

  bool active() => ActivePatientCache(fixture.db).isActive(
      clinicId:clinic,patientId:pid);

  void expectNoWrite() {
    expect(fixture.repos.patients.getById(pid),isNull);
    expect(fixture.repos.appointments.getById(booking),isNull);
    expect(active(),isFalse);
    expect(kicks,0);
    expect(transport.historyCalls,0);
  }

  test('actual submit waits without writing; commits registry, exact appointment, active marker and dirty queue once', () async {
    expect(transport.registryCalls,0);
    expectNoWrite();
    final saving=save();
    expect(transport.registryCalls,1);
    expectNoWrite();
    transport.pending.complete(proof());
    final result=await saving;
    expect(result.status,ColdAppointmentCommitStatus.committedLocally);
    expect(result.serverConfirmed,isFalse);
    final registry=fixture.repos.patients.getById(pid)!;
    expect(registry['_dirty'],0);
    expect(registry['_hlc'],hlc);
    expect(registry['server_seq'],4);
    final appt=fixture.repos.appointments.getById(booking)!;
    expect(appt['patient_id'],pid);
    expect(appt['time'],'');
    expect(appt['clinic_id'],clinic);
    expect(appt['_dirty'],1);
    expect(active(),isTrue);
    expect(kicks,1);
    expect(transport.historyCalls,0);
    final retry=await save();
    expect(retry.status,ColdAppointmentCommitStatus.alreadyCommittedLocally);
    expect(transport.registryCalls,1);
    expect(fixture.repos.appointments.getAll().length,1);
    expect(kicks,1);
  });

  test('repository write denial rolls back inserted registry, appointment, active marker and kick', () async {
    fixture.db.guardMemberWrite=(table,row) {
      if(table=='appointments') throw StateError('synthetic write denied');
    };
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    transport.pending.complete(proof());
    await assertion;
    expectNoWrite();
  });

  test('permission changes during preflight reject without writes', () async {
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    permitted=false;
    transport.pending.complete(proof());
    await assertion;
    expectNoWrite();
  });

  test('stale account epoch during preflight rejects without writes', () async {
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    context.invalidate();
    transport.pending.complete(proof());
    await assertion;
    expectNoWrite();
  });

  test('cancellation dismisses delayed registry result without writing', () async {
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    cancellation.cancel();
    await assertion;
    transport.pending.complete(proof());
    await Future<void>.delayed(Duration.zero);
    expectNoWrite();
  });

  test('offline / invalid date / no permission do not start registry read', () async {
    online=false;
    await expectLater(save(),throwsStateError);
    expect(transport.registryCalls,0);
    online=true;
    permitted=false;
    await expectLater(save(),throwsStateError);
    expect(transport.registryCalls,0);
    permitted=true;
    await expectLater(save(draft:const ColdAppointmentIntent(
      appointmentId:booking,patientId:pid,clinicId:clinic,actorId:actor,
      date:'2026-02-30')),throwsFormatException);
    expect(transport.registryCalls,0);
    expectNoWrite();
  });

  test('stale or dirty local registry is never overwritten or reactivated', () async {
    fixture.repos.patients.upsert({
      'id':pid,'name':'اسم أحدث','clinic_id':clinic,'phone':'0920000000',
      '_hlc':'1760000000001:0:new-device','_dirty':1,'server_seq':5,
    });
    final saving=save();
    final assertion=expectLater(saving,throwsStateError);
    transport.pending.complete(proof());
    await assertion;
    final registry=fixture.repos.patients.getById(pid)!;
    expect(registry['name'],'اسم أحدث');
    expect(registry['_dirty'],1);
    expect(registry['_hlc'],'1760000000001:0:new-device');
    expect(fixture.repos.appointments.getById(booking),isNull);
    expect(active(),isFalse);
    expect(kicks,0);
  });

  test('proof decoder rejects another actor, clinic, ID, and malformed revision', () {
    for(final patch in <Map<String,Object?>>[
      {'actor':'other'},{'tenant':'other'},
      {'registry':{...(proofJson()['registry'] as Map),'id':'alias'}},
      {'registry':{...(proofJson()['registry'] as Map),'clinic_id':'B'}},
      {'registry':{...(proofJson()['registry'] as Map),'_hlc':'bad'}},
    ]) {
      expect(()=>PatientAppointmentRegistryProof.decode(
        {...proofJson(),...patch},actorId:actor,patientId:pid,clinicId:clinic),
        throwsFormatException);
    }
  });
}
