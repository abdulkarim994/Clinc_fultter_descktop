import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/cloud/exact_clinical_notes.dart';
import '../../data/cloud/exact_review_note.dart';
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/db/active_patient_cache.dart';
import '../../data/repositories/active_patient_local_reader.dart';
import 'active_cached_patient_pane.dart';
import 'exact_clinical_notes_pane.dart';
import 'cold_exact_clinical_note_submit.dart';
import 'patients_tab.dart' show patientsRevProvider;
import '../../data/sync/transport.dart';
import '../../widgets/app_skeleton.dart';
import '../appointments/cold_appointment_action.dart';
import '../appointments/cold_appointment_note_action.dart';
import '../appointments/cold_appointment_note_edit.dart';
import '../../data/cloud/patient_appointment_edit_preflight.dart';
import '../../data/sync/appointment_note_cas_queue.dart';
import '../appointments/cold_appointment_submit.dart';
import '../records/cold_review_action.dart';
import '../records/cold_review_submit.dart';
import '../records/cold_review_note_edit.dart';
import '../records/exact_review_note_action.dart';
import '../xrays/cold_exact_xray_action.dart';
import '../xrays/cold_exact_xray_submit.dart';

/// Developer-only rollout. Default remains the established editable profile
/// until an exact-ID first committed mutation is safe for a cold file.
final patientExactReadOnlyPreviewProvider = Provider<bool>((ref) =>
    ref.watch(clinicStabilizationRuntimeFlagsProvider).exactProfileRequested ||
    // Never expose an unrestricted legacy profile on a partial replica.
    // Use the exact session context already used by the route, rather than
    // constructing a second admission/transport graph.
    ref.watch(syncContextProvider).sparseReplication);

/// Shared phone/desktop QA route. Cold profiles are ephemeral; only an
/// already-committed exact active generation uses the bounded local pane.
/// Neither branch is an unrestricted legacy editor.
class CloudPatientProfile extends ConsumerStatefulWidget {
  const CloudPatientProfile({
    super.key,
    required this.patientId,
    required this.clinicId,
  });
  final String patientId;
  final String clinicId;

  @override
  ConsumerState<CloudPatientProfile> createState() =>
      _CloudPatientProfileState();
}

class _CloudPatientProfileState extends ConsumerState<CloudPatientProfile> {
  ActiveLocalSection? _committedSection;
  String? _commitBanner;

