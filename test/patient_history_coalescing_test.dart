import 'dart:async';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/cold_history_cache.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/db_sync.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/data/sync/pull.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';

class _Server extends FakeSyncServer {
  final requests=<(String?,String?)>[];
  final answers=<Completer<List<PullRow>>>[];
  @override
  Future<List<PullRow>> fetchPatientHistory({String? key,String? name}) {
    requests.add((key,name));
    final answer=Completer<List<PullRow>>();answers.add(answer);
    return answer.future;
  }
}

PullRow _row(String id,int seq)=>PullRow(entity:'records',id:id,
    payload:{'id':id,'patient_id':'p','patient_name':'Synthetic','clinic_id':'clinic',
      'date':'2026-01-01','amount':10},hlc:'1700000000000:$seq:server',
    deleted:false,clinicId:'clinic',serverSeq:seq,txid:seq);

void main(){
  late LocalDb db;
  late _Server server;
  late SyncContext ctx;
  late SyncEngine engine;
  setUp((){
    syncFlags.historyOnOpen=true;
    db=LocalDb.open(':memory:')..setOwnerUid('owner');server=_Server();
    ctx=SyncContext(db:db,repos:Repositories(db),transport:server);
    engine=SyncEngine(ctx);
  });
  tearDown(()async{await engine.stopEngine();db.close();syncFlags.resetForTest();});

  Future<PatientHistoryOutcome> open({String key='p',String name='Synthetic'})=>
      engine.fetchPatientHistoryOutcome(key:key,name:name);

  test('20 simultaneous exact opens share one request, one merge, and successful outcomes',()async{
    final opens=List.generate(20,(_)=>open());
    expect(server.requests,[('p','Synthetic')]);
    expect(engine.isColdHistoryLoading('p'),isTrue);
    server.answers.single.complete([_row('r',1)]);
    final results=await Future.wait(opens);
    expect(results.every((x)=>x.ok && !x.capped),isTrue);
    expect(results.fold<int>(0,(sum,x)=>sum+x.merged),1);
    expect(engine.isColdHistoryLoading('p'),isFalse);
    expect((await open()).ok,isTrue);
    expect(server.requests,hasLength(1));
  });

  test('same names with different IDs and renamed aliases never alias requests or freshness',()async{
    final first=open();final second=open(key:'p2');
    expect(server.requests,[('p','Synthetic'),('p2','Synthetic')]);
    server.answers[0].complete([]);server.answers[1].complete([]);
    expect((await first).ok,isTrue);expect((await second).ok,isTrue);
    final renamed=open(name:'Changed');
    expect(server.requests.last,('p','Changed'));
    server.answers.last.complete([]);expect((await renamed).ok,isTrue);
    expect((await open(name:'Changed')).ok,isTrue);
    expect(server.requests,hasLength(3));
  });

  test('different owner on another context does not join same patient key',()async{
    final otherDb=LocalDb.open(':memory:')..setOwnerUid('other');
    final otherServer=_Server();
    final other=SyncEngine(SyncContext(db:otherDb,repos:Repositories(otherDb),transport:otherServer));
    try {
      final a=open();final b=other.fetchPatientHistoryOutcome(key:'p',name:'Synthetic');
      expect(server.requests,hasLength(1));expect(otherServer.requests,hasLength(1));
      server.answers.single.complete([]);otherServer.answers.single.complete([]);
      expect((await a).ok,isTrue);expect((await b).ok,isTrue);
    } finally {await other.stopEngine();otherDb.close();}
  });

  test('actual failure is shared and retry starts one new real request',()async{
    final a=open();final b=open();
    server.answers.single.completeError(StateError('synthetic failure'));
    expect((await a).ok,isFalse);expect((await b).ok,isFalse);
    expect(getMetaValue(db,'cold_hist.p'),isNull);
    final retry=open();final joined=open();expect(server.requests,hasLength(2));
    server.answers.last.complete([]);
    expect((await retry).ok,isTrue);expect((await joined).ok,isTrue);
  });

  test('capped outcome shared without freshness; later open really fetches',()async{
    final a=open();final b=open();
    server.answers.single.complete(List.filled(kPatientHistoryRowCap,_row('r',1)));
    expect((await a).capped,isTrue);expect((await b).capped,isTrue);
    expect(getMetaValue(db,'cold_hist.p'),isNull);
    final retry=open();expect(server.requests,hasLength(2));
    server.answers.last.complete([]);expect((await retry).ok,isTrue);
  });

  test('stop releases joined callers; late old response cannot merge or remove new flight',()async{
    final a=open();final b=open();await engine.stopEngine();
    expect((await a).ok,isFalse);expect((await b).ok,isFalse);
    expect(engine.isColdHistoryLoading('p'),isFalse);
    final fresh=open();expect(server.requests,hasLength(2));
    server.answers.first.complete([_row('old',1)]);
    await Future<void>.delayed(Duration.zero);
    expect(engine.isColdHistoryLoading('p'),isTrue);
    expect(getRowRaw(db,'records','old'),isNull);
    server.answers.last.complete([_row('fresh',2)]);
    expect((await fresh).ok,isTrue);expect(getRowRaw(db,'records','fresh'),isNotNull);
  });

  test('retired account/permission context never merges or certifies late shared result',()async{
    final a=open();final b=open();ctx.invalidate();
    server.answers.single.complete([_row('stale',1)]);
    expect((await a).ok,isFalse);expect((await b).ok,isFalse);
    expect(getRowRaw(db,'records','stale'),isNull);
    expect(getMetaValue(db,'cold_hist.p'),isNull);
  });

  test('eviction generation invalidates freshness and any in-flight proof',()async{
    final first=open();server.answers.single.complete([]);expect((await first).ok,isTrue);
    expect((await open()).ok,isTrue);expect(server.requests,hasLength(1));
    db.transaction(()=>invalidateColdHistoryAfterEvictionInTx(db));
    expect(getMetaValue(db,'cold_hist.p'),isNull);
    final a=open();expect(server.requests,hasLength(2));
    db.transaction(()=>invalidateColdHistoryAfterEvictionInTx(db));
    final b=open();expect(server.requests,hasLength(3));
    server.answers[1].complete([_row('stale',1)]);
    expect((await a).ok,isFalse);expect(getRowRaw(db,'records','stale'),isNull);
    server.answers[2].complete([_row('fresh',2)]);
    expect((await b).ok,isTrue);expect(getRowRaw(db,'records','fresh'),isNotNull);
  });

  test('cancelled merge checks its fence between bounded batches',()async{
    var checks=0;
    final rows=List.generate(kSyncMergeBatchSize+1,(i)=>_row('r$i',i+1));
    await expectLater(mergePageInBatches(ctx,rows,isCurrent:()=>checks++==0),
        throwsA(isA<StaleSyncMergeException>()));
    expect(getRowRaw(db,'records','r0'),isNotNull);
    expect(getRowRaw(db,'records','r$kSyncMergeBatchSize'),isNull);
  });
}
