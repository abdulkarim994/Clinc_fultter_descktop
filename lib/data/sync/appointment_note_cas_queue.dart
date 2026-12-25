import 'dart:convert';
import '../db/local_db.dart';
import 'transport.dart';

const appointmentCasPrefix = 'qa.appointment.note.cas.v1.';
const appointmentCasReceiptPrefix = 'qa.appointment.note.receipt.v1.';
String appointmentCasKey(String owner, String id) =>
    '$appointmentCasPrefix${jsonEncode([owner,id])}';
String appointmentCasReceiptKey(String owner, String mutation) =>
    '$appointmentCasReceiptPrefix${jsonEncode([owner,mutation])}';

/// Durable local-only intent. Never sent via ordinary full-row apply_changes.
class AppointmentNoteCasIntent {
  const AppointmentNoteCasIntent({
    required this.ownerUid,required this.mutationId,required this.patientId,
    required this.clinicId,required this.appointmentId,required this.expectedSeq,
    required this.expectedHlc,required this.expectedTxid,required this.newHlc,required this.origin,
    required this.notes,
  });
  final String ownerUid,mutationId,patientId,clinicId,appointmentId;
  final int expectedSeq,expectedTxid;
  final String expectedHlc,newHlc,origin,notes;

  JsonMap toJson()=> {
    'protocol':1,'owner':ownerUid,'mutation':mutationId,'patient':patientId,
    'clinic':clinicId,'appointment':appointmentId,'seq':expectedSeq,'txid':expectedTxid,
    'base':expectedHlc,'hlc':newHlc,'origin':origin,'notes':notes,
  };

  static AppointmentNoteCasIntent decode(Object? value) {
    if(value is! Map || value['protocol']!=1) {
      throw const FormatException('Invalid appointment CAS metadata');
    }
    String field(String key,{bool allowEmpty=false}) {
      final v=value[key];
      if(v is! String || (!allowEmpty && v.isEmpty)) {
        throw const FormatException('Invalid appointment CAS metadata');
      }
      return v;
    }
    final seq=value['seq'];
    final txid=value['txid'];
    if(seq is! int || seq<=0 || txid is! int || txid<=0) {
      throw const FormatException('Invalid appointment CAS version');
    }
    return AppointmentNoteCasIntent(
      ownerUid:field('owner'),mutationId:field('mutation'),
      patientId:field('patient'),clinicId:field('clinic'),
      appointmentId:field('appointment'),expectedSeq:seq,expectedTxid:txid,
      expectedHlc:field('base'),newHlc:field('hlc'),origin:field('origin'),
      notes:field('notes',allowEmpty:true),
    );
  }

  JsonMap rpcParameters()=> {
    'p_protocol':1,'p_mutation_id':mutationId,'p_patient_id':patientId,
    'p_clinic_id':clinicId,'p_appointment_id':appointmentId,
    'p_expected_seq':expectedSeq,'p_expected_hlc':expectedHlc,
    'p_new_hlc':newHlc,'p_origin':origin,'p_notes':notes,
  };

  void persist(LocalDb db) {
    if(!db.isInTransaction || db.getOwnerUid()!=ownerUid) {
      throw StateError('CAS intent requires the current owner transaction');
    }
    db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES (?,?,?)',
      [appointmentCasKey(ownerUid,appointmentId),jsonEncode(toJson()),ownerUid]);
    db.execute('INSERT INTO sync_meta(key,value,user_id) VALUES (?,?,?)',[
      appointmentCasReceiptKey(ownerUid,mutationId),
      jsonEncode({'appointment':appointmentId,'patient':patientId,
        'clinic':clinicId,'base':expectedHlc,'seq':expectedSeq,'txid':expectedTxid,'hlc':newHlc}),
      ownerUid,
    ]);
  }
}

class AppointmentNoteCasAck {
  const AppointmentNoteCasAck({required this.conflict,this.serverSeq});
  final bool conflict;
  final int? serverSeq;

  static AppointmentNoteCasAck decode(Object? result,AppointmentNoteCasIntent request) {
    if(result is! Map || result['protocol']!=1 ||
        result['mutation_id']!=request.mutationId ||
        result['appointment_id']!=request.appointmentId) {
      throw const FormatException('Invalid appointment CAS acknowledgment');
    }
    if(result['state']=='conflict') {
      return const AppointmentNoteCasAck(conflict:true);
    }
    final seq=result['server_seq'];
    if((result['state']!='applied' && result['state']!='already_applied') ||
        seq is! int || seq<=request.expectedSeq ||
        result['applied_hlc']!=request.newHlc) {
      throw const FormatException('Invalid appointment CAS acknowledgment');
    }
    return AppointmentNoteCasAck(conflict:false,serverSeq:seq);
  }
}

abstract interface class AppointmentNoteCasTransport {
  Future<bool> verifyAppointmentNoteCasProtocol(String actorId, PatientSearchCancellation cancellation);
  Future<AppointmentNoteCasAck> applyAppointmentNoteCas(AppointmentNoteCasIntent request);
}
