import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:dental_clinic_flutter/data/cloud/patient_appointment_preflight.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart';
import 'package:dental_clinic_flutter/data/db/active_patient_cache.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/push.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:dental_clinic_flutter/features/xrays/cold_exact_xray_submit.dart';
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_pipeline.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

const actor = 'synthetic-owner';
const pid = 'exact-registry';
const clinic = 'Synthetic Clinic';
const name = 'Synthetic Shared Name';
const operation = 'qa-photo-mutation-0001';
const intent = ColdExactXrayIntent(
  mutationId: operation, actorId: actor, patientId: pid,
  clinicId: clinic, fileName: 'synthetic.jpg',
);

class _Registry extends FakeSyncServer implements PatientAppointmentPreflightTransport {
  int calls = 0;
  @override
  Future<PatientAppointmentRegistryProof> fetchPatientAppointmentRegistry({
    required String actorId, required String patientId, required String clinicId,
    required PatientSearchCancellation cancellation,
  }) async {
    calls++;
    expect((actorId, patientId, clinicId), (actor, pid, clinic));
    return PatientAppointmentRegistryProof.decode({
      'version': 1, 'actor': actor, 'tenant': actor,
      'scope': 'exact_owner_registry',
      'registry': {
        'entity':'patients','id':pid,'clinic_id':clinic,
        '_hlc':'1760000000000:0:synthetic-server',
        '_origin':'synthetic','_deleted':false,'server_seq':4,'txid':3,
        'payload':{'id':pid,'name':name,'clinic_id':clinic},
      },
    }, actorId: actor, patientId: pid, clinicId: clinic);
  }
}

String digest(Uint8List bytes) => sha256.convert(bytes).toString();
String get exactRef => patientRef(jsonEncode(['qa-exact-xray-v1', clinic, pid]));

/// Exercises the real R2 HTTP client, with a synthetic conditional bucket
/// preserving objects across reconstructed local app and client instances.
class _Bucket {
  final objects = <String, Uint8List>{};
  int puts = 0;
  int legacyCalls = 0;
  bool supported = true;
  bool loseNextReceipt = false;
  bool wrongNextReceipt = false;
  bool raceNextPut = false;
  bool unavailableHead = false;

  R2Client client() => R2Client(
    workerUrl:'https://r2.synthetic.invalid', accessToken:() async => 'synthetic',
    httpClient:MockClient((request) async {
      final path=request.url.path;
      final thumb=request.url.queryParameters['v']=='thumb';
      if (path == '/qa-exact-append/v1') {
        expect(request.headers['x-tenant-id'],actor);
        if (!supported) return http.Response('',404);
        if (request.method=='GET') {
          return http.Response(jsonEncode({'protocol':1,'conditional_create':true}),200);
        }
        expect(request.method,'PUT');
        expect(request.headers['x-patient-name'],exactRef);
        final fileName=request.headers['x-file-name']!;
        expect(fileName,startsWith('qa-exact-v1-$operation-'));
        final key='$actor/${thumb ? 'thumb':'full'}/$exactRef/$fileName';
        final body=Uint8List.fromList(request.bodyBytes);
        if (objects.containsKey(key)) return http.Response('',412);
        objects[key]=body;
        puts++;
        if (raceNextPut) {
          raceNextPut=false;
          return http.Response('',412);
        }
        if (loseNextReceipt) {
          loseNextReceipt=false;
          throw StateError('Synthetic response lost after storage');
        }
        final wrong=wrongNextReceipt;
        wrongNextReceipt=false;
        return http.Response(jsonEncode({
          'protocol':1,'key':wrong ? 'some-other-tenant/full/wrong.jpg' : key,
          'sha256':digest(body),'size':body.length,'variant':thumb ? 'thumb':'full',
        }),200);
      }
      if (request.method=='HEAD' && request.url.pathSegments.first=='image') {
        if (unavailableHead) return http.Response('',503);
        var key=request.url.pathSegments.last;
        if (thumb) key=key.replaceFirst('/full/','/thumb/');
        final body=objects[key];
        if (body==null) return http.Response('',404);
        return http.Response('',200,headers:{
          'content-length':'${body.length}','x-content-sha256':digest(body),
        });
      }
      legacyCalls++;
      throw StateError('Legacy upload/list/fetch is forbidden for exact path');
    }),
  );
}

