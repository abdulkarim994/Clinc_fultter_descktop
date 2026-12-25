import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart';
import '../../core/utils/uid.dart' show genId,secureSuffix;
import '../../data/cloud/exact_review_note.dart';
import '../../data/cloud/patient_visit_view.dart' show PatientVisitViewRow;
import '../../data/db/local_db.dart';
import '../../data/sync/exact_review_note_queue.dart';
import '../../data/sync/transport.dart';
import '../appointments/appt_lifecycle.dart' show clinicsOf;
import '../staff/staff_gate.dart' show staffSystemEnabled;
import '../staff/staff_session.dart' show currentStaffProvider,staffCan;
import 'cold_review_note_edit.dart';

final exactReviewNotePreviewProvider=Provider<bool>((ref)=>
    const bool.fromEnvironment('PATIENT_EXACT_REVIEW_NOTE_PREVIEW'));

class ExactReviewNoteAction extends ConsumerStatefulWidget {
  const ExactReviewNoteAction({super.key,required this.actor,required this.patient,
      required this.clinic,required this.recordId,required this.isScopeCurrent,
      required this.onCommitted,this.coldRow,this.canonicalNotes});
  final String actor,patient,clinic,recordId;
  final bool Function() isScopeCurrent;
  final void Function(ReviewNoteCommit) onCommitted;
  /// Absent for an active local row: consult one exact record only when the
  /// edit form opens. The actual server proof still waits until confirmation.
  final PatientVisitViewRow? coldRow;
  final String? canonicalNotes;
  @override
  ConsumerState<ExactReviewNoteAction> createState()=>_ExactReviewNoteActionState();
}
class _ExactReviewNoteActionState extends ConsumerState<ExactReviewNoteAction>{
  ExactReviewNoteDraft? _draft;
  PatientSearchCancellation? _request;
  bool _opening=false,_failed=false;
  bool _visible(){
    if(!mounted||!widget.isScopeCurrent()) {
      return false;
    }
    try{
      final auth=ref.read(authProvider),state=ref.read(membershipProvider);
      final member=state.membership,staff=ref.read(currentStaffProvider);
      return ref.read(exactReviewNotePreviewProvider)&&
          auth is SignedIn&&auth.user.uid==widget.actor&&
          member!=null&&member.isOwner&&member.active&&!member.isClinicScoped&&
          (member.tenantId.isEmpty||member.tenantId==widget.actor)&&!state.locked&&
          ref.read(clinicSectionAllowedProvider(ClinicSection.patientsRecords))&&
          (staff==null?!staffSystemEnabled(ref.read(reposProvider).settings):
            staffCan(staff,'records.edit'));
    }catch(_){return false;}
  }
  bool _allowed(){
    if(!_visible()) {
      return false;
    }
    try{
      final access=ref.read(clinicAccessProvider);
      return ref.read(onlineProvider)&&ref.read(clinicMutationAllowedProvider)&&
          !access.subscriptionExpired&&!access.isReadonly(widget.clinic)&&
          clinicsOf(ref.read(appConfigProvider)).contains(widget.clinic)&&
          ref.read(transportProvider) is ExactReviewNoteTransport;
    }catch(_){return false;}
  }
  Future<void> _open()async{
    if(!_allowed()||_opening||_request!=null) {
      return;
    }
    setState((){_opening=true;_failed=false;});
    try{
      final cold=widget.coldRow;
      late String old;
      int? txid,seq;String? hlc;
      if(cold!=null){
        if(cold.deleted||cold.id!=widget.recordId||!isExactEditableReview(cold.payload)){
          throw StateError('Review unavailable');
        }
        old='${cold.payload['notes']??''}';txid=cold.txid;
      }else{
        final db=ref.read(localDbProvider);
        final row=db.queryFirst('''SELECT * FROM records WHERE id=? AND owner_uid=?
          AND clinic_id=? AND patient_id=? AND _deleted=0 AND _dirty=0 LIMIT 1''',
          [widget.recordId,widget.actor,widget.clinic,widget.patient]);
        if(row==null||db.getOwnerUid()!=widget.actor||row['server_seq'] is! int||row['_hlc'] is! String){
          throw StateError('Local exact review unavailable');
        }
        final parsed=parseRowDataInPlace(Map<String,Object?>.from(row));
        if(parsed['id']!=widget.recordId||parsed['patient_id']!=widget.patient||
          parsed['clinic_id']!=widget.clinic||!isExactEditableReview(parsed)){
          throw StateError('Local exact review mismatch');
        }
        old='${parsed['notes']??''}';seq=row['server_seq'] as int;hlc=row['_hlc'] as String;
      }
      if(!mounted||!_allowed()) {
        return;
      }
      final next=await showDialog<String>(context:context,builder:(_)=>_ReviewNoteDialog(old));
      if(next==null||next==old.trim()||!mounted||!_allowed()) {
        return;
      }
      _draft=ExactReviewNoteDraft(actor:widget.actor,patient:widget.patient,clinic:widget.clinic,
        record:widget.recordId,mutation:'review-${genId()}-${secureSuffix(12)}',oldNotes:old,newNotes:next,
        displayedTxid:txid,displayedSeq:seq,displayedHlc:hlc);
      await _save();
    }catch(_){if(mounted&&_visible())setState(()=>_failed=true);}
    finally{if(mounted)setState(()=>_opening=false);}
  }
  Future<void> _save()async{
    final draft=_draft;
    if(draft==null||!_allowed()||_request!=null) {
      return;
    }
    final sync=ref.read(syncContextProvider),request=PatientSearchCancellation();
    setState((){_request=request;_failed=false;});
    try{
      final result=await submitExactReviewNoteEdit(context:sync,draft:draft,
        cancellation:request,mayCommitNow:()=>_allowed()&&identical(ref.read(syncContextProvider),sync));
      if(!mounted||!_visible()) {
        return;
      }
      _draft=null;
      try{bumpDataRevision(ref,'records');bumpDataRevision(ref,'patients');}catch(_){/* durable */}
      widget.onCommitted(result);
    }catch(_){if(mounted&&_visible())setState(()=>_failed=true);}
    finally{
      request.cancel();
      if(mounted&&identical(_request,request)) {
        setState(()=>_request=null);
      }
    }
  }
  @override
  void dispose(){_request?.cancel();_draft=null;super.dispose();}
  @override
  Widget build(BuildContext context){
    if(!ref.watch(exactReviewNotePreviewProvider)) {
      return const SizedBox.shrink();
    }
    ref.watch(onlineProvider);ref.watch(authProvider);ref.watch(membershipProvider);
    ref.watch(currentStaffProvider);ref.watch(clinicAccessProvider);ref.watch(configRevProvider);
    ref.watch(syncActivityProvider.select((state)=>state.active));
    if(!_visible()){_request?.cancel();_draft=null;return const SizedBox.shrink();}
    if(widget.coldRow==null){
      final overlay=ReviewNoteOutbox(ref.read(localDbProvider)).read(owner:widget.actor,
        patient:widget.patient,clinic:widget.clinic,record:widget.recordId);
      if(overlay!=null){
        return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text(overlay.intent.notes,key:ValueKey('pp-review-overlay-${widget.recordId}')),
          Text(overlay.blocked?'تعذّر تأكيد التعديل؛ الملاحظة محفوظة بانتظار تحقق آمن':
              'الملاحظة المعدّلة بانتظار تأكيد الخادم'),
        ]);
      }
    }
    // Acknowledged notes remain visible after the overlay is removed, even
    // offline. Opening the form still requires the same exact mutation proof.
    final notes = widget.coldRow?.payload['notes'] ?? widget.canonicalNotes;
    final noteText = notes is String && notes.isNotEmpty
        ? Text(notes, key: ValueKey('pp-review-canonical-${widget.recordId}'),
            maxLines: 4, overflow: TextOverflow.ellipsis)
        : null;
    if(!_allowed()) {
      return noteText ?? const SizedBox.shrink();
    }
    return Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
      if (noteText != null) noteText,
      TextButton(key:ValueKey('pp-review-note-edit-${widget.recordId}'),
        onPressed:_request!=null||_opening||_draft!=null?null:()=>unawaited(_open()),
        child:Text(_request==null?'تعديل ملاحظة المراجعة':'جارٍ حفظ الملاحظة…')),
      if(_failed)...[
        const Text('تعذّر حفظ الملاحظة؛ تحقّق من الاتصال والإصدار والصلاحيات.',
            key:Key('pp-review-note-error')),
        if(_draft!=null)
          TextButton(onPressed:_request!=null?null:()=>unawaited(_save()),
            child:const Text('إعادة محاولة الحفظ')),
        TextButton(onPressed:_request!=null?null:()=>setState((){
          _draft=null;_failed=false;
        }),child:const Text('إلغاء')),
      ],
    ]);
  }
}
class _ReviewNoteDialog extends StatefulWidget{
  const _ReviewNoteDialog(this.old);
  final String old;
  @override State<_ReviewNoteDialog> createState()=>_ReviewNoteDialogState();
}
class _ReviewNoteDialogState extends State<_ReviewNoteDialog>{
  late final _controller=TextEditingController(text:widget.old);
  @override void dispose(){_controller.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>AlertDialog(
    title:const Text('تعديل ملاحظة المراجعة (بدون تغيير مالي)'),
    content:TextField(key:const Key('pp-review-note-text'),controller:_controller,maxLines:4,maxLength:2000),
    actions:[
      TextButton(onPressed:()=>Navigator.pop(context),child:const Text('إلغاء')),
      FilledButton(key:const Key('pp-review-note-confirm'),onPressed:()=>Navigator.pop(context,_controller.text.trim()),
        child:const Text('حفظ الملاحظة')),
    ]);
}
