import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show onlineProvider, syncActivityProvider, xrayVersionProvider, transportProvider;
import '../../data/db/active_patient_cache.dart';
import '../../data/cloud/patient_visit_view.dart';
import 'suppressed_appointment_view.dart';
import '../../data/repositories/active_patient_local_reader.dart';
import '../appointments/appointments_tab.dart' show apptRevProvider;
import '../appointments/cold_appointment_action.dart';
import '../appointments/appointment_note_conflict_action.dart';
import '../finance/finance_screen.dart' show financeRevProvider;
import '../records/cold_review_action.dart';
import '../xrays/cold_exact_xray_action.dart';
import 'exact_clinical_notes_pane.dart';
import '../records/exact_review_note_action.dart';
import '../../core/locked_services.dart' show kReviewService;
import 'patients_tab.dart' show patientsRevProvider;

/// Restricted QA profile after a committed mutation. The source is an exact
/// active local generation, not a completed archive or unrestricted editor.
/// Display is local-only. Scoped append actions may verify one exact registry
/// row over the network only upon confirmed save.
class ActiveCachedPatientPane extends ConsumerStatefulWidget {
  const ActiveCachedPatientPane({
    super.key,
    required this.reader,
    this.initialSection,
    this.commitBanner,
    this.allowScopedAppend = false,
    this.showClinicalNotes = false,
    this.showReviewNoteEdit = false,
  });

  final ActivePatientLocalReader reader;
  final ActiveLocalSection? initialSection;
  final String? commitBanner;
  final bool allowScopedAppend;
  final bool showClinicalNotes;
  final bool showReviewNoteEdit;

  @override
  ConsumerState<ActiveCachedPatientPane> createState() =>
      _ActiveCachedPatientPaneState();
}

class _ActiveCachedPatientPaneState extends ConsumerState<ActiveCachedPatientPane> {
  late ActivePatientLocalReader _reader = widget.reader;
  ActiveLocalSection? _section;
  ActiveLocalPage? _page;
  ActiveLocalCursor? _pageStart;
  Object? _lastRevision;
  int _appendCycle = 0;
  String? _lastAppendBanner;
  bool _clinicalOpen = false;

  void _onAppended(String banner) {
    if (!mounted || !_reader.current) return;
    setState(() {
      _appendCycle++;
      _lastAppendBanner = banner;
      _loadFirst();
    });
  }

