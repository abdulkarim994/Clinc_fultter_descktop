import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart';
import '../../core/utils/uid.dart' show genId;
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/sync/transport.dart';
import '../notifications/owner_booking_alerts.dart' show markOwnerBookingCreated;
import '../staff/staff_gate.dart' show staffSystemEnabled;
import '../staff/staff_session.dart' show currentStaffProvider, staffCan;
import 'appt_lifecycle.dart' show bookingSystemOf, clinicsOf;
import 'cold_appointment_submit.dart';

/// The QA preview's first actual mutation. No remote work on form-open or date
/// selection. Exactly one untimed appointment, after explicit confirmation.
class ColdAppointmentAction extends ConsumerStatefulWidget {
  const ColdAppointmentAction({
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
  final void Function(ColdAppointmentCommit) onCommitted;

  @override
  ConsumerState<ColdAppointmentAction> createState() => _ColdAppointmentActionState();
}

class _ColdAppointmentActionState extends ConsumerState<ColdAppointmentAction> {
  ColdAppointmentIntent? _draft;
  PatientSearchCancellation? _request;
  bool _opening = false;
  bool _failed = false;
  ColdAppointmentCommit? _committed;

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
          bookingSystemOf(cfg) == 'traditional' &&
          (staff == null
              ? !staffSystemEnabled(repos.settings)
              : staffCan(staff, 'appointments.manage')) &&
          ref.read(transportProvider) is PatientAppointmentPreflightTransport;
    } catch (_) {
      return false;
    }
  }

  Future<void> _openForm() async {
    if (!_allowed() || _opening || _request != null) return;
    setState(() => _opening = true);
    try {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final selected = await showDatePicker(
        context: context,
        initialDate: today,
        firstDate: today,
        lastDate: DateTime(today.year + 2, today.month, today.day),
      );
      if (selected == null || !_allowed() || !mounted) return;
      String two(int n) => n.toString().padLeft(2, '0');
      final date = '${selected.year}-${two(selected.month)}-${two(selected.day)}';
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('إضافة موعد جديد'),
          content: Text('التاريخ: $date\nبدون وقت محدد؛ لا يحجز فترة زمنية.\n'
              'يُحفظ الموعد على الجهاز أولاً ثم يُرسل للمزامنة.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              key: const Key('pp-cold-appointment-confirm'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('حفظ الموعد'),
            ),
          ],
        ),
      );
      if (confirmed != true || !_allowed() || !mounted) return;
      _draft = ColdAppointmentIntent(
        appointmentId: genId(),
        patientId: widget.patientId,
        clinicId: widget.clinicId,
        actorId: widget.actorId,
        date: date,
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
    final syncContext = ref.read(syncContextProvider);
    setState(() {
      _request = cancellation;
      _failed = false;
    });
    try {
      final committed = await submitColdUntimedAppointment(
        context: syncContext,
        intent: draft,
        cancellation: cancellation,
        mayCommitNow: () => _allowed() &&
            identical(ref.read(syncContextProvider), syncContext),
      );
      if (!mounted || !widget.isScopeCurrent()) return;
      setState(() {
        _draft = null;
        _committed = committed;
      });
      // Projection/receipt hints follow the durable transaction, but a
      // secondary UI notification must never relabel a committed save failed.
      try {
        markOwnerBookingCreated(ref, entity: 'appointments',
            bookingId: committed.appointmentId);
        bumpDataRevision(ref, 'patients');
        bumpDataRevision(ref, 'appointments');
      } catch (_) { /* local commit already succeeded */ }
      widget.onCommitted(committed);
    } catch (_) {
      if (mounted && widget.isScopeCurrent()) {
        setState(() => _failed = true);
      }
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
    // Observe only while the appointments section is explicitly open.
    ref.watch(membershipProvider);
    ref.watch(currentStaffProvider);
    ref.watch(clinicAccessProvider);
    ref.watch(configRevProvider);
    if (!_allowed()) return const SizedBox.shrink();
    final busy = _request != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_committed != null)
          const Text('تم حفظ الموعد محلياً؛ لم يؤكد الخادم المزامنة بعد.',
            key: Key('pp-cold-appointment-committed')),
        FilledButton.icon(
          key: const Key('pp-cold-appointment-add'),
          onPressed: busy || _opening || _draft != null || _committed != null ? null : () => unawaited(_openForm()),
          icon: const Icon(Icons.event_available),
          label: Text(busy ? 'جارٍ حفظ الموعد…' : 'إضافة موعد بدون وقت محدد'),
        ),
        if (_failed) ...[
          const Text('تعذّر إتمام الحفظ. تحقّق من الاتصال والصلاحية، ثم أعد المحاولة.',
            key: Key('pp-cold-appointment-error')),
          TextButton(
            key: const Key('pp-cold-appointment-retry'),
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
