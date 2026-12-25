import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart';
import '../../core/utils/uid.dart' show genId,secureSuffix;
import '../../data/cloud/exact_clinical_notes.dart';
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/sync/exact_clinical_note_queue.dart';
import '../../data/sync/transport.dart';
import '../../widgets/app_skeleton.dart';
import '../appointments/appt_lifecycle.dart' show clinicsOf;
import '../staff/staff_gate.dart' show staffSystemEnabled;
import '../staff/staff_session.dart' show currentStaffProvider,staffCan;
import 'cold_exact_clinical_note_submit.dart';

/// New exact immutable journal; independent of legacy medical/treatment config.
final exactClinicalNotePreviewProvider=Provider<bool>((ref)=>
    !ref.watch(multiClinicStartupDiagnosticProvider) &&
        ref.watch(clinicStabilizationRuntimeFlagsProvider).clinicalNotesRequested);
class ExactClinicalNotesPane extends ConsumerStatefulWidget {
  const ExactClinicalNotesPane({super.key,required this.actorId,required this.patientId,
    required this.clinicId,required this.isScopeCurrent,required this.onCommitted,
    this.active=false});
  final String actorId,patientId,clinicId;
  final bool Function() isScopeCurrent;
  final void Function(ExactClinicalNoteCommit) onCommitted;
  final bool active;
  @override
  ConsumerState<ExactClinicalNotesPane> createState()=>_ExactClinicalNotesPaneState();
}
class _ExactClinicalNotesPaneState extends ConsumerState<ExactClinicalNotesPane>{
  ExactClinicalNotePage? _page;
  ExactClinicalNoteCursor? _requested;
  PatientSearchCancellation? _readRequest,_writeRequest;
  ExactClinicalNoteDraft? _draft;
  bool _readFailed=false,_writeFailed=false,_opening=false,_refreshAfterAck=false;
  Set<String>? _previousPending;

