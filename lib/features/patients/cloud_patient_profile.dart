import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/cloud/patient_visit_view.dart';
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/sync/transport.dart';
import '../../widgets/app_skeleton.dart';
import '../appointments/cold_appointment_action.dart';
import '../appointments/cold_appointment_submit.dart';

/// Developer-only rollout. Default remains the established editable profile
/// until an exact-ID first committed mutation is safe for a cold file.
final patientExactReadOnlyPreviewProvider = Provider<bool>((ref) =>
    const bool.fromEnvironment('PATIENT_EXACT_READ_ONLY_PREVIEW'));

/// Shared phone/desktop view-only entry point. No repository, audit payload,
/// profile history merge, or patient cache write is part of this read path.
class CloudPatientProfile extends ConsumerWidget {
  const CloudPatientProfile({
    super.key,
    required this.patientId,
    required this.clinicId,
    this.onAppointmentCommitted,
  });
  final void Function(ColdAppointmentCommit)? onAppointmentCommitted;
  final String patientId;
  final String clinicId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
        patientId.trim().isEmpty ||
        clinicId.trim().isEmpty ||
        (membership.isClinicScoped &&
            !membership.clinics.contains(clinicId)) ||
        transport is! PatientVisitViewTransport ||
        transport is! PatientExactSummaryTransport) {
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
    final scope = (actor, tenant, epoch, membership.permissionEpoch,
        clinicId, patientId, financeAllowed, transport);
    bool isCurrent() {
      try {
        final nowAuth = ref.read(authProvider);
        final nowState = ref.read(membershipProvider);
        final nowMember = nowState.membership;
        return nowAuth is SignedIn &&
            nowAuth.user.uid == actor &&
            nowMember != null &&
            nowMember.active &&
            !nowState.locked &&
            (!nowMember.isClinicScoped || nowMember.clinics.contains(clinicId)) &&
            (nowMember.tenantId.isEmpty ? actor : nowMember.tenantId) == tenant &&
            nowMember.permissionEpoch == membership.permissionEpoch &&
            ref.read(accountEpochProvider) == epoch &&
            ref.read(clinicSectionAllowedProvider(ClinicSection.patientsRecords)) &&
            ref.read(clinicSectionAllowedProvider(ClinicSection.finance)) == financeAllowed &&
            identical(ref.read(transportProvider), transport);
      } catch (_) {
        return false;
      }
    }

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
      isScopeCurrent: isCurrent,
      onAppointmentCommitted: membership.isOwner &&
          transport is PatientAppointmentPreflightTransport
          ? onAppointmentCommitted : null,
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
    required this.actorId,
    required this.tenantId,
    required this.patientId,
    required this.clinicId,
    required this.financeAllowed,
    required this.isScopeCurrent,
    this.onAppointmentCommitted,
  });
  final PatientExactSummaryTransport summaryTransport;
  final PatientVisitViewTransport visitsTransport;
  final PatientSectionViewTransport? sectionsTransport;
  final bool xraysAllowed;
  final String actorId;
  final String tenantId;
  final String patientId;
  final String clinicId;
  final bool financeAllowed;
  final bool Function() isScopeCurrent;
  final void Function(ColdAppointmentCommit)? onAppointmentCommitted;

  @override
  State<PatientExactReadOnlyPane> createState() => _PatientExactReadOnlyPaneState();
}

class _PatientExactReadOnlyPaneState extends State<PatientExactReadOnlyPane> {
  PatientExactSummary? _summary;
  PatientSearchCancellation? _summaryRequest;
  bool _summaryFailed = false;
  PatientVisitViewSession? _visits;
  String _openSection = 'summary';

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
    if (section == 'summary') return;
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
            child: ListTile(
              title: Text('${row.payload['service'] ?? row.payload['name'] ?? row.payload['type'] ?? label}'),
              subtitle: Text('${row.payload['date'] ?? row.payload['created_at'] ?? ''}'),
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
            const Text('عرض مؤقت فقط؛ لا تُحفظ السجلات على الجهاز.',
                key: Key('pp-cloud-view-only')),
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
                if (_openSection == 'appointments' &&
                    widget.onAppointmentCommitted != null)
                  ColdAppointmentAction(
                    actorId: widget.actorId, patientId: widget.patientId,
                    clinicId: widget.clinicId,
                    isScopeCurrent: () => _valid,
                    onCommitted: widget.onAppointmentCommitted!,
                  ),
                ..._visitBody(summary),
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
