import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/appointment_note_cas_queue.dart';
import 'package:dental_clinic_flutter/data/sync/conflict.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_sync.dart';
import 'package:dental_clinic_flutter/data/sync/sparse_write_conflicts.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/auth/account_cleaner.dart';
import 'package:flutter_test/flutter_test.dart';

const owner = 'synthetic-owner';
const patient = 'synthetic-patient';
const clinic = 'synthetic-clinic';
const older = '1700000000000:0:remote';
const localHlc = '1700000000001:0:local';
const newer = '1700000000002:0:remote';

class _Server extends FakeSyncServer implements AppointmentNoteCasTransport,
    SparseSyncTransport {
  int ordinary = 0, cas = 0;
  bool casConflict = false;
  bool wrongAck = false;

  @override
  Future<List<ApplyAck>> applyChanges(List<WireOp> ops) async {
    ordinary += ops.length;
    if (wrongAck) {
      return [for (final op in ops)
        ApplyAck(opId:op.opId,id:'${op.row['id']}',serverSeq:123,
            applied:false,appliedHlc:newer)];
    }
    return super.applyChanges(ops);
  }

  @override
  Future<bool> verifyAppointmentNoteCasProtocol(String actorId,
      PatientSearchCancellation cancellation) async => true;

  @override
  Future<AppointmentNoteCasAck> applyAppointmentNoteCas(AppointmentNoteCasIntent request) async {
    cas++;
    return AppointmentNoteCasAck(conflict:casConflict,
        serverSeq:casConflict ? null : request.expectedSeq+1);
  }

  @override
  Future<PullPage> pullSparseScope({required int lower,
      required int? pageTxid, required int pageSeq, required int? upto,
      required int limit, String? patientId, String? clinicId}) async =>
      const PullPage(rows:[],safe:100);
}

