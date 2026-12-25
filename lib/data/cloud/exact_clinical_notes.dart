import '../sync/transport.dart';

class ExactClinicalNoteDraft {
  const ExactClinicalNoteDraft({required this.actorId, required this.patientId,
    required this.clinicId, required this.id, required this.body});
  final String actorId, patientId, clinicId, id, body;
  void validate() {
    if ([actorId,patientId,clinicId].any((v)=>v.isEmpty || v.trim()!=v) ||
        patientId.length>512 || clinicId.length>256 ||
        !RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(id) ||
        body.isEmpty || body.trim()!=body || body.length>2000) {
      throw const FormatException('Invalid exact clinical note');
    }
  }
}

class ExactClinicalNoteIntent {
  const ExactClinicalNoteIntent(this.draft,this.registrySeq,this.localCreatedMs);
  final ExactClinicalNoteDraft draft;
  final int registrySeq, localCreatedMs;
  Map<String,Object?> toJson()=> {
    'protocol':1,'actor':draft.actorId,'patient':draft.patientId,
    'clinic':draft.clinicId,'id':draft.id,'body':draft.body,
    'registry_seq':registrySeq,'local_created_ms':localCreatedMs,
  };
  Map<String,Object?> rpcParameters()=> {
    'p_protocol':1,'p_actor_id':draft.actorId,'p_note_id':draft.id,
    'p_patient_id':draft.patientId,'p_clinic_id':draft.clinicId,
    'p_registry_seq':registrySeq,'p_body':draft.body,
  };
  static ExactClinicalNoteIntent decode(Object? value) {
    if (value is! Map || value['protocol']!=1 ||
        value['registry_seq'] is! int || value['local_created_ms'] is! int) {
      throw const FormatException('Invalid durable clinical note intent');
    }
    String text(String key) {
      final v=value[key];
      if(v is! String) {
        throw const FormatException('Invalid durable clinical note intent');
      }
      return v;
    }
    final draft=ExactClinicalNoteDraft(actorId:text('actor'),patientId:text('patient'),
        clinicId:text('clinic'),id:text('id'),body:text('body'));
    draft.validate();
    final seq=value['registry_seq'] as int;
    final created=value['local_created_ms'] as int;
    if(seq<=0 || created<=0) {
      throw const FormatException('Invalid clinical note revision');
    }
    return ExactClinicalNoteIntent(draft,seq,created);
  }
}

class ExactClinicalNoteAck {
  const ExactClinicalNoteAck({required this.conflict,this.createdAt});
  final bool conflict;
  final String? createdAt;
  static ExactClinicalNoteAck decode(Object? raw,ExactClinicalNoteIntent intent){
    final d=intent.draft;
    if(raw is! Map || raw['protocol']!=1 || raw['note_id']!=d.id ||
        raw['actor']!=d.actorId || raw['patient_id']!=d.patientId || raw['clinic_id']!=d.clinicId){
      throw const FormatException('Invalid exact clinical note acknowledgment');
    }
    if(raw['state']=='conflict') {
      return const ExactClinicalNoteAck(conflict:true);
    }
    final at=raw['created_at'];
    if((raw['state']!='applied' && raw['state']!='already_applied') ||
        at is! String || DateTime.tryParse(at)==null){
      throw const FormatException('Invalid exact clinical note acknowledgment');
    }
    return ExactClinicalNoteAck(conflict:false,createdAt:at);
  }
}
class ExactClinicalNoteCursor {
  const ExactClinicalNoteCursor(this.createdAt,this.id);
  final String createdAt,id;
}
class ExactClinicalNoteRow {
  const ExactClinicalNoteRow(this.id,this.body,this.createdAt);
  final String id,body,createdAt;
}
class ExactClinicalNotePage {
  ExactClinicalNotePage(List<ExactClinicalNoteRow> rows,this.next)
      : rows=List.unmodifiable(rows);
  final List<ExactClinicalNoteRow> rows;
  final ExactClinicalNoteCursor? next;
  static ExactClinicalNotePage decode(Object? raw,{
    required String actorId,required String patientId,required String clinicId,
    ExactClinicalNoteCursor? after,
  }){
    if(raw is! Map || raw['protocol']!=1 || raw['actor']!=actorId ||
        raw['patient_id']!=patientId || raw['clinic_id']!=clinicId ||
        raw['legacy_history_unverified']!=true || raw['rows'] is! List){
      throw const FormatException('Invalid exact clinical note page');
    }
    final items=raw['rows'] as List;
    if(items.length>20) {
      throw const FormatException('Unbounded clinical note page');
    }
    final rows=<ExactClinicalNoteRow>[];
    final ids=<String>{};
    ExactClinicalNoteCursor? prev=after;
    bool older(String at,String id,ExactClinicalNoteCursor boundary){
      final comparison=DateTime.parse(at).compareTo(DateTime.parse(boundary.createdAt));
      return comparison<0 || (comparison==0 && id.compareTo(boundary.id)<0);
    }
    for(final item in items){
      if(item is! Map || item['id'] is! String || item['body'] is! String ||
          item['created_at'] is! String){
        throw const FormatException('Invalid clinical note row');
      }
      final id=item['id'] as String, body=item['body'] as String, at=item['created_at'] as String;
      if(!RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(id) ||
          body.isEmpty || body.length>2000 || DateTime.tryParse(at)==null ||
          !ids.add(id) || (prev!=null && !older(at,id,prev))){
        throw const FormatException('Invalid clinical note order');
      }
      rows.add(ExactClinicalNoteRow(id,body,at));
      prev=ExactClinicalNoteCursor(at,id);
    }
    final cursor=raw['next'];
    if(cursor!=null && (cursor is! Map || rows.length!=20 ||
        cursor['id']!=rows.last.id || cursor['created_at']!=rows.last.createdAt)){
      throw const FormatException('Invalid clinical note cursor');
    }
    return ExactClinicalNotePage(rows,cursor==null?null:prev);
  }
}
abstract interface class ExactClinicalNoteTransport {
  Future<bool> verifyExactClinicalNoteCapability(String actorId,PatientSearchCancellation cancellation);
  Future<ExactClinicalNoteAck> applyExactClinicalNote(ExactClinicalNoteIntent intent);
  Future<ExactClinicalNotePage> fetchExactClinicalNotes({
    required String actorId,required String patientId,required String clinicId,
    ExactClinicalNoteCursor? after,required PatientSearchCancellation cancellation,
  });
}
