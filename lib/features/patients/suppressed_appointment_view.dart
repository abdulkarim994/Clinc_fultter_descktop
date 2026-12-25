/// Exact read-only server appointment page after independent cache cleanup.
/// One memory-only page, cancels on departure, no mutation/cache promotion.
library;
import 'dart:async';
import 'package:flutter/material.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../widgets/app_skeleton.dart';

class SuppressedAppointmentView extends StatefulWidget {
  const SuppressedAppointmentView({super.key,required this.transport,
    required this.owner,required this.clinic,required this.patient,required this.isScopeCurrent});
  final PatientSectionViewTransport transport;
  final String owner,clinic,patient;
  final bool Function() isScopeCurrent;
  @override
  State<SuppressedAppointmentView> createState()=>_SuppressedAppointmentViewState();
}
class _SuppressedAppointmentViewState extends State<SuppressedAppointmentView> {
  late final PatientVisitViewSession session;
  @override
  void initState() {
    super.initState();
    session=PatientVisitViewSession(transport:PatientSectionViewAdapter(widget.transport,PatientViewSection.appointments),
      patientId:widget.patient,tenantId:widget.owner,clinicId:widget.clinic,
      isScopeCurrent:()=>mounted && widget.isScopeCurrent(),onChanged:(){if(mounted) setState((){});});
    WidgetsBinding.instance.addPostFrameCallback((_) {if(mounted && widget.isScopeCurrent()) unawaited(session.open());});
  }
  @override
  void dispose() {session.close();super.dispose();}
  @override
  Widget build(BuildContext context) {
    final page=session.page;
    return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
      const Text('المواعيد المؤكدة من الخادم (عرض مؤقت بعد تنظيف النسخة المحلية؛ دون تخزين دائم). التعديلات المحلية معروضة أعلاه بصورة منفصلة.',
          key:Key('pp-independent-appointment-ephemeral')),
      if(session.isLoading && page==null)
        const AppSkeleton(variant:AppSkeletonVariant.patientCard,itemCount:2),
      if(page!=null) ...[
        if(page.visibleRows.isEmpty) const Text('لا مواعيد مؤكدة معروضة في هذه الصفحة.'),
        for(final row in page.visibleRows) Card(child:ListTile(
          title:Text('${row.payload['service']??'موعد'}'),
          subtitle:Text('${row.payload['date']??''} ${row.payload['time']??''}'))),
        if(page.next!=null) TextButton(onPressed:session.isLoading?null:()=>unawaited(session.next()),
            child:const Text('صفحة الخادم التالية')),
      ],
      if(session.hasError) ...[
        const Text('تعذّر تحميل مواعيد الخادم'),
        TextButton(onPressed:()=>unawaited(session.retry()),child:const Text('إعادة تحميل المواعيد')),
      ],
    ]);
  }
}
