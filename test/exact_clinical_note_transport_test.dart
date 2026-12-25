import 'dart:convert';
import 'package:dental_clinic_flutter/data/cloud/exact_clinical_notes.dart';
import 'package:dental_clinic_flutter/data/cloud/supabase_transport.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const actor='aaaaaaaa-0000-4000-8000-000000000001';
const other='aaaaaaaa-0000-4000-8000-000000000002';
const intent=ExactClinicalNoteIntent(ExactClinicalNoteDraft(
  actorId:actor,patientId:'exact-id',clinicId:'A',
  id:'synthetic-note-0001',body:'synthetic clinical text',
),4,1);
void main(){
  test('401 refresh cannot rebind note actor to another account',()async{
    final bodies=<Map<String,Object?>>[],tokens=<String?>[];
    final transport=SupabaseTransport(baseUrl:'https://synthetic.invalid',
      anonKey:'synthetic',accessToken:()async=>'old-token',onUnauthorized:()async=>'other-token',
      httpClient:MockClient((request)async{
        tokens.add(request.headers['authorization']);
        bodies.add(Map<String,Object?>.from(jsonDecode(request.body) as Map));
        expect(request.url.path,'/rest/v1/rpc/qa_append_exact_clinical_note_v1');
        if(tokens.length==1)return http.Response('{"message":"expired"}',401);
        return http.Response('{"message":"exact_clinical_note_actor_mismatch"}',403);
      }));
    await expectLater(transport.applyExactClinicalNote(intent),throwsA(isA<TransportException>()));
    expect(tokens,['Bearer old-token','Bearer other-token']);
    expect(bodies.map((x)=>x['p_actor_id']),everyElement(actor));
    expect(bodies.map((x)=>x['p_note_id']),everyElement(intent.draft.id));
  });
  test('foreign actor capability and page responses are rejected',()async{
    final calls=<Map<String,Object?>>[];
    final transport=SupabaseTransport(baseUrl:'https://synthetic.invalid',
      anonKey:'synthetic',accessToken:()async=>'synthetic',
      httpClient:MockClient((request)async{
        calls.add(Map<String,Object?>.from(jsonDecode(request.body) as Map));
        if(request.url.path.endsWith('qa_exact_clinical_note_capability_v1')){
          return http.Response(jsonEncode({'protocol':1,'actor':other,'create_only':true,'enabled':true}),200);
        }
        return http.Response(jsonEncode({'protocol':1,'actor':other,'patient_id':'exact-id',
          'clinic_id':'A','legacy_history_unverified':true,'rows':[{'id':'synthetic-note-0002',
          'body':'foreign synthetic text','created_at':'2026-12-25T00:00:00Z'}],'next':null}),200);
      }));
    expect(await transport.verifyExactClinicalNoteCapability(actor,PatientSearchCancellation()),isFalse);
    await expectLater(transport.fetchExactClinicalNotes(actorId:actor,patientId:'exact-id',
      clinicId:'A',cancellation:PatientSearchCancellation()),throwsFormatException);
    expect(calls.map((x)=>x['p_actor_id']),everyElement(actor));expect(calls.last['p_limit'],20);
  });
  test('even conflict acknowledgment must match actor and scope',(){
    final response={'protocol':1,'actor':other,'patient_id':'exact-id','clinic_id':'A',
      'state':'conflict','note_id':intent.draft.id};
    expect(()=>ExactClinicalNoteAck.decode(response,intent),throwsFormatException);
    expect(ExactClinicalNoteAck.decode({...response,'actor':actor},intent).conflict,isTrue);
  });
}
