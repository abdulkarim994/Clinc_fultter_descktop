import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart';
import '../../core/utils/uid.dart' show genId;
import '../../data/cloud/patient_appointment_edit_preflight.dart';
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/sync/appointment_note_cas_queue.dart';
import '../../data/sync/transport.dart';
import '../staff/staff_gate.dart' show staffSystemEnabled;
import '../staff/staff_session.dart' show currentStaffProvider,staffCan;
import 'appt_lifecycle.dart' show bookingSystemOf,clinicsOf;
import 'appointment_note_conflict_resolution.dart';

/// Only rendered inside the fenced active patient profile. A pending note
/// remains local unless the authorized owner explicitly confirms a fresh
/// comparison. Generic repair never overwrites the remote note.
class AppointmentNoteConflictAction extends ConsumerStatefulWidget {
  const AppointmentNoteConflictAction({super.key,required this.owner,
    required this.clinicId,required this.patientId,required this.appointmentId,
    required this.isScopeCurrent,required this.onRebased});
  final String owner,clinicId,patientId,appointmentId;
  final bool Function() isScopeCurrent;
  final VoidCallback onRebased;
  @override
  ConsumerState<AppointmentNoteConflictAction> createState()=>_State();
}

class _State extends ConsumerState<AppointmentNoteConflictAction> {
  PatientSearchCancellation? _request;
  bool _failed=false;

  bool _allowed(){
    if(!mounted || !widget.isScopeCurrent())return false;
    try {
      final auth=ref.read(authProvider);
      final state=ref.read(membershipProvider);
      final member=state.membership;
      final cfg=ref.read(appConfigProvider);
      final staff=ref.read(currentStaffProvider);
      final repos=ref.read(reposProvider);
      final access=ref.read(clinicAccessProvider);
      final t=ref.read(transportProvider);
      return auth is SignedIn && auth.user.uid==widget.owner &&
          member!=null && member.isOwner && member.active &&
          (member.tenantId.isEmpty || member.tenantId==widget.owner) &&
          !state.locked && ref.read(clinicMutationAllowedProvider) &&
          !access.subscriptionExpired && !access.isReadonly(widget.clinicId) &&
          clinicsOf(cfg).contains(widget.clinicId) && bookingSystemOf(cfg)=='traditional' &&
          (staff==null ? !staffSystemEnabled(repos.settings) : staffCan(staff,'appointments.manage')) &&
          t is PatientAppointmentPreflightTransport && t is PatientAppointmentEditTransport &&
          t is AppointmentNoteCasTransport;
    }catch(_){return false;}
  }

  Future<void> _compare() async {
    if(!_allowed() || _request!=null)return;
    final request=PatientSearchCancellation();
    final sync=ref.read(syncContextProvider);
    final owner=widget.owner, clinic=widget.clinicId, patient=widget.patientId, id=widget.appointmentId;
    bool current()=>_allowed() && widget.owner==owner && widget.clinicId==clinic &&
        widget.patientId==patient && widget.appointmentId==id &&
        identical(ref.read(syncContextProvider),sync);
    setState((){_request=request;_failed=false;});
    try {
      final preview=await prepareAppointmentNoteRebase(context:sync,owner:owner,
        patientId:patient,clinicId:clinic,appointmentId:id,mayCommitNow:current,cancellation:request);
      if(!mounted || !current())return;
      final confirmed=await showDialog<bool>(context:context,
        builder:(dialogContext)=>Consumer(builder:(context,dialogRef,_){
          // Do not retain visible notes if the owner/membership/permission
          // changes while the modal is in front of the active profile.
          dialogRef.watch(authProvider);
          dialogRef.watch(membershipProvider);
          dialogRef.watch(accountEpochProvider);
          dialogRef.watch(clinicAccessProvider);
          dialogRef.watch(configRevProvider);
          dialogRef.watch(currentStaffProvider);
          dialogRef.watch(clinicMutationAllowedProvider);
          if(!current()) {
            return AlertDialog(
              title:const Text('انتهت صلاحية المقارنة'),
              actions:[TextButton(onPressed:()=>Navigator.pop(dialogContext,false),child:const Text('إغلاق'))]);
          }
          return AlertDialog(
            title:const Text('تعارض ملاحظة الموعد'),
            content:SingleChildScrollView(child:Column(crossAxisAlignment:CrossAxisAlignment.start,
                mainAxisSize:MainAxisSize.min,children:[
              const Text('تغيرت ملاحظة الخادم. يمكنك إبقاء تعديلك محفوظاً، أو تأكيد إرسال ملاحظتك بدلاً من ملاحظة الخادم. لن يُعدّل الموعد أو حالته.'),
              const SizedBox(height:12),const Text('ملاحظتك المحلية:'),
              SelectableText(preview.localNotes,key:const Key('pp-note-conflict-local')),
              const SizedBox(height:12),const Text('ملاحظة الخادم عند المقارنة:'),
              SelectableText(preview.serverNotes,key:const Key('pp-note-conflict-server')),
            ])),
            actions:[
              TextButton(key:const Key('pp-note-conflict-keep'),onPressed:()=>Navigator.pop(dialogContext,false),
                child:const Text('إبقاء التعديل معلقاً')),
              FilledButton(key:const Key('pp-note-conflict-confirm'),onPressed:()=>Navigator.pop(dialogContext,true),
                child:const Text('تأكيد إرسال ملاحظتي')),
            ]);
        }));
      if(confirmed!=true || !current())return;
      await confirmAppointmentNoteRebase(context:sync,preview:preview,newMutationId:genId(),
        mayCommitNow:current,cancellation:request);
      if(!current())return;
      bumpDataRevision(ref,'appointments');
      widget.onRebased();
    }catch(_){
      if(mounted && widget.isScopeCurrent())setState(()=>_failed=true);
    }finally{
      request.cancel();
      if(mounted && identical(_request,request))setState(()=>_request=null);
    }
  }

  @override
  void dispose(){_request?.cancel();super.dispose();}

  @override
  Widget build(BuildContext context){
    ref.watch(authProvider);ref.watch(membershipProvider);ref.watch(clinicAccessProvider);
    ref.watch(configRevProvider);ref.watch(currentStaffProvider);
    final online=ref.watch(onlineProvider);
    if(!widget.isScopeCurrent())return const SizedBox.shrink();
    final db=ref.read(localDbProvider);
    final pending=confirmedAppointmentNoteConflict(db,widget.owner,widget.appointmentId);
    if(pending==null || pending.patientId!=widget.patientId || pending.clinicId!=widget.clinicId) {
      return const SizedBox.shrink();
    }
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      const Text('رفض الخادم الملاحظة بسبب تعارض الإصدار؛ تعديلك محفوظ محلياً ولم يُرسل.',
          key:Key('pp-note-conflict-status')),
      TextButton(key:ValueKey('pp-note-conflict-open-${widget.appointmentId}'),
        onPressed:online && _allowed() && _request==null ? ()=>unawaited(_compare()) : null,
        child:Text(_request==null?'مراجعة التعارض':'جارٍ التحقق من التعارض…')),
      if(_failed)const Text('تعذّر تأكيد أن التعارض يخص الملاحظة وحدها. لم يتغير التعديل المحلي؛ أبقه معلقاً وأعد المحاولة بعد التحقق.',
          key:Key('pp-note-conflict-error')),
    ]);
  }
}