void main() {
  late Directory directory;
  late LocalDb db;
  late Repositories repos;
  late XrayStore store;
  late StorageMeter meter;
  late _Registry registry;
  late Uint8List original, thumbnail;
  late String fullKey, thumbKey;
  late Object? mutationAt;
  late _Bucket bucket;

  void open() {
    db=LocalDb.open('${directory.path}/synthetic.db',encryptionKey:'c'*64);
    db.setOwnerUid(actor);
    repos=Repositories(db);
    store=XrayStore(repos:repos,baseDir:directory.path,uid:actor,encryptionKey:'c'*64);
    meter=StorageMeter(db);
  }
  void restart() {
    store.close();
    db.close();
    open();
  }
  setUp(() async {
    directory=Directory.systemTemp.createTempSync('exact_xray_restart_');
    open();
    // Same human-readable name; different exact patient and clinic. No upload
    // should select this row or derive storage scope from its name.
    repos.patients.upsert({'id':'unrelated-registry','name':name,
      'clinic_id':'Other Clinic'});
    registry=_Registry();
    final sync=SyncContext(db:db,repos:repos,transport:registry,isOnline:()=>true);
    final result=await submitColdExactXray(
      context:sync,store:store,meter:meter,intent:intent,
      bytes:Uint8List.fromList(img.encodeJpg(img.Image(width:32,height:24))),
      mayCommitNow:()=>true,cancellation:PatientSearchCancellation(),
    );
    expect(result.serverConfirmed,isFalse);
    original=store.fileBytes(intent.temporaryKey)!;
    thumbnail=store.localThumbnailBytes(intent.temporaryKey)!;
    final filename='qa-exact-v1-$operation-${digest(original)}.jpg';
    fullKey='$actor/full/$exactRef/$filename';
    thumbKey='$actor/thumb/$exactRef/$filename';
    mutationAt=ActivePatientCache(db).activity(clinicId:clinic,patientId:pid)?['last_mutation_ms'];
    bucket=_Bucket();
  });
  tearDown(() {
    store.close();
    db.close();
    directory.deleteSync(recursive:true);
  });
  XrayPipeline pipeline() => XrayPipeline(
    db:db,repos:repos,store:store,remote:bucket.client(),meter:meter,
    findUploaded:(_,_) async => throw StateError('Name/list adoption forbidden'),
  );
  void stillPending() {
    final row=repos.xrays.getById(intent.temporaryKey)!;
    expect(row['patient_id'],pid);
    expect(row['clinic_id'],clinic);
    expect(row['upload_status'],'pending');
    expect(store.fileBytes(intent.temporaryKey),orderedEquals(original));
    expect(store.localThumbnailBytes(intent.temporaryKey),orderedEquals(thumbnail));
    expect(repos.xrays.getById(fullKey),isNull);
    expect(bucket.legacyCalls,0);
  }
  void verified() {
    final row=repos.xrays.getAll().single;
    expect(row['id'],fullKey);
    expect(row['patient_id'],pid);
    expect(row['clinic_id'],clinic);
    expect(row['upload_status'],'uploaded');
    expect(row['_dirty'],1); // cloud SQL acknowledgement separate from R2
    expect(row['checksum'],digest(original));
    expect(bucket.objects[fullKey],orderedEquals(original));
    expect(bucket.objects[thumbKey],orderedEquals(thumbnail));
    expect(store.fileBytes(fullKey),orderedEquals(original));
    expect(store.localThumbnailBytes(fullKey),orderedEquals(thumbnail));
    expect(store.fileBytes(intent.temporaryKey),orderedEquals(original));
    expect(store.localThumbnailBytes(intent.temporaryKey),orderedEquals(thumbnail));
    expect(ActivePatientCache(db).activity(clinicId:clinic,patientId:pid)?['last_mutation_ms'],mutationAt);
    expect(bucket.legacyCalls,0);
  }

  test('encrypted restart, lost full upload response, deterministic HEAD recovery, exact local remap',() async {
    restart();
    stillPending();
    bucket.loseNextReceipt=true;
    expect(await pipeline().drainUploads(),(uploaded:0,kept:1));
    stillPending();
    expect(bucket.objects.keys,[fullKey]);
    restart();
    stillPending();
    expect(await pipeline().drainUploads(),(uploaded:1,kept:0));
    verified();
    expect(bucket.puts,2); // original and thumbnail only, no duplicate PUT
    restart();
    verified();
    expect(await pipeline().drainUploads(),(uploaded:0,kept:0));
    expect(bucket.puts,2);
  });

  test('ordinary and scoped metadata dispatch exclude pending temporary image and its aliases',() async {
    final context = SyncContext(db:db,repos:repos,transport:registry,isOnline:()=>true);
    expect(getDirtyRows(db,'xrays'),hasLength(1));
    expect(getPendingCount(context),0); // dedicated image queue owns this row
    expect(await pushOnce(context).then((r)=>r.attempted),0);
    expect(await pushOnce(context,eligible:(_,_)=>true).then((r)=>r.attempted),0);
    expect(registry.rows['xrays'],isNull);
    stillPending();
    // A malformed legacy JSON alias cannot mask the authoritative temp key.
    db.execute('UPDATE xrays SET data=? WHERE id=?',[
      jsonEncode({'id':'ordinary-looking-alias','file_key':'ordinary-looking-alias'}),
      intent.temporaryKey,
    ]);
    retryQuarantined(context);
    expect(await pushOnce(context).then((r)=>r.attempted),0);
    db.setOwnerUid('other-synthetic-owner');
    final switched = SyncContext(db:db,repos:repos,transport:registry,isOnline:()=>true);
    expect(await pushOnce(switched).then((r)=>r.attempted),0);
    expect(registry.rows['xrays'],isNull);
    db.setOwnerUid(actor);
    expect(db.queryFirst('SELECT _dirty FROM xrays WHERE id=?',[intent.temporaryKey])?['_dirty'],1);
    expect(store.fileBytes(intent.temporaryKey),orderedEquals(original));
  });

  test('only verified final row enters metadata dispatch; local retirement is not a server ack',() async {
    expect(await pipeline().drainUploads(),(uploaded:1,kept:0));
    verified();
    final tombstone = db.queryFirst('SELECT _dirty,_deleted,server_seq FROM xrays WHERE id=?',
        [intent.temporaryKey])!;
    expect(tombstone['_dirty'],0);
    expect(tombstone['_deleted'],1);
    expect(tombstone['server_seq'],isNull);
    final context = SyncContext(db:db,repos:repos,transport:registry,isOnline:()=>true);
    expect(getPendingCount(context),1);
    final result = await pushOnce(context);
    expect(result.pushed,1);
    expect(registry.rows['xrays']!.keys,[fullKey]);
    expect(repos.xrays.getById(fullKey)!['_dirty'],0);
    expect(getPendingCount(context),0);
    expect(store.fileBytes(fullKey),orderedEquals(original));
    expect(store.localThumbnailBytes(fullKey),orderedEquals(thumbnail));
    expect(store.fileBytes(intent.temporaryKey),orderedEquals(original));
  });

  test('previously server-acknowledged exact temporary metadata is parked for explicit repair',() async {
    db.execute('UPDATE xrays SET server_seq=10 WHERE id=?',[intent.temporaryKey]);
    expect(await pipeline().drainUploads(),(uploaded:0,kept:1));
    stillPending();
    expect(bucket.puts,0);
  });

  test('unknown HEAD, old worker and conflicting object fail closed without metadata remap',() async {
    bucket.supported=false;
    expect(await pipeline().drainUploads(),(uploaded:0,kept:1));
    stillPending();
    bucket.supported=true;
    bucket.unavailableHead=true;
    expect(await pipeline().drainUploads(),(uploaded:0,kept:1));
    stillPending();
    expect(bucket.puts,0);
    bucket.unavailableHead=false;
    bucket.objects[fullKey]=Uint8List.fromList(List.filled(original.length,99));
    expect(await pipeline().drainUploads(),(uploaded:0,kept:1));
    stillPending();
    expect(bucket.puts,0);
  });

  test('conflicting receipt preserves pending copies; later exact HEAD and raced 412 verify safely',() async {
    bucket.wrongNextReceipt=true;
    expect(await pipeline().drainUploads(),(uploaded:0,kept:1));
    stillPending();
    restart();
    bucket.raceNextPut=true;
    expect(await pipeline().drainUploads(),(uploaded:1,kept:0));
    verified();
    expect(bucket.puts,2);
  });
}