  @override
  void didUpdateWidget(covariant CloudPatientProfile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.patientId != widget.patientId ||
        oldWidget.clinicId != widget.clinicId) {
      _committedSection = null;
      _commitBanner = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(multiClinicStartupDiagnosticProvider)) {
      return Scaffold(
        appBar:AppBar(title:const Text('ملف المريض')),
        body:const Center(child:Text('الملف غير متاح أثناء تشخيص الإقلاع للقراءة فقط.')),
      );
    }
    final patientId = widget.patientId;
    final clinicId = widget.clinicId;
    final preview = ref.watch(patientExactReadOnlyPreviewProvider);
    final clinicalPreview = ref.watch(exactClinicalNotePreviewProvider);
    final reviewNotePreview = ref.watch(exactReviewNotePreviewProvider);
    ref.watch(patientsRevProvider);
    final db = ref.watch(localDbProvider);
    final auth = ref.watch(authProvider);
    final state = ref.watch(membershipProvider);
    final epoch = ref.watch(accountEpochProvider);
    final transport = ref.watch(transportProvider);
    final allowed = ref.watch(
      clinicSectionAllowedProvider(ClinicSection.patientsRecords),
    );
    final financeAllowed = ref.watch(
      clinicSectionAllowedProvider(ClinicSection.finance),
    );
    final membership = state.membership;
    if (auth is! SignedIn ||
        membership == null ||
        !membership.active ||
        state.locked ||
        !allowed ||
        patientId.isEmpty || patientId.trim() != patientId ||
        clinicId.isEmpty || clinicId.trim() != clinicId ||
        (membership.isClinicScoped &&
            !membership.clinics.contains(clinicId))) {
      return Scaffold(
        appBar: AppBar(title: const Text('ملف المريض')),
        body: const Center(
          child: Text(
            'الملف للعرض فقط؛ تعذّر تأكيد صلاحية الحساب أو خدمة القراءة.',
            key: Key('pp-cloud-unavailable'),
          ),
        ),
      );
    }
    final actor = auth.user.uid;
    final tenant = membership.tenantId.isEmpty ? actor : membership.tenantId;
    final clinicalAllowed = preview && clinicalPreview && membership.isOwner &&
        transport is ExactClinicalNoteTransport;
    final reviewNoteAllowed = preview && reviewNotePreview && membership.isOwner &&
        transport is ExactReviewNoteTransport;
    final scope = (actor, tenant, epoch, membership.permissionEpoch,
        db, clinicId, patientId, financeAllowed, transport, preview,
        membership.isOwner, membership.isClinicScoped, clinicalPreview, reviewNotePreview);
    bool isCurrent({bool requireTransport = false}) {
      try {
        final nowAuth = ref.read(authProvider);
        final nowState = ref.read(membershipProvider);
        final nowMember = nowState.membership;
        return mounted && widget.patientId == patientId &&
            widget.clinicId == clinicId &&
            ref.read(patientExactReadOnlyPreviewProvider) == preview &&
            ref.read(exactClinicalNotePreviewProvider) == clinicalPreview &&
            ref.read(exactReviewNotePreviewProvider) == reviewNotePreview &&
            nowAuth is SignedIn &&
            nowAuth.user.uid == actor &&
            nowMember != null &&
            nowMember.active &&
            nowMember.isOwner == membership.isOwner &&
            nowMember.isClinicScoped == membership.isClinicScoped &&
            !nowState.locked &&
            (!nowMember.isClinicScoped || nowMember.clinics.contains(clinicId)) &&
            (nowMember.tenantId.isEmpty ? actor : nowMember.tenantId) == tenant &&
            nowMember.permissionEpoch == membership.permissionEpoch &&
            ref.read(accountEpochProvider) == epoch &&
            ref.read(clinicSectionAllowedProvider(ClinicSection.patientsRecords)) &&
            ref.read(clinicSectionAllowedProvider(ClinicSection.finance)) == financeAllowed &&
            identical(ref.read(localDbProvider), db) &&
            (!requireTransport || identical(ref.read(transportProvider), transport));
      } catch (_) {
        return false;
      }
    }

