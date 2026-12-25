import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart';
import '../../core/locked_services.dart' show kReviewService, isServiceHidden;
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../core/utils/uid.dart' show genId;
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/sync/transport.dart';
import '../appointments/appt_lifecycle.dart' show clinicsOf;
import '../staff/staff_gate.dart' show staffSystemEnabled;
import '../staff/staff_session.dart' show currentStaffProvider, staffCan;
import 'cold_review_submit.dart';

/// Restricted QA-only action. Opening the form never consults the registry.
/// Only explicit confirmation of today's no-charge review starts its bounded
/// exact owner registry preflight and transactional local save.
class ColdReviewAction extends ConsumerStatefulWidget {
  const ColdReviewAction({
    super.key,
    required this.actorId,
    required this.patientId,
    required this.clinicId,
    required this.isScopeCurrent,
    required this.onCommitted,
  });
  final String actorId;
  final String patientId;
  final String clinicId;
  final bool Function() isScopeCurrent;
  final void Function(ColdReviewCommit) onCommitted;

  @override
  ConsumerState<ColdReviewAction> createState() => _ColdReviewActionState();
}

class _ColdReviewActionState extends ConsumerState<ColdReviewAction> {
  ColdReviewIntent? _draft;
  PatientSearchCancellation? _request;
  bool _opening = false;
  bool _failed = false;

  bool _allowed() {
    if (!mounted || !widget.isScopeCurrent()) return false;
    try {
      final auth = ref.read(authProvider);
      final membership = ref.read(membershipProvider);
      final member = membership.membership;
      final cfg = ref.read(appConfigProvider);
      final staff = ref.read(currentStaffProvider);
      final repos = ref.read(reposProvider);
      final access = ref.read(clinicAccessProvider);
      return auth is SignedIn &&
          auth.user.uid == widget.actorId &&
          member != null && member.isOwner && member.active &&
          (member.tenantId.isEmpty || member.tenantId == widget.actorId) &&
          !membership.locked &&
          ref.read(clinicMutationAllowedProvider) &&
          !access.subscriptionExpired &&
          !access.isReadonly(widget.clinicId) &&
          clinicsOf(cfg).contains(widget.clinicId) &&
          !isServiceHidden(cfg, kReviewService) &&
          (staff == null
              ? !staffSystemEnabled(repos.settings)
              : staffCan(staff, 'records.add')) &&
          ref.read(transportProvider) is PatientAppointmentPreflightTransport;
    } catch (_) {
      return false;
    }
  }

  Future<void> _openForm() async {
    if (!_allowed() || _opening || _request != null) return;
    setState(() => _opening = true);
    final date = getCurrentDate();
    try {
      final entered = await showDialog<String>(
        context: context,
        builder: (_) => _ColdReviewDialog(date: date),
      );
      if (entered == null || !mounted || !_allowed()) return;
      _draft = ColdReviewIntent(
        entryId: genId(), patientId: widget.patientId, clinicId: widget.clinicId,
        actorId: widget.actorId, date: date, notes: entered,
      );
      await _save();
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _save() async {
    final draft = _draft;
    if (!_allowed() || draft == null || _request != null) return;
    final cancellation = PatientSearchCancellation();
    final sync = ref.read(syncContextProvider);
    setState(() {
      _request = cancellation;
      _failed = false;
    });
    try {
      final committed = await submitColdReview(
        context: sync,
        intent: draft,
        cancellation: cancellation,
        currentConfig: () => ref.read(appConfigProvider),
        mayCommitNow: () => _allowed() && identical(ref.read(syncContextProvider), sync),
      );
      if (!mounted || !widget.isScopeCurrent()) return;
      _draft = null;
      // A projection hint is separate from the durable transaction.
      try {
        bumpDataRevision(ref, 'records');
        bumpDataRevision(ref, 'patients');
      } catch (_) { /* local review is already committed */ }
      widget.onCommitted(committed);
    } catch (_) {
      if (mounted && widget.isScopeCurrent()) setState(() => _failed = true);
    } finally {
      cancellation.cancel();
      if (mounted && identical(_request, cancellation)) {
        setState(() => _request = null);
      }
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    _draft = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // These local settings and staff gates are read only when visits opened.
    ref.watch(membershipProvider);
    ref.watch(currentStaffProvider);
    ref.watch(clinicAccessProvider);
    ref.watch(configRevProvider);
    if (!_allowed()) return const SizedBox.shrink();
    final busy = _request != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          key: const Key('pp-cold-review-add'),
          onPressed: busy || _opening || _draft != null ? null : () => unawaited(_openForm()),
          icon: const Icon(Icons.note_add_outlined),
          label: Text(busy ? 'جارٍ حفظ المراجعة…' : 'إضافة $kReviewService'),
        ),
        if (_failed) ...[
          const Text('تعذّر إتمام الحفظ. تحقّق من الاتصال واليوم والصلاحية.',
              key: Key('pp-cold-review-error')),
          TextButton(
            key: const Key('pp-cold-review-retry'),
            onPressed: busy ? null : () => unawaited(_save()),
            child: const Text('إعادة محاولة الحفظ'),
          ),
          TextButton(
            onPressed: busy ? null : () => setState(() {
              _draft = null;
              _failed = false;
            }),
            child: const Text('إلغاء'),
          ),
        ],
      ],
    );
  }
}

/// Owns the text controller for the lifetime of the modal, including its
/// dismissal animation. Closing it never starts a read or write.
class _ColdReviewDialog extends StatefulWidget {
  const _ColdReviewDialog({required this.date});
  final String date;

  @override
  State<_ColdReviewDialog> createState() => _ColdReviewDialogState();
}

class _ColdReviewDialogState extends State<_ColdReviewDialog> {
  final _notes = TextEditingController();

  @override
  void dispose() {
    _notes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('إضافة $kReviewService'),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('التاريخ: ${widget.date}'),
          const Text('القيمة: 0 — لا دفع، لا دين، توثيق زيارة فقط.'),
          const SizedBox(height: 12),
          TextField(
            key: const Key('pp-cold-review-notes'),
            controller: _notes,
            maxLength: 2000,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'ملاحظات (اختياري)'),
          ),
          const Text('يُحفظ السجل محلياً بعد التحقق من هوية المريض، ثم يُرسل للمزامنة.'),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
      FilledButton(
        key: const Key('pp-cold-review-confirm'),
        onPressed: () => Navigator.pop(context, _notes.text.trim()),
        child: const Text('حفظ المراجعة'),
      ),
    ],
  );
}
