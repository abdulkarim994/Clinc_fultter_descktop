import '../../core/locked_services.dart' show kReviewService;
import '../sync/transport.dart';
import 'patient_appointment_preflight.dart';

bool isExactEditableReview(JsonMap p) {
  bool zero(Object? v)=>v==null||v==false||v==0||v=='0'||v=='false'||v=='';
  bool empty(Object? v)=>v==null||v=='';
  final amount=p['amount'],date=p['date'],notes=p['notes'];
  return p['service']==kReviewService && amount is num && amount==0 &&
      empty(p['payment']) && zero(p['isDebt']) && zero(p['isPros']) &&
      zero(p['isAnalysis']) && zero(p['isDebtPayment']) &&
      empty(p['debtId']) && empty(p['analysisOf']) && empty(p['prostheticId']) &&
      empty(p['incomeDate']) && p['report']==null &&
      date is String && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(date) &&
      (notes==null||notes is String);
}

class ExactReviewNoteProof {
  const ExactReviewNoteProof(this.registry,this.record);
  final PatientAppointmentRegistryProof registry;
  final PullRow record;
  static ExactReviewNoteProof decode(Object? raw,{
    required String actor,required String patient,required String clinic,required String recordId,
  }){
    Never malformed()=>throw const FormatException('Invalid exact review proof');
    if(raw is! Map || raw['protocol']!=1 || raw['actor']!=actor ||
        raw['tenant']!=actor || raw['record'] is! Map) {
      malformed();
    }
    final registry=PatientAppointmentRegistryProof.decode({
      'version':1,'actor':actor,'tenant':actor,'scope':'exact_owner_registry',
      'registry':raw['registry'],
    },actorId:actor,patientId:patient,clinicId:clinic);
    final v=raw['record'] as Map;
    final payload=v['payload'],hlc=v['_hlc'],seq=v['server_seq'],txid=v['txid'],origin=v['_origin'];
    if(v['user_id']!=actor || v['entity']!='records' || v['id']!=recordId ||
        v['clinic_id']!=clinic || v['_deleted']!=false || payload is! Map ||
        hlc is! String || !RegExp(r'^\d+:\d+:[^:]+$').hasMatch(hlc) ||
        seq is! int || seq<=0 || txid is! int || txid<=0 || (origin!=null&&origin is! String)){
      malformed();
    }
    final map=Map<String,Object?>.from(payload);
    bool optional(String key,String expected)=>map[key]==null||map[key]==''||map[key]==expected;
    if(map['patient_id']!=patient || !optional('id',recordId) ||
        !optional('clinic',clinic)||!optional('clinic_id',clinic)||
        !optional('owner_uid',actor)||!isExactEditableReview(map)) {
      malformed();
    }
    return ExactReviewNoteProof(registry,PullRow(entity:'records',id:recordId,
      clinicId:clinic,payload:Map.unmodifiable(map),hlc:hlc,origin:origin as String?,
      deleted:false,serverSeq:seq,txid:txid));
  }
}