  bool _current(){
    if(!mounted || !widget.isScopeCurrent()) {
      return false;
    }
    try{
      final auth=ref.read(authProvider), state=ref.read(membershipProvider);
      final member=state.membership,staff=ref.read(currentStaffProvider);
      return ref.read(exactClinicalNotePreviewProvider) &&
          auth is SignedIn && auth.user.uid==widget.actorId &&
          member!=null && member.isOwner && member.active && !member.isClinicScoped &&
          (member.tenantId.isEmpty || member.tenantId==widget.actorId) &&
          !state.locked && ref.read(clinicSectionAllowedProvider(ClinicSection.patientsRecords)) &&
          (staff==null ? !staffSystemEnabled(ref.read(reposProvider).settings)
            : staffCan(staff,'patients.medical')) &&
          ref.read(transportProvider) is ExactClinicalNoteTransport;
    }catch(_){return false;}
  }
  bool _canWrite(){
    if(!_current()) {
      return false;
    }
    try{
      final access=ref.read(clinicAccessProvider);
      return ref.read(onlineProvider)&&ref.read(clinicMutationAllowedProvider)&&
          !access.subscriptionExpired&&!access.isReadonly(widget.clinicId)&&
          clinicsOf(ref.read(appConfigProvider)).contains(widget.clinicId)&&
          ref.read(transportProvider) is PatientAppointmentPreflightTransport;
    }catch(_){return false;}
  }
  @override
  void initState(){
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(mounted && _current() && ref.read(onlineProvider)) {
        unawaited(_load(null));
      }
    });
  }
  Future<void> _load(ExactClinicalNoteCursor? after)async{
    if(!_current()||!ref.read(onlineProvider)||_readRequest!=null) {
      return;
    }
    final transport=ref.read(transportProvider) as ExactClinicalNoteTransport;
    final request=PatientSearchCancellation();
    bool current()=>_current()&&ref.read(onlineProvider)&&
        identical(ref.read(transportProvider),transport);
    setState((){_requested=after;_readRequest=request;_readFailed=false;});
    try{
      final page=await fetchPatientViewWithRetry<ExactClinicalNotePage>(
        cancellation:request,isCurrent:current,
        fetch:(token)=>transport.fetchExactClinicalNotes(actorId:widget.actorId,
          patientId:widget.patientId,clinicId:widget.clinicId,after:after,cancellation:token),
      );
      if(page!=null&&current()) {
        setState(()=>_page=page);
      }
    }catch(_){
      if(current()) {
        setState(()=>_readFailed=true);
      }
    }finally{
      request.cancel();
      if(mounted&&identical(_readRequest,request)){
        setState(()=>_readRequest=null);
        if(_refreshAfterAck&&current()){
          _refreshAfterAck=false;unawaited(_load(null));
        }
      }
    }
  }
  Future<void> _add()async{
    if(!_canWrite()||_opening||_writeRequest!=null) {
      return;
    }
    setState(()=>_opening=true);
    try{
      final body=await showDialog<String>(context:context,builder:(_)=>const _NoteDialog());
      if(body==null||body.isEmpty||!mounted||!_canWrite()) {
        return;
      }
      _draft=ExactClinicalNoteDraft(actorId:widget.actorId,patientId:widget.patientId,
        clinicId:widget.clinicId,id:'qa-note-${genId()}-${secureSuffix(12)}',body:body);
      await _save();
    }finally{if(mounted)setState(()=>_opening=false);}
  }
  Future<void> _save()async{
    final draft=_draft;
    if(draft==null||!_canWrite()||_writeRequest!=null) {
      return;
    }
    final sync=ref.read(syncContextProvider),request=PatientSearchCancellation();
    setState((){_writeRequest=request;_writeFailed=false;});
    try{
      final result=await submitColdExactClinicalNote(context:sync,draft:draft,
        mayCommitNow:()=>_canWrite()&&identical(ref.read(syncContextProvider),sync),
        cancellation:request);
      if(!mounted||!_current()) {
        return;
      }
      _draft=null;
      try{bumpDataRevision(ref,'patients');}catch(_){/* committed */}
      widget.onCommitted(result);
    }catch(_){if(_current())setState(()=>_writeFailed=true);}
    finally{
      request.cancel();
      if(mounted&&identical(_writeRequest,request)) {
        setState(()=>_writeRequest=null);
      }
    }
  }
  @override
  void dispose(){
    _readRequest?.cancel();_writeRequest?.cancel();_page=null;_draft=null;
    super.dispose();
  }
  @override
  Widget build(BuildContext context){
    if(!ref.watch(exactClinicalNotePreviewProvider)) {
      return const SizedBox.shrink();
    }
    final online=ref.watch(onlineProvider);
    ref.watch(authProvider);ref.watch(membershipProvider);ref.watch(currentStaffProvider);
    ref.watch(clinicAccessProvider);ref.watch(configRevProvider);
    ref.watch(syncActivityProvider.select((state)=>state.active));
    ref.listen(onlineProvider,(previous,next){
      if(next&&!(previous??false)&&_page==null) {
        unawaited(_load(null));
      }
      if(!next)_readRequest?.cancel();
    });
    if(!_current()){
      _readRequest?.cancel();_writeRequest?.cancel();_page=null;_draft=null;
      return const Text('الملاحظات السريرية غير متاحة ضمن صلاحية هذا الملف.');
    }
    final local=widget.active?ExactClinicalNoteOutbox(ref.read(localDbProvider))
        .readUnresolved(owner:widget.actorId,clinic:widget.clinicId,patient:widget.patientId)
        :const <ExactClinicalNoteLocalState>[];
    final localIds={for(final n in local)n.intent.draft.id};
    if(_previousPending!=null&&_previousPending!.difference(localIds).isNotEmpty&&online){
      _refreshAfterAck=true;
      WidgetsBinding.instance.addPostFrameCallback((_){
        if(mounted&&_current()&&_readRequest==null&&_refreshAfterAck){
          _refreshAfterAck=false;unawaited(_load(null));
        }
      });
    }
    _previousPending=localIds;
    final page=_page;
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      const Text('ملاحظات سريرية جديدة مرتبطة بمعرّف هذا المريض فقط. المعلومات الطبية والخطط القديمة لم يُتحقق من ربطها.'),
      if(_canWrite())FilledButton.icon(key:const Key('pp-exact-clinical-note-add'),
        onPressed:_opening||_writeRequest!=null||_draft!=null?null:()=>unawaited(_add()),
        icon:const Icon(Icons.note_add_outlined),
        label:Text(_writeRequest==null?'إضافة ملاحظة سريرية':'جارٍ حفظ الملاحظة…')),
      if(_writeFailed)...[
        const Text('تعذّر حفظ الملاحظة؛ تحقّق من صلاحية الملف والاتصال.',
            key:Key('pp-exact-clinical-note-save-error')),
        TextButton(onPressed:_writeRequest!=null?null:()=>unawaited(_save()),
            child:const Text('إعادة محاولة الحفظ')),
        TextButton(onPressed:_writeRequest!=null?null:()=>setState((){
          _draft=null;_writeFailed=false;
        }),child:const Text('إلغاء')),
      ],
      if(local.isNotEmpty)const Text('الملاحظات المحلية غير المؤكدة (أول 20):'),
      for(final item in local)
        Card(key:ValueKey('pp-exact-clinical-local-${item.intent.draft.id}'),
          child:ListTile(title:Text(item.intent.draft.body),subtitle:Text(
            item.blocked?'تعذّرت المزامنة؛ يلزم تحقق آمن، النص محفوظ':'بانتظار تأكيد الخادم'))),
      if(!online)const Text('بدون اتصال: الملاحظات المؤكدة سابقاً لا تُحمّل من الخادم هنا.'),
      if(_readRequest!=null&&page==null)
        const AppSkeleton(key:Key('pp-exact-clinical-note-skeleton'),variant:AppSkeletonVariant.patientCard),
      if(_readFailed)...[
        const Text('تعذّر تحميل الملاحظات المؤكدة بعد المحاولات.',key:Key('pp-exact-clinical-note-read-error')),
        TextButton(onPressed:()=>unawaited(_load(_requested)),child:const Text('إعادة تحميل')),
      ],
      if(page!=null)...[
        if(page.rows.isEmpty)const Text('لا توجد ملاحظات جديدة مؤكدة معروضة في هذه الصفحة.'),
        for(final note in page.rows)if(!localIds.contains(note.id))
          Card(key:ValueKey('pp-exact-clinical-note-${note.id}'),
            child:ListTile(title:Text(note.body),subtitle:Text(note.createdAt))),
        if(page.next!=null)TextButton(onPressed:_readRequest!=null?null:()=>unawaited(_load(page.next)),
            child:const Text('الصفحة التالية')),
        if(online)TextButton(onPressed:_readRequest!=null?null:()=>unawaited(_load(null)),
            child:const Text('تحديث الملاحظات المؤكدة')),
      ],
    ]);
  }
}
class _NoteDialog extends StatefulWidget{
  const _NoteDialog();
  @override State<_NoteDialog> createState()=>_NoteDialogState();
}
class _NoteDialogState extends State<_NoteDialog>{
  final _body=TextEditingController();
  @override void dispose(){_body.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>AlertDialog(
    title:const Text('إضافة ملاحظة سريرية'),
    content:TextField(key:const Key('pp-exact-clinical-note-body'),controller:_body,maxLength:2000,maxLines:4),
    actions:[
      TextButton(onPressed:()=>Navigator.pop(context),child:const Text('إلغاء')),
      FilledButton(key:const Key('pp-exact-clinical-note-confirm'),
        onPressed:()=>Navigator.pop(context,_body.text.trim()),child:const Text('حفظ الملاحظة')),
    ]);
}