void main() {
  late Directory dir;
  late LocalDb db;
  late Repositories repos;
  late SyncContext ctx;
  late _Server server;
  void open() {
    db = LocalDb.open('${dir.path}/clinic.db')..setOwnerUid(owner);
    repos = Repositories(db);
    ctx = SyncContext(db:db,repos:repos,transport:server,sparseReplication:true);
  }
  setUp(() {dir=Directory.systemTemp.createTempSync('sparse_conflict_');server=_Server();open();});
  tearDown(() {db.close();dir.deleteSync(recursive:true);});

  Row record(String id,{int? seq,String hlc=localHlc}) => {
    'id':id,'patient_id':patient,'clinic_id':clinic,'clinic':clinic,
    'patient_name':'Synthetic','date':'2026-12-01','amount':25,
    '_dirty':1,'_hlc':hlc,'_origin':'local','server_seq':seq,
  };
  Future<PushResult> send() => pushOnce(ctx,eligible:(_,_)=>true);

  for(final hlc in [older,newer]) {
    test('newer server revision preserves dirty values independent of HLC $hlc',() async {
      repos.records.upsert(record('r',seq:5));
      expect(mergeRemoteRow(ctx,'records',{
        ...record('r',seq:6,hlc:hlc),'amount':90,'_dirty':0,
      }),'kept-local');
      expect(getRowRaw(db,'records','r')?['amount'],25);
      expect(getRowRaw(db,'records','r')?['_dirty'],1);
      expect(sparseWriteBlockedKeys(db),{'records:r'});
      expect(getQuarantinedCount(ctx),1);
      expect(countAccountPending(db).quarantined,1);
      expect((await send()).attempted,0);
      expect(server.ordinary,0);
      // Generic repair and a process restart must not remove the protection.
      retryQuarantined(ctx); resetSparseReadPositions(db);
      db.close();open();
      expect(sparseWriteBlockedKeys(db),{'records:r'});
      expect(getRowRaw(db,'records','r')?['amount'],25);
      expect((await send()).attempted,0);
      expect(server.ordinary,0);
    });
  }

  test('same base revision alone is not authority to overwrite a row after fetch',() async {
    repos.records.upsert(record('r',seq:5));
    expect(mergeRemoteRow(ctx,'records',{
      ...record('r',seq:5,hlc:older),'_dirty':0,'amount':5,
    }),'kept-local');
    expect(sparseWriteBlockedKeys(db),isEmpty);
    expect((await send()).attempted,0);
    expect(sparseWriteBlockedKeys(db),{'records:r'});
    expect(getRowRaw(db,'records','r')?['_dirty'],1);
    expect(server.ordinary,0);
  });

  test('new exact-scope append still pushes; no proof means no push',() async {
    repos.records.upsert(record('new'));
    expect((await pushOnce(ctx)).attempted,0);
    expect(server.ordinary,0);
    expect((await send()).pushed,1);
    expect(getRowRaw(db,'records','new')?['_dirty'],0);
    expect(server.ordinary,1);
    expect(sparseWriteBlockedKeys(db),isEmpty);
  });

  test('append with unproven ack is retained and cannot be resent by generic repair',() async {
    repos.records.upsert(record('new'));
    server.wrongAck=true;
    expect((await send()).pushed,0);
    expect(getRowRaw(db,'records','new')?['_dirty'],1);
    expect(sparseWriteBlockedKeys(db),{'records:new'});
    retryQuarantined(ctx);
    expect((await send()).attempted,0);
    expect(server.ordinary,1);
  });

  test('orphan conflict marker still blocks clean account wipe',() async {
    repos.records.upsert(record('r',seq:5));
    await send();
    db.execute('DELETE FROM records WHERE id=?',['r']);
    expect(countAccountPending(db).isClean,isFalse);
    expect(getQuarantinedCount(ctx),1);
  });

  test('dirty control setting is never certified as startup-ready',() async {
    db.execute('INSERT INTO settings(id,value,_dirty,_hlc) VALUES(?,?,1,?)',
        ['cfg:s:centerName','{"v":"Synthetic"}',localHlc]);
    await expectLater(pullSparseStartup(ctx,ownerUid:owner,isScopeCurrent:()=>true),
        throwsA(isA<SparseControlUnsupportedException>()));
    expect(sparseWriteBlockedKeys(db),{'settings:cfg:s:centerName'});
    expect(getRowRaw(db,'settings','cfg:s:centerName')?['_dirty'],1);
    expect(getMetaValue(db,const SparseScope.control(ownerUid:owner).cursorKey),isNull);
  });

  for(final conflict in [false,true]) {
    test('dedicated appointment CAS retains its own receipt path conflict=$conflict',() async {
      final request=AppointmentNoteCasIntent(ownerUid:owner,mutationId:'mutation',
          patientId:patient,clinicId:clinic,appointmentId:'appt',expectedSeq:5,
          expectedTxid:4,expectedHlc:older,newHlc:localHlc,origin:'local',notes:'Synthetic local');
      db.transaction(() {
        repos.appointments.upsert({...record('appt',seq:5),'notes':request.notes});
        request.persist(db);
      });
      expect(mergeRemoteRow(ctx,'appointments',{
        ...record('appt',seq:conflict?6:5,hlc:conflict?newer:older),
        'notes':'Synthetic remote','_dirty':0,
      }),'kept-local');
      expect(getRowRaw(db,'appointments','appt')?['notes'],request.notes);
      expect(sparseWriteBlockedKeys(db),isEmpty);
      server.casConflict=conflict;
      expect((await send()).pushed,conflict?0:1);
      expect(server.cas,1);
      expect(server.ordinary,0);
      expect(getRowRaw(db,'appointments','appt')?['_dirty'],conflict?1:0);
      expect(db.queryFirst('SELECT 1 FROM sync_meta WHERE key=?',
          [appointmentCasKey(owner,'appt')])!=null,conflict);
    });
  }
}