class ExactReviewNoteDraft {
  const ExactReviewNoteDraft({required this.actor,required this.patient,required this.clinic,
    required this.record,required this.mutation,required this.oldNotes,required this.newNotes,
    this.displayedTxid,this.displayedSeq,this.displayedHlc});
  final String actor,patient,clinic,record,mutation,oldNotes,newNotes;
  final int? displayedTxid,displayedSeq;
  final String? displayedHlc;
  void validate(){
    final remote=displayedTxid!=null && displayedTxid!>0 &&
        displayedSeq==null && displayedHlc==null;
    final local=displayedTxid==null && displayedSeq!=null && displayedSeq!>0 &&
        displayedHlc!=null && displayedHlc!.isNotEmpty;
    if([actor,patient,clinic,record].any((x)=>x.isEmpty||x.trim()!=x||x.length>512) ||
       !RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(mutation) ||
       (!remote&&!local) || newNotes.length>2000 || newNotes!=newNotes.trim() ||
       oldNotes.trim()==newNotes){
      throw const FormatException('Invalid review note edit');
    }
  }
}
class ExactReviewNoteIntent {
  const ExactReviewNoteIntent({required this.actor,required this.patient,required this.clinic,
    required this.record,required this.mutation,required this.registrySeq,
    required this.expectedSeq,required this.expectedTxid,required this.expectedHlc,
    required this.newHlc,required this.origin,required this.oldDigest,required this.notes});
  final String actor,patient,clinic,record,mutation,expectedHlc,newHlc,origin,oldDigest,notes;
  final int registrySeq,expectedSeq,expectedTxid;
  JsonMap toJson()=>{'protocol':1,'actor':actor,'patient':patient,'clinic':clinic,
    'record':record,'mutation':mutation,'registry_seq':registrySeq,'expected_seq':expectedSeq,
    'expected_txid':expectedTxid,'expected_hlc':expectedHlc,'new_hlc':newHlc,
    'origin':origin,'old_digest':oldDigest,'notes':notes};
  JsonMap rpcParameters()=>{'p_protocol':1,'p_actor_id':actor,'p_mutation_id':mutation,
    'p_patient_id':patient,'p_clinic_id':clinic,'p_record_id':record,
    'p_registry_seq':registrySeq,'p_expected_seq':expectedSeq,'p_expected_txid':expectedTxid,
    'p_expected_hlc':expectedHlc,'p_new_hlc':newHlc,'p_origin':origin,'p_notes':notes};
  static ExactReviewNoteIntent decode(Object? raw){
    if(raw is! Map||raw['protocol']!=1) {
      throw const FormatException('Invalid review note intent');
    }
    String t(String key,{bool empty=false}){
      final v=raw[key];
      if(v is! String||(!empty&&v.isEmpty)) {
        throw const FormatException('Invalid review note field');
      }
      return v;
    }
    int n(String key){
      final v=raw[key];
      if(v is! int||v<=0) {
        throw const FormatException('Invalid review note revision');
      }
      return v;
    }
    final r=ExactReviewNoteIntent(actor:t('actor'),patient:t('patient'),clinic:t('clinic'),
      record:t('record'),mutation:t('mutation'),registrySeq:n('registry_seq'),
      expectedSeq:n('expected_seq'),expectedTxid:n('expected_txid'),expectedHlc:t('expected_hlc'),
      newHlc:t('new_hlc'),origin:t('origin'),oldDigest:t('old_digest'),notes:t('notes',empty:true));
    if(!RegExp(r'^[a-f0-9]{64}$').hasMatch(r.oldDigest) || r.notes.length>2000 ||
        r.notes!=r.notes.trim()||!RegExp(r'^[A-Za-z0-9_-]{16,96}$').hasMatch(r.mutation)){
      throw const FormatException('Invalid durable review note content');
    }
    return r;
  }
}
class ExactReviewNoteAck {
  const ExactReviewNoteAck({required this.conflict,this.serverSeq});
  final bool conflict;
  final int? serverSeq;
  static ExactReviewNoteAck decode(Object? raw,ExactReviewNoteIntent r){
    if(raw is! Map||raw['protocol']!=1||raw['actor']!=r.actor||
        raw['patient_id']!=r.patient||raw['clinic_id']!=r.clinic||
        raw['record_id']!=r.record||raw['mutation_id']!=r.mutation){
      throw const FormatException('Invalid review note acknowledgment');
    }
    if(raw['state']=='conflict') {
      return const ExactReviewNoteAck(conflict:true);
    }
    final seq=raw['server_seq'];
    if((raw['state']!='applied'&&raw['state']!='already_applied')||
       seq is! int||seq<=r.expectedSeq||raw['applied_hlc']!=r.newHlc){
      throw const FormatException('Invalid review note acknowledgment');
    }
    return ExactReviewNoteAck(conflict:false,serverSeq:seq);
  }
}
abstract interface class ExactReviewNoteTransport {
  Future<ExactReviewNoteProof> fetchExactReviewNote({
    required String actor,required String patient,required String clinic,
    required String record,required PatientSearchCancellation cancellation,
  });
  Future<ExactReviewNoteAck> patchExactReviewNote(ExactReviewNoteIntent intent);
}