    if (preview) {
      // Exact activity is created only by a committed write. Cold viewing
      // cannot promote itself. If the active marker exists but its scope
      // cannot be verified, fail closed rather than open a legacy editor or
      // redownload the archive.
      Map<String, Object?>? marker;
      try {
        if (db.getOwnerUid() != actor) {
          throw StateError('Local account scope unavailable');
        }
        marker = ActivePatientCache(db).activity(
          clinicId: clinicId, patientId: patientId,
        );
      } catch (_) {
        return Scaffold(
          appBar: AppBar(title: const Text('ملف المريض')),
          body: const Center(child: Text(
            'تعذّر تأكيد نطاق الحساب المحلي.',
            key: Key('pp-cloud-unavailable'),
          )),
        );
      }
      if (marker != null) {
        final generation = marker['generation'];
        final reader = generation is String
            ? ActivePatientLocalReader.open(
                db: db, ownerUid: actor, clinicId: clinicId,
                patientId: patientId, generation: generation,
                isScopeCurrent: () => isCurrent(),
                financeAllowed: financeAllowed,
                xraysAllowed: !membership.isClinicScoped,
                reviewNotesAllowed: reviewNoteAllowed,
              )
            : null;
        if (reader == null) {
          return Scaffold(
            appBar: AppBar(title: const Text('ملف المريض')),
            body: const Center(child: Text(
              'تعذّر تأكيد نطاق الملف النشط المحلي؛ لم يُطلب تنزيل السجلات.',
              key: Key('pp-cloud-unavailable'),
            )),
          );
        }
        return ActiveCachedPatientPane(
          key: ValueKey((actor, tenant, epoch, membership.permissionEpoch,
              db, clinicId, patientId, generation, financeAllowed,
              !membership.isClinicScoped, clinicalAllowed, reviewNoteAllowed)),
          reader: reader,
          initialSection: _committedSection,
          commitBanner: _commitBanner,
          showClinicalNotes: clinicalAllowed,
          showReviewNoteEdit: reviewNoteAllowed,
          allowScopedAppend: membership.isOwner &&
              transport is PatientAppointmentPreflightTransport,
        );
      }
    }
    if (transport is! PatientVisitViewTransport ||
        transport is! PatientExactSummaryTransport) {
      return Scaffold(
        appBar: AppBar(title: const Text('ملف المريض')),
        body: const Center(child: Text(
          'الملف للعرض فقط؛ خدمة القراءة غير متاحة.',
          key: Key('pp-cloud-unavailable'),
        )),
      );
    }
    final canFirstCommit = preview && membership.isOwner &&
        transport is PatientAppointmentPreflightTransport;
    return PatientExactReadOnlyPane(
      key: ValueKey(scope),
      summaryTransport: transport as PatientExactSummaryTransport,
      visitsTransport: transport as PatientVisitViewTransport,
      sectionsTransport: transport is PatientSectionViewTransport
          ? transport as PatientSectionViewTransport
          : null,
      xraysAllowed: !membership.isClinicScoped,
      actorId: actor,
      tenantId: tenant,
      patientId: patientId,
      clinicId: clinicId,
      financeAllowed: financeAllowed,
      isScopeCurrent: () => isCurrent(requireTransport: true),
      allowColdReview: canFirstCommit,
      onReviewNoteCommitted: reviewNoteAllowed ? (result) {
        if (!mounted || !isCurrent()) return;
        setState(() {
          _committedSection=ActiveLocalSection.records;
          _commitBanner='review-note';
        });
      } : null,
      showClinicalNotes: clinicalAllowed,
      onClinicalNoteCommitted: clinicalAllowed ? (result) {
        if (!mounted || !isCurrent()) return;
        setState(() {
          _committedSection = null;
          _commitBanner = 'clinical-note';
        });
      } : null,
      onXrayCommitted: canFirstCommit && !membership.isClinicScoped ? (result) {
        if (!mounted || !isCurrent()) return;
        setState(() {
          _committedSection = ActiveLocalSection.xrays;
          _commitBanner = 'xray';
        });
      } : null,
      onReviewCommitted: canFirstCommit ? (result) {
        if (!mounted || !isCurrent()) return;
        setState(() {
          _committedSection = ActiveLocalSection.records;
          _commitBanner = 'review';
        });
      } : null,
      onAppointmentNoteCommitted: canFirstCommit &&
          transport is PatientAppointmentEditTransport &&
          transport is AppointmentNoteCasTransport ? (result) {
        if (!mounted || !isCurrent()) return;
        setState(() {
          _committedSection = ActiveLocalSection.appointments;
          _commitBanner = 'appointment-note';
        });
      } : null,
      onAppointmentCommitted: canFirstCommit ? (result) {
        if (!mounted || !isCurrent()) return;
        setState(() {
          _committedSection = ActiveLocalSection.appointments;
          _commitBanner = 'appointment';
        });
      } : null,
    );
  }
}

/// In-memory scalar summary and one visit page. A section is opened on demand;
/// closing the section releases its rows and cancels outstanding work.
class PatientExactReadOnlyPane extends StatefulWidget {
  const PatientExactReadOnlyPane({
    super.key,
    required this.summaryTransport,
    required this.visitsTransport,
    this.sectionsTransport,
    this.xraysAllowed = false,
    this.allowColdReview = false,
    required this.actorId,
    required this.tenantId,
    required this.patientId,
    required this.clinicId,
    required this.financeAllowed,
    required this.isScopeCurrent,
    this.onAppointmentCommitted,
    this.onAppointmentNoteCommitted,
    this.onReviewCommitted,
    this.onReviewNoteCommitted,
    this.onXrayCommitted,
    this.showClinicalNotes = false,
    this.onClinicalNoteCommitted,
  });
  final PatientExactSummaryTransport summaryTransport;
  final PatientVisitViewTransport visitsTransport;
  final PatientSectionViewTransport? sectionsTransport;
  final bool xraysAllowed;
  final bool allowColdReview;
  final String actorId;
  final String tenantId;
  final String patientId;
  final String clinicId;
  final bool financeAllowed;
  final bool Function() isScopeCurrent;
  final void Function(ColdAppointmentCommit)? onAppointmentCommitted;
  final void Function(ColdAppointmentNoteCommit)? onAppointmentNoteCommitted;
  final void Function(ColdReviewCommit)? onReviewCommitted;
  final void Function(ReviewNoteCommit)? onReviewNoteCommitted;
  final void Function(ColdExactXrayCommit)? onXrayCommitted;
  final bool showClinicalNotes;
  final void Function(ExactClinicalNoteCommit)? onClinicalNoteCommitted;

