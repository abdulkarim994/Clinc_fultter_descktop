import 'dart:convert';
import 'package:dental_clinic_flutter/data/cloud/exact_review_note.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
const owner='aaaaaaaa-0000-4000-8000-000000000001';
const other='aaaaaaaa-0000-4000-8000-000000000002';
const request=ExactReviewNoteIntent(actor:owner,patient:'p',clinic:'A',record:'r',
  mutation:'synthetic-review-001',registrySeq:1,expectedSeq:3,expectedTxid:4,
  expectedHlc:'100:0:server',newHlc:'200:0:device',origin:'device',
  oldDigest:'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',notes:'synthetic note');
void main(){
  test('actual HTTP CAS pins actor through 401 token refresh; no legacy fallback',()async{
    final actors=<Object?>[],tokens=<String?>[];
    final transport=SupabaseTransport(baseUrl:'https://synthetic.invalid',
      anonKey:'synthetic',accessToken:()async=>'old-token',
      onUnauthorized:()async=>'different-account-token',
      httpClient:MockClient((r)async{
        expect(r.url.path,'/rest/v1/rpc/qa_patch_exact_review_note_v1');
        actors.add((jsonDecode(r.body) as Map)['p_actor_id']);
        tokens.add(r.headers['authorization']);
        if(tokens.length==1)return http.Response('{"message":"expired"}',401);
        return http.Response('{"message":"review_note_owner_forbidden"}',403);
      }));
    await expectLater(transport.patchExactReviewNote(request),throwsA(isA<TransportException>()));
    expect(actors,[owner,owner]);
    expect(tokens,['Bearer old-token','Bearer different-account-token']);
  });
  test('foreign actor conflict or successful receipt is rejected',(){
    final raw={'protocol':1,'actor':other,'patient_id':'p','clinic_id':'A',
      'record_id':'r','mutation_id':request.mutation,'state':'conflict'};
    expect(()=>ExactReviewNoteAck.decode(raw,request),throwsFormatException);
    expect(ExactReviewNoteAck.decode({...raw,'actor':owner},request).conflict,isTrue);
    expect(()=>ExactReviewNoteAck.decode({...raw,'state':'applied',
      'server_seq':4,'applied_hlc':request.newHlc},request),throwsFormatException);
  });
}
