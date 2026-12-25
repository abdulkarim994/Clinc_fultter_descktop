import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart';
import '../../core/utils/uid.dart' show genId;
import '../../data/cloud/patient_appointment_edit_preflight.dart';
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/sync/appointment_note_cas_queue.dart';
import '../../data/sync/transport.dart';
import '../staff/staff_gate.dart' show staffSystemEnabled;
import '../staff/staff_session.dart' show currentStaffProvider, staffCan;
import 'appt_lifecycle.dart' show bookingSystemOf, clinicsOf;
import 'cold_appointment_note_edit.dart';

/// QA-only notes action on one already-displayed eligible exact appointment.
/// No preflight on dialog open. A no-op closes without activation or a queue.
class ColdAppointmentNoteAction extends ConsumerStatefulWidget {
  const ColdAppointmentNoteAction({
    super.key,
    required this.actorId,required this.patientId,required this.clinicId,
    required this.row,required this.isScopeCurrent,required this.onCommitted,
  });

  final String actorId,patientId,clinicId;
  final PatientVisitViewRow row;
  final bool Function() isScopeCurrent;
  final void Function(ColdAppointmentNoteCommit) onCommitted;

  @override
  ConsumerState<ColdAppointmentNoteAction> createState()=>_ColdAppointmentNoteActionState();
}

class _ColdAppointmentNoteActionState extends ConsumerState<ColdAppointmentNoteAction> {
  ColdAppointmentNoteEdit? _draft;
  PatientSearchCancellation? _request;
  bool _opening=false;
  bool _failed=false;

  bool _allowed(){
    if(!mounted || !widget.isScopeCurrent() || widget.row.deleted ||
        widget.row.payload['patient_id']!=widget.patientId ||
        !isColdEditableAppointment(widget.row.payload,widget.actorId)){
      return false;
    }
    try{
      final auth=ref.read(authProvider);
      final state=ref.read(membershipProvider);
      final member=state.membership;
      final cfg=ref.read(appConfigProvider);
      final staff=ref.read(currentStaffProvider);
      final repos=ref.read(reposProvider);
      final access=ref.read(clinicAccessProvider);
      final transport=ref.read(transportProvider);
      return auth is SignedIn && auth.user.uid==widget.actorId &&
          member!=null && member.isOwner && member.active &&
          (member.tenantId.isEmpty || member.tenantId==widget.actorId) &&
          !state.locked && ref.read(clinicMutationAllowedProvider) &&
          !access.subscriptionExpired && !access.isReadonly(widget.clinicId) &&
          clinicsOf(cfg).contains(widget.clinicId) && bookingSystemOf(cfg)=='traditional' &&
          (staff==null ? !staffSystemEnabled(repos.settings) :
            staffCan(staff,'appointments.manage')) &&
          transport is PatientAppointmentPreflightTransport &&
          transport is PatientAppointmentEditTransport &&
          transport is AppointmentNoteCasTransport;
    }catch(_){return false;}
  }

  Future<void> _open() async{
    if(!_allowed() || _opening || _request!=null)return;
    final shown=widget.row;
    final old='${shown.payload['notes']??''}';
    setState(()=>_opening=true);
    try{
      final entered=await showDialog<String>(
        context:context,builder:(_)=>_AppointmentNoteDialog(initial:old),
      );
      if(entered==null || !mounted || !_allowed() ||
          shown.id!=widget.row.id || shown.txid!=widget.row.txid ||
          entered.trim()==old.trim()) {
        return;
      }
      _draft=ColdAppointmentNoteEdit(
        mutationId:genId(),actorId:widget.actorId,patientId:widget.patientId,
        clinicId:widget.clinicId,appointmentId:shown.id,displayedTxid:shown.txid,
        oldNotes:old,newNotes:entered.trim(),
      );
      await _save();
    }finally{
      if(mounted)setState(()=>_opening=false);
    }
  }

  Future<void> _save() async{
    final draft=_draft;
    if(draft==null || !_allowed() || _request!=null)return;
    final cancellation=PatientSearchCancellation();
    final sync=ref.read(syncContextProvider);
    setState((){_request=cancellation;_failed=false;});
    try{
      final committed=await submitColdAppointmentNoteEdit(
        context:sync,intent:draft,cancellation:cancellation,
        mayCommitNow:()=>_allowed() &&
            widget.row.id==draft.appointmentId && widget.row.txid==draft.displayedTxid &&
            identical(ref.read(syncContextProvider),sync),
      );
      if(!mounted || !widget.isScopeCurrent())return;
      _draft=null;
      try{
        bumpDataRevision(ref,'appointments');
        bumpDataRevision(ref,'patients');
      }catch(_){/* local edit already committed */}
      widget.onCommitted(committed);
    }catch(_){
      if(mounted && widget.isScopeCurrent()){
        setState(()=>_failed=true);
      }
    }finally{
      cancellation.cancel();
      if(mounted && identical(_request,cancellation)){
        setState(()=>_request=null);
      }
    }
  }

  @override
  void dispose(){
    _request?.cancel();
    _draft=null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context){
    ref.watch(membershipProvider);
    ref.watch(currentStaffProvider);
    ref.watch(clinicAccessProvider);
    ref.watch(configRevProvider);
    if(!_allowed())return const SizedBox.shrink();
    final busy=_request!=null;
    return Column(
      crossAxisAlignment:CrossAxisAlignment.start,
      children:[
        TextButton.icon(
          key:ValueKey('pp-cold-edit-note-${widget.row.id}'),
          onPressed:busy||_opening||_draft!=null?null:()=>unawaited(_open()),
          icon:const Icon(Icons.edit_note),
          label:Text(busy?'جارٍ حفظ الملاحظة…':'تعديل الملاحظة'),
        ),
        if(_failed)...[
          const Text('تعذّر حفظ الملاحظة؛ تحقّق من الاتصال أو تغيّر الموعد، '
              'وأعد فتحه إذا لزم الأمر.',key:Key('pp-cold-edit-note-error')),
          TextButton(
            key:const Key('pp-cold-edit-note-retry'),
            onPressed:busy?null:()=>unawaited(_save()),
            child:const Text('إعادة محاولة الحفظ'),
          ),
          TextButton(
            onPressed:busy?null:()=>setState((){_draft=null;_failed=false;}),
            child:const Text('إلغاء'),
          ),
        ],
      ],
    );
  }
}

class _AppointmentNoteDialog extends StatefulWidget{
  const _AppointmentNoteDialog({required this.initial});
  final String initial;
  @override
  State<_AppointmentNoteDialog> createState()=>_AppointmentNoteDialogState();
}

class _AppointmentNoteDialogState extends State<_AppointmentNoteDialog>{
  late final TextEditingController _controller=TextEditingController(text:widget.initial);
  @override
  void dispose(){_controller.dispose();super.dispose();}
  @override
  Widget build(BuildContext context)=>AlertDialog(
    title:const Text('تعديل ملاحظة الموعد'),
    content:SingleChildScrollView(child:Column(
      mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,
      children:[
        const Text('تُعدّل الملاحظة فقط، دون التاريخ أو حالة الموعد.'),
        TextField(key:const Key('pp-cold-edit-note-text'),controller:_controller,
          maxLength:2000,maxLines:3),
      ],
    )),
    actions:[
      TextButton(onPressed:()=>Navigator.pop(context),child:const Text('إلغاء')),
      FilledButton(key:const Key('pp-cold-edit-note-confirm'),
        onPressed:()=>Navigator.pop(context,_controller.text),
        child:const Text('حفظ الملاحظة')),
    ],
  );
}