  @override
  State<PatientExactReadOnlyPane> createState() => _PatientExactReadOnlyPaneState();
}

class _PatientExactReadOnlyPaneState extends State<PatientExactReadOnlyPane> {
  PatientExactSummary? _summary;
  PatientSearchCancellation? _summaryRequest;
  bool _summaryFailed = false;
  PatientVisitViewSession? _visits;
  String _openSection = 'summary';
  ColdReviewCommit? _localReview;

  bool get _valid => mounted && widget.isScopeCurrent();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_valid) unawaited(_loadSummary());
    });
  }

  Future<void> _loadSummary() async {
    if (!_valid || _summaryRequest != null) return;
    final cancellation = PatientSearchCancellation();
    setState(() {
      _summaryRequest = cancellation;
      _summaryFailed = false;
    });
    try {
      final summary = await fetchPatientViewWithRetry<PatientExactSummary>(
        cancellation: cancellation,
        isCurrent: () => _valid,
        fetch: (request) => widget.summaryTransport.fetchPatientExactSummary(
          actorId: widget.actorId,
          tenantId: widget.tenantId,
          patientId: widget.patientId,
          clinicId: widget.clinicId,
          cancellation: request,
        ),
      );
      if (_valid && identical(_summaryRequest, cancellation) && summary != null) {
        setState(() => _summary = summary);
      }
    } catch (_) {
      if (_valid && identical(_summaryRequest, cancellation)) {
        setState(() => _summaryFailed = true);
      }
    } finally {
      cancellation.cancel();
      if (mounted && identical(_summaryRequest, cancellation)) {
        setState(() => _summaryRequest = null);
      }
    }
  }

  void _section(String section) {
    if (!_valid || _openSection == section || _summary == null) return;
    _visits?.close();
    _visits = null;
    setState(() => _openSection = section);
    if (section == 'summary' || section == 'clinical-notes') return;
    final PatientVisitViewTransport transport;
    if (section == 'records') {
      transport = widget.visitsTransport;
    } else {
      final available = widget.sectionsTransport;
      if (available == null) return;
      transport = PatientSectionViewAdapter(
        available, PatientViewSection.values.byName(section),
      );
    }
    final session = PatientVisitViewSession(
      transport: transport,
      patientId: widget.patientId,
      tenantId: widget.tenantId,
      clinicId: widget.clinicId,
      isScopeCurrent: () => _valid,
      onChanged: () {
        if (_valid) setState(() {});
      },
    );
    _visits = session;
    unawaited(session.open());
  }

  @override
  void dispose() {
    _summaryRequest?.cancel();
    _summary = null;
    _visits?.close();
    _visits = null;
    super.dispose();
  }

  static String _money(int cents) {
    final sign = cents < 0 ? '-' : '';
    final value = cents.abs();
    return '$sign${value ~/ 100}.${(value % 100).toString().padLeft(2, '0')}';
  }

  Widget _summaryBody(PatientExactSummary summary) {
    final paid = summary.paidCents;
    final gross = summary.grossCents;
    final remaining = summary.remainingCents;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (summary.fileCode.isNotEmpty) Text('رقم الملف: ${summary.fileCode}'),
        if (summary.phone.isNotEmpty) Text('الهاتف: ${summary.phone}'),
        const SizedBox(height: 12),
        if (widget.financeAllowed)
          if (paid == null || gross == null || remaining == null)
            const Text('المبالغ غير متاحة دون التحقق من القيود المالية.',
                key: Key('pp-cloud-money-unavailable'))
          else
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('المدفوع المرتبط بالمعرّف: ${_money(paid)}',
                        key: const Key('pp-cloud-known-paid')),
                    Text('إجمالي المرتبط بالمعرّف: ${_money(gross)}'),
                    Text('المتبقي المرتبط بالمعرّف: ${_money(remaining)}'),
                    const Text('مبالغ جزئية معروفة وليست رصيداً نهائياً.',
                        key: Key('pp-cloud-money-not-final')),
                  ],
                ),
              ),
            ),
        const SizedBox(height: 8),
        const Text('قد توجد سجلات تاريخية غير مرتبطة بمعرّف المريض؛ لم يُتحقق من اكتمال الملف.',
            key: Key('pp-cloud-legacy-unverified')),
        if (summary.hasUnlinkedNameMatches)
          const Text('توجد سجلات باسم مماثل لم تُنسب تلقائياً إلى هذا الملف.'),
      ],
    );
  }

  List<Widget> _visitBody(PatientExactSummary summary) {
    final session = _visits;
    final page = session?.page;
    final visible = page?.visibleRows.toList() ?? const <PatientVisitViewRow>[];
    final visits = _openSection == 'records';
    final knownCount = visits ? summary.exactVisibleRecordCount : null;
    final label = switch (_openSection) {
      'prosthetics' => 'التركيبات',
      'debts' => 'الديون',
      'appointments' => 'المواعيد',
      'xrays' => 'الأشعة',
      _ => 'السجلات',
    };
    return [
      Text('$label المرتبطة بالمعرّف فقط؛ قد لا تشمل كل التاريخ.'),
      if (knownCount != null)
        Text('السجلات المرتبطة: $knownCount • المعروض في الصفحة: ${visible.length}',
            key: const Key('pp-cloud-exact-record-progress')),
      if (_openSection == 'xrays')
        const Text('بيانات المرفقات فقط، دون تنزيل الصور التاريخية تلقائياً.'),
      if (session?.isLoading == true && page == null)
        AppSkeleton(
          key: const Key('pp-cloud-visits-skeleton'),
          variant: AppSkeletonVariant.patientCard,
          itemCount: (knownCount ?? 1).clamp(1, 3).toInt(),
        ),
      if (page != null) ...[
        if (visible.isEmpty)
          const Text('لا سجلات معروضة في هذه الصفحة.',
              key: Key('pp-cloud-visits-empty')),
        for (final row in visible)
          Card(
            key: ValueKey('pp-cloud-visit-${row.id}'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  title: Text('${row.payload['service'] ?? row.payload['name'] ?? row.payload['type'] ?? label}'),
                  subtitle: Text('${row.payload['date'] ?? row.payload['created_at'] ?? ''}'),
                ),
                if (_openSection == 'records' &&
                    widget.onReviewNoteCommitted != null && isExactEditableReview(row.payload))
                  ExactReviewNoteAction(key:ValueKey(('review-note',row.id,row.txid)),
                    actor:widget.actorId,patient:widget.patientId,clinic:widget.clinicId,
                    recordId:row.id,coldRow:row,isScopeCurrent:()=>_valid,
                    onCommitted:widget.onReviewNoteCommitted!),
                if (_openSection == 'appointments' &&
                    widget.onAppointmentNoteCommitted != null &&
                    isColdEditableAppointment(row.payload, widget.actorId))
                  ColdAppointmentNoteAction(
                    key: ValueKey((row.id,row.txid)),
                    actorId: widget.actorId,patientId: widget.patientId,
                    clinicId: widget.clinicId,row: row,isScopeCurrent: () => _valid,
                    onCommitted: widget.onAppointmentNoteCommitted!,
                  ),
              ],
            ),
          ),
        if (page.next != null)
          TextButton(
            key: const Key('pp-cloud-visits-more'),
            onPressed: session?.isLoading == true ? null : () => unawaited(session!.next()),
            child: Text(session?.isLoading == true ? 'جارٍ التحميل…' : 'الصفحة التالية'),
          ),
      ],
      if (session?.hasError == true)
        Column(
          children: [
            const Text('تعذّر تحميل السجلات بعد المحاولات.', key: Key('pp-cloud-visits-error')),
            TextButton(
              key: const Key('pp-cloud-visits-retry'),
              onPressed: () => unawaited(session!.retry()),
              child: const Text('إعادة تحميل'),
            ),
          ],
        ),
      const Text('الربط التاريخي غير مكتمل التحقق. لا تُنسب سجلات الأسماء المتشابهة تلقائياً.'),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final summary = _valid ? _summary : null;
    return Scaffold(
      appBar: AppBar(title: Text(summary?.name.isNotEmpty == true ? summary!.name : 'ملف المريض')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (!_valid || _localReview == null)
              const Text('عرض مؤقت فقط؛ لا تُحفظ السجلات على الجهاز.',
                  key: Key('pp-cloud-view-only'))
            else
              const Text('تم حفظ المراجعة محلياً وتفعيل ملف المريض. '
                  'تأكيد الخادم غير متحقق في هذا العرض؛ بقية الملف للعرض المؤقت حتى التحقق.',
                  key: Key('pp-cold-review-committed')),
            if (!_valid)
              const Text('تعذّر تأكيد صلاحية الملف.', key: Key('pp-cloud-unavailable'))
            else if (summary == null) ...[
              if (_summaryFailed) ...[
                const Text('تعذّر تحميل الملخص بعد المحاولات.', key: Key('pp-cloud-summary-error')),
                TextButton(key: const Key('pp-cloud-summary-retry'),
                    onPressed: () => unawaited(_loadSummary()), child: const Text('إعادة تحميل')),
              ] else
                const AppSkeleton(key: Key('pp-cloud-summary-skeleton'), variant: AppSkeletonVariant.patientCard),
            ] else ...[
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(label: const Text('الملخص'), selected: _openSection == 'summary',
                      onSelected: (_) => _section('summary')),
                  if (widget.showClinicalNotes && widget.onClinicalNoteCommitted != null)
                    ChoiceChip(key: const Key('pp-cloud-open-clinical-notes'),
                        label: const Text('ملاحظات سريرية'),
                        selected: _openSection == 'clinical-notes',
                        onSelected: (_) => _section('clinical-notes')),
                  ChoiceChip(key: const Key('pp-cloud-open-visits'), label: const Text('السجلات'),
                      selected: _openSection == 'records', onSelected: (_) => _section('records')),
                  if (widget.sectionsTransport != null) ...[
                    ChoiceChip(label: const Text('التركيبات'),
                        selected: _openSection == 'prosthetics', onSelected: (_) => _section('prosthetics')),
                    if (widget.financeAllowed)
                      ChoiceChip(label: const Text('الديون'),
                          selected: _openSection == 'debts', onSelected: (_) => _section('debts')),
                    ChoiceChip(label: const Text('المواعيد'),
                        selected: _openSection == 'appointments', onSelected: (_) => _section('appointments')),
                    if (widget.xraysAllowed)
                      ChoiceChip(label: const Text('الأشعة'),
                          selected: _openSection == 'xrays', onSelected: (_) => _section('xrays')),
                  ],
                ],
              ),
              if (_openSection != 'summary') ...[
                if (summary.fileCode.isNotEmpty) Text('رقم الملف: ${summary.fileCode}'),
                if (summary.phone.isNotEmpty) Text('الهاتف: ${summary.phone}'),
                if (widget.financeAllowed && summary.paidCents != null)
                  Text('المدفوع المرتبط بالمعرّف: ${_money(summary.paidCents!)} (جزئي)'),
                if (_openSection == 'records' &&
                    widget.allowColdReview && _localReview == null)
                  ColdReviewAction(
                    actorId: widget.actorId, patientId: widget.patientId,
                    clinicId: widget.clinicId,
                    isScopeCurrent: () => _valid,
                    onCommitted: (result) {
                      if (_valid) {
                        setState(() => _localReview = result);
                        widget.onReviewCommitted?.call(result);
                      }
                    },
                  ),
                if (_openSection == 'appointments' && _localReview == null &&
                    widget.onAppointmentCommitted != null)
                  ColdAppointmentAction(
                    actorId: widget.actorId, patientId: widget.patientId,
                    clinicId: widget.clinicId,
                    isScopeCurrent: () => _valid,
                    onCommitted: widget.onAppointmentCommitted!,
                  ),
                if (_openSection == 'xrays' && _localReview == null &&
                    widget.xraysAllowed && widget.onXrayCommitted != null)
                  ColdExactXrayAction(
                    actorId: widget.actorId, patientId: widget.patientId,
                    clinicId: widget.clinicId, isScopeCurrent: () => _valid,
                    onCommitted: widget.onXrayCommitted!,
                  ),
                if (_openSection == 'clinical-notes' && widget.onClinicalNoteCommitted != null)
                  ExactClinicalNotesPane(actorId:widget.actorId,patientId:widget.patientId,
                    clinicId:widget.clinicId,isScopeCurrent:()=>_valid,
                    onCommitted:widget.onClinicalNoteCommitted!)
                else ..._visitBody(summary),
              ] else _summaryBody(summary),
              const SizedBox(height: 16),
              const Text('تعديل هذا الملف والطباعة الكاملة غير متاحين في العرض المؤقت حتى يكتمل مسار تحديث آمن للملف.',
                  key: Key('pp-cloud-edit-not-ready')),
            ],
          ],
        ),
      ),
    );
  }
}
