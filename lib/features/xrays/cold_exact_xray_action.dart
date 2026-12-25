import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/data_revision.dart' show bumpDataRevision;
import '../../app/providers.dart';
import '../../core/utils/uid.dart' show genId, secureSuffix;
import '../../data/cloud/patient_appointment_preflight.dart';
import '../../data/cloud/r2_client.dart';
import '../../data/license/license_state.dart' show xrayAllowedProvider;
import '../../data/sync/transport.dart';
import '../appointments/appt_lifecycle.dart' show clinicsOf;
import '../staff/staff_gate.dart' show staffSystemEnabled;
import '../staff/staff_session.dart' show currentStaffProvider, staffCan;
import 'cold_exact_xray_submit.dart';
import 'xray_section.dart' show isAcceptedXrayName, kXrayExtensions;
import 'xray_store.dart' show maxXrayFileSizeMb;

/// Separate developer-only opt-in until the conditional worker protocol and
/// actual mobile/desktop acceptance are verified. No manual patient mode toggle.
final exactXrayAppendPreviewProvider = Provider<bool>((ref) =>
    !ref.watch(multiClinicStartupDiagnosticProvider) &&
        ref.watch(clinicStabilizationRuntimeFlagsProvider).exactXrayRequested);

typedef ExactXrayPick = Future<(String, Uint8List)?> Function();

final exactXrayPickProvider = Provider<ExactXrayPick>((ref) => () async {
  const group = XTypeGroup(label:'صور', extensions:kXrayExtensions);
  final file = await openFile(
    acceptedTypeGroups: defaultTargetPlatform == TargetPlatform.android
        ? const <XTypeGroup>[] : const [group],
  );
  if (file == null) return null;
  if (!isAcceptedXrayName(file.name) ||
      await file.length() > maxXrayFileSizeMb * 1024 * 1024) {
    throw const FormatException('Unsupported image or size');
  }
  return (file.name, await file.readAsBytes());
});

class ColdExactXrayAction extends ConsumerStatefulWidget {
  const ColdExactXrayAction({
    super.key,
    required this.actorId,
    required this.patientId,
    required this.clinicId,
    required this.isScopeCurrent,
    required this.onCommitted,
  });
  final String actorId, patientId, clinicId;
  final bool Function() isScopeCurrent;
  final void Function(ColdExactXrayCommit) onCommitted;

  @override
  ConsumerState<ColdExactXrayAction> createState() => _ColdExactXrayActionState();
}

class _ColdExactXrayActionState extends ConsumerState<ColdExactXrayAction> {
  ColdExactXrayIntent? _draft;
  Uint8List? _selected;
  PatientSearchCancellation? _request;
  bool _opening = false;
  bool _failed = false;

  bool _allowed() {
    if (!mounted || !widget.isScopeCurrent()) return false;
    try {
      final auth = ref.read(authProvider);
      final membership = ref.read(membershipProvider);
      final member = membership.membership;
      final access = ref.read(clinicAccessProvider);
      final staff = ref.read(currentStaffProvider);
      final cfg = ref.read(appConfigProvider);
      final repos = ref.read(reposProvider);
      return ref.read(exactXrayAppendPreviewProvider) &&
          ref.read(onlineProvider) && ref.read(xrayAllowedProvider) &&
          auth is SignedIn && auth.user.uid == widget.actorId &&
          member != null && member.isOwner && member.active &&
          !member.isClinicScoped &&
          (member.tenantId.isEmpty || member.tenantId == widget.actorId) &&
          !membership.locked && ref.read(clinicMutationAllowedProvider) &&
          !access.subscriptionExpired && !access.isReadonly(widget.clinicId) &&
          clinicsOf(cfg).contains(widget.clinicId) &&
          (staff == null ? !staffSystemEnabled(repos.settings) :
              staffCan(staff,'records.add')) &&
          ref.read(transportProvider) is PatientAppointmentPreflightTransport &&
          ref.read(r2ClientProvider) is R2Client;
    } catch (_) {
      return false;
    }
  }