  @override
  void initState() {
    super.initState();
    _section = widget.initialSection;
    _clinicalOpen = widget.showClinicalNotes && widget.commitBanner == 'clinical-note';
    _loadFirst();
    // Viewing an existing active generation may record last_view only. It
    // never creates an activity marker or extends the mutation expiry.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_reader.current) return;
      try {
        ActivePatientCache(_reader.db).recordView(
          clinicId: _reader.clinicId,
          patientId: _reader.patientId,
        );
      } catch (_) {
        // View recency is optional metadata, never a reason to block display.
      }
    });
  }

  @override
  void didUpdateWidget(covariant ActiveCachedPatientPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The parent key fences account/clinic/identity/permissions/generation.
    // Keep the old valid reader and cursor on unrelated parent rebuilds.
    if (!identical(_reader, widget.reader)) {
      if (_reader.current) {
        widget.reader.close();
      } else {
        _reader.close();
        _reader = widget.reader;
        _loadFirst();
      }
    }
    if (oldWidget.initialSection != widget.initialSection &&
        widget.initialSection != null) {
      _section = widget.initialSection;
      _loadFirst();
    }
  }

  void _loadFirst() {
    _pageStart = null;
    _lastRevision = null;
    _refreshPage();
  }

  void _refreshPage() {
    final section = _section;
    _page = section == null ? null :
        _reader.readPage(section, cursor: _pageStart);
  }

  void _open(ActiveLocalSection? section) {
    if ((_section == section && !_clinicalOpen) || !_reader.current) return;
    setState(() {
      _clinicalOpen = false;
      _section = section;
      _loadFirst();
    });
  }

  void _next() {
    final section = _section;
    final cursor = _page?.next;
    if (section == null || cursor == null || !_reader.current) return;
    setState(() {
      _pageStart = cursor;
      _page = _reader.readPage(section, cursor: cursor);
    });
  }

  @override
  void dispose() {
    _reader.close();
    _page = null;
    super.dispose();
  }

  static const _labels = {
    ActiveLocalSection.records: 'السجلات',
    ActiveLocalSection.prosthetics: 'التركيبات',
    ActiveLocalSection.debts: 'الديون',
    ActiveLocalSection.appointments: 'المواعيد',
    ActiveLocalSection.xrays: 'الأشعة',
  };

  List<Widget> _rows() {
    final page = _page;
    if (page == null) {
      return [
        const Text('تعذّر قراءة البيانات المحلية المتاحة؛ الملف غير مكتمل.',
            key: Key('pp-active-local-page-error')),
        TextButton(
          onPressed: () => setState(_loadFirst),
          child: const Text('إعادة تحميل محلي'),
        ),
      ];
    }
    final rows = page.visibleRows.toList();
    final deletedPending = page.rows.where(
        (row) => row.revision.dirty && row.revision.deleted).length;
    final label = _labels[_section] ?? 'السجلات';
    return [
      Text('$label المحفوظة محلياً في هذه الصفحة: ${rows.length}'),
      if (rows.isEmpty)
        const Text('لا بيانات محلية معروضة في هذه الصفحة؛ قد توجد سجلات على الخادم.',
            key: Key('pp-active-local-empty')),
      for (final row in rows)
        Card(
          key: ValueKey('pp-active-row-${row.id}'),
          child: ListTile(
            title: Text('${row.fields['service'] ?? row.fields['type'] ?? row.fields['status'] ?? label}'),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${row.fields['date'] ?? row.fields['created_at'] ?? row.fields['updated_at'] ?? ''}'),
                if ('${row.fields['time'] ?? ''}'.isNotEmpty)
                  Text('${row.fields['time']}'),
                if (row.fields['upload_status'] == 'pending')
                  const Text('الصورة بانتظار تأكيد الرفع'),
                if (row.fields['upload_status'] == 'uploaded')
                  const Text('الرفع مؤكد؛ تسجيل البيانات يخضع لحالة المزامنة'),
                if (_reader.financeAllowed && row.fields['amount'] != null)
                  Text('قيمة السجل المحلي: ${row.fields['amount']}'),
                if (_reader.financeAllowed && row.fields['total_amount'] != null)
                  Text('قيمة الدين المحلي: ${row.fields['total_amount']}'),
                if (_reader.financeAllowed && row.fields['paid_amount'] != null)
                  Text('مدفوع الدين المحلي: ${row.fields['paid_amount']}'),
                if (_reader.financeAllowed && row.fields['remaining'] != null)
                  Text('متبقي الدين المحلي: ${row.fields['remaining']}'),
                if (row.revision.dirty)
                  Text('تغيير محلي بانتظار تأكيد المزامنة',
                      key: ValueKey('pp-active-pending-${row.id}'))
                else if (!row.revision.hasLocalAcknowledgement)
                  const Text('إصدار الخادم غير مؤكد'),
                if (_section==ActiveLocalSection.records && widget.showReviewNoteEdit &&
                    row.fields['service']==kReviewService)
                  ExactReviewNoteAction(key:ValueKey(('active-review-note',row.id)),
                    actor:_reader.ownerUid,patient:_reader.patientId,clinic:_reader.clinicId,
                    recordId:row.id,canonicalNotes:row.fields['review_note'] as String?,
                    isScopeCurrent:()=>mounted&&_reader.current,
                    onCommitted:(_)=>_onAppended('review-note')),
                if (_section == ActiveLocalSection.appointments && row.revision.dirty &&
                    widget.allowScopedAppend)
                  AppointmentNoteConflictAction(
                    key:ValueKey(('note-conflict',row.id)),owner:_reader.ownerUid,
                    clinicId:_reader.clinicId,patientId:_reader.patientId,appointmentId:row.id,
                    isScopeCurrent:()=>mounted && _reader.current,
                    onRebased:()=>_onAppended('appointment-note'),
                  ),
              ],
            ),
          ),
        ),
      if (deletedPending > 0)
        Text('عمليات حذف محلية بانتظار المزامنة: $deletedPending',
            key: const Key('pp-active-pending-deletions')),
      if (_pageStart != null)
        TextButton(
          onPressed: () => setState(_loadFirst),
          child: const Text('أول صفحة محلية'),
        ),
      if (page.next != null)
        TextButton(
          key: const Key('pp-active-local-more'),
          onPressed: _next,
          child: const Text('الصفحة المحلية التالية'),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final online = ref.watch(onlineProvider);
    final revision = (
      ref.watch(patientsRevProvider),
      // Observe an already-running engine's activity flag only. Watching it
      // does not construct or start a sync engine. A push-only completion
      // can clear dirty revisions without a projection/merge pulse.
      ref.watch(syncActivityProvider.select((state) => state.active)),
      switch (_section) {
        ActiveLocalSection.appointments => ref.watch(apptRevProvider),
        ActiveLocalSection.xrays => ref.watch(xrayVersionProvider),
        ActiveLocalSection.debts ||
        ActiveLocalSection.records ||
        ActiveLocalSection.prosthetics => ref.watch(financeRevProvider),
        null => 0,
      },
    );
    // A local commit or a scoped increment may change the open section.
    // Drop stale pages on the relevant pulse, and never refetch remotely.
    if (_lastRevision != null && _lastRevision != revision) _refreshPage();
    _lastRevision = revision;
    final basic = _reader.readBasic();
    if (basic == null || !_reader.current) {
      return Scaffold(
        appBar: AppBar(title: const Text('ملف المريض')),
        body: const Center(child: Text('تعذّر تأكيد صلاحية الملف المحلي؛ أعد فتحه.',
            key: Key('pp-cloud-unavailable'))),
      );
    }
    final banner = _lastAppendBanner ?? widget.commitBanner;
    final suppressed = _section == ActiveLocalSection.appointments &&
        _reader.independentAppointmentsSuppressed;
    final remote = suppressed && online ? ref.watch(transportProvider) : null;

    return Scaffold(
      key: const Key('pp-active-cached-pane'),
      appBar: AppBar(title: Text('${basic.fields['name'] ?? 'ملف المريض'}')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('ملف نشط محفوظ محلياً؛ لم يُتحقق من اكتمال تاريخه.',
                key: Key('pp-history-limited')),
            if (!online)
              const Text('لا يوجد اتصال بالإنترنت؛ المعروض بيانات محلية.',
                  key: Key('pp-active-offline')),
            if (banner == 'appointment')
              const Text('تم حفظ الموعد محلياً؛ راجع حالة مزامنته في السجل.',
                  key: Key('pp-cold-appointment-local-status')),
            if (banner == 'appointment-note')
              const Text('تم تعديل الملاحظة محلياً؛ راجع حالة المزامنة الآمنة في السجل.',
                key: Key('pp-cold-appointment-note-local-status')),
            if (banner == 'review-note')
              const Text('تم حفظ تعديل الملاحظة محلياً؛ راجع تأكيد المزامنة.',
                key:Key('pp-review-note-committed')),
            if (banner == 'review')
              const Text('تم حفظ المراجعة محلياً؛ راجع حالة مزامنتها في السجل.',
                  key: Key('pp-cold-review-committed')),
            if (banner == 'clinical-note')
              const Text('تم حفظ الملاحظة السريرية محلياً؛ راجع حالة تأكيد الخادم.',
                  key: Key('pp-exact-clinical-note-committed')),
            if (banner == 'xray')
              const Text('تم حفظ الصورة محلياً؛ تأكيد تسجيلها على الخادم لم يكتمل بعد.',
                  key: Key('pp-cold-xray-committed')),
            if ('${basic.fields['file_code'] ?? ''}'.isNotEmpty)
              Text('رقم الملف: ${basic.fields['file_code']}'),
            if ('${basic.fields['phone'] ?? ''}'.isNotEmpty)
              Text('الهاتف: ${basic.fields['phone']}'),
            if (basic.revision.dirty)
              const Text('تعديلات بيانات المريض بانتظار المزامنة',
                  key: Key('pp-active-basic-pending')),
            if (_reader.financeAllowed)
              const Text('الإجماليات المالية المحلية غير مكتملة؛ لا تُعرض كأرصدة نهائية.',
                  key: Key('pp-active-finance-incomplete')),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                ChoiceChip(label: const Text('الملخص'), selected: _section == null && !_clinicalOpen,
                    onSelected: (_) => _open(null)),
                if (widget.showClinicalNotes)
                  ChoiceChip(key: const Key('pp-active-open-clinical-notes'),
                    label: const Text('ملاحظات سريرية'), selected: _clinicalOpen,
                    onSelected: (_) {
                      if (!_reader.current || _clinicalOpen) return;
                      setState(() {
                        _clinicalOpen = true;
                        _section = null;
                        _loadFirst();
                      });
                    }),
                for (final section in ActiveLocalSection.values)
                  if ((section != ActiveLocalSection.debts || _reader.financeAllowed) &&
                      (section != ActiveLocalSection.xrays || _reader.xraysAllowed))
                    ChoiceChip(
                      key: ValueKey('pp-active-open-${section.name}'),
                      label: Text(_labels[section]!),
                      selected: _section == section,
                      onSelected: (_) => _open(section),
                    ),
              ],
            ),
            // Only the existing exact append actions are safe with partially
            // hydrated history. Their own live permission and registry-version
            // checks execute on confirmed save, never while opening this pane.
            if (online && widget.allowScopedAppend &&
                _section == ActiveLocalSection.records)
              ColdReviewAction(
                key: ValueKey(('active-review', _appendCycle)),
                actorId: _reader.ownerUid,
                patientId: _reader.patientId,
                clinicId: _reader.clinicId,
                isScopeCurrent: () => mounted && _reader.current,
                onCommitted: (_) => _onAppended('review'),
              ),
            if (online && widget.allowScopedAppend &&
                _section == ActiveLocalSection.appointments)
              ColdAppointmentAction(
                key: ValueKey(('active-appointment', _appendCycle)),
                actorId: _reader.ownerUid,
                patientId: _reader.patientId,
                clinicId: _reader.clinicId,
                isScopeCurrent: () => mounted && _reader.current,
                onCommitted: (_) => _onAppended('appointment'),
              ),
            if (online && widget.allowScopedAppend && _reader.xraysAllowed &&
                _section == ActiveLocalSection.xrays)
              ColdExactXrayAction(
                key: ValueKey(('active-xray',_appendCycle)),
                actorId: _reader.ownerUid, patientId: _reader.patientId,
                clinicId: _reader.clinicId,
                isScopeCurrent: () => mounted && _reader.current,
                onCommitted: (_) => _onAppended('xray'),
              ),
            if (_clinicalOpen && widget.showClinicalNotes)
              ExactClinicalNotesPane(active:true,actorId:_reader.ownerUid,
                patientId:_reader.patientId,clinicId:_reader.clinicId,
                isScopeCurrent:()=>mounted&&_reader.current,
                onCommitted:(_)=>_onAppended('clinical-note'))
            else if (_section != null) ..._rows(),
            if (suppressed && remote is PatientSectionViewTransport)
              SuppressedAppointmentView(
                key: ValueKey((_reader.generation, remote)),
                transport: remote as PatientSectionViewTransport,
                owner: _reader.ownerUid, clinic: _reader.clinicId, patient: _reader.patientId,
                isScopeCurrent: () => mounted && _reader.current &&
                    _reader.independentAppointmentsSuppressed && ref.read(onlineProvider),
              )
            else if (suppressed)
              const Text('نُظفت نسخة المواعيد المحلية؛ يلزم اتصال بالخادم لعرضها مؤقتاً.'),
            const SizedBox(height: 16),
            const Text('تعديل الملف الكامل والطباعة غير متاحين حتى التحقق من اكتمال البيانات.',
                key: Key('pp-cloud-edit-not-ready')),
          ],
        ),
      ),
    );
  }
}