  Future<void> _pick() async {
    if (!_allowed() || _opening || _request != null) return;
    setState(() { _opening = true; _failed = false; });
    try {
      final selected = await ref.read(exactXrayPickProvider)();
      if (selected == null || !mounted || !_allowed()) return;
      final (name, bytes) = selected;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('إضافة صورة أشعة'),
          content: Text('$name\nتُحفظ الصورة لهذا الملف فقط ثم تُرسل عند المزامنة.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext,false),
                child: const Text('إلغاء')),
            FilledButton(
              key: const Key('pp-cold-xray-confirm'),
              onPressed: () => Navigator.pop(dialogContext,true),
              child: const Text('حفظ الصورة'),
            ),
          ],
        ),
      );
      if (accepted != true || !_allowed()) return;
      _draft = ColdExactXrayIntent(
        mutationId:'qa-${genId()}-${secureSuffix(12)}',
        actorId:widget.actorId,patientId:widget.patientId,
        clinicId:widget.clinicId,fileName:name,
      );
      _selected = bytes;
      await _save();
    } catch (_) {
      if (mounted && widget.isScopeCurrent()) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  Future<void> _save() async {
    final draft = _draft;
    final selected = _selected;
    if (!_allowed() || draft == null || selected == null || _request != null) {
      return;
    }
    final remote = ref.read(r2ClientProvider) as R2Client;
    final sync = ref.read(syncContextProvider);
    final cancellation = PatientSearchCancellation();
    setState(() { _request = cancellation; _failed = false; });
    bool current() => _allowed() &&
        identical(ref.read(r2ClientProvider),remote) &&
        identical(ref.read(syncContextProvider),sync);
    try {
      // No capability, registry, historical records or images are requested
      // while viewing or picking a file. Verify the worker only on real save.
      if (!await remote.supportsExactAppend(widget.actorId) || !current()) {
        throw StateError('Conditional image upload unavailable');
      }
      final result = await submitColdExactXray(
        context:sync,store:ref.read(xrayStoreProvider),
        meter:ref.read(storageMeterProvider),intent:draft,bytes:selected,
        mayCommitNow:current,cancellation:cancellation,
      );
      if (!mounted || !widget.isScopeCurrent()) return;
      _draft = null;
      _selected = null;
      try {
        ref.read(xrayVersionProvider.notifier).state++;
        bumpDataRevision(ref,'patients');
        final queue = ref.read(xrayUploadQueueProvider);
        if (queue != null) unawaited(queue.drainNow());
      } catch (_) {/* local pending original already committed */}
      widget.onCommitted(result);
    } catch (_) {
      if (mounted && widget.isScopeCurrent()) setState(() => _failed = true);
    } finally {
      cancellation.cancel();
      if (mounted && identical(_request,cancellation)) {
        setState(() => _request = null);
      }
    }
  }

  @override
  void dispose() {
    _request?.cancel();
    _selected = null;
    _draft = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(exactXrayAppendPreviewProvider)) {
      return const SizedBox.shrink();
    }
    ref.watch(onlineProvider);
    ref.watch(xrayAllowedProvider);
    ref.watch(membershipProvider);
    ref.watch(currentStaffProvider);
    ref.watch(clinicAccessProvider);
    ref.watch(configRevProvider);
    if (!_allowed()) return const SizedBox.shrink();
    final busy = _request != null;
    return Column(
      crossAxisAlignment:CrossAxisAlignment.stretch,
      children:[
        FilledButton.icon(
          key:const Key('pp-cold-xray-add'),
          onPressed:busy || _opening || _draft != null ? null : () => unawaited(_pick()),
          icon:const Icon(Icons.add_photo_alternate_outlined),
          label:Text(busy ? 'جارٍ حفظ الصورة…' : 'إضافة صورة أشعة'),
        ),
        if (_failed) ...[
          const Text('تعذّر الحفظ. تحقّق من حجم الصورة والاتصال والصلاحيات وخدمة الرفع.',
              key:Key('pp-cold-xray-error')),
          if (_draft != null)
            TextButton(
              key:const Key('pp-cold-xray-retry'),
              onPressed:busy ? null : () => unawaited(_save()),
              child:const Text('إعادة محاولة الحفظ'),
            ),
          TextButton(onPressed:busy ? null : () => setState(() {
            _draft = null;
            _selected = null;
            _failed = false;
          }),child:const Text('إلغاء')),
        ],
      ],
    );
  }
}
