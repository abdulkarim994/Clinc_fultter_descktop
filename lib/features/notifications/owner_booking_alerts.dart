/// Batched owner booking receipts shared by the phone and desktop schedules.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../data/cloud/booking_alerts_transport.dart';
import 'booking_alerts_screen.dart' show BookingAlertReadBadge;

/// A changed identity discards the previous owner's receipts immediately.
final ownerBookingAlertsSessionProvider = Provider<String?>((ref) {
  final auth = ref.watch(authProvider);
  if (auth is! SignedIn ||
      !ref.watch(membershipProvider).isOwner ||
      !ref.watch(onlineProvider)) {
    return null;
  }
  return auth.user.uid;
});

typedef _BatchRequest = ({
  String session,
  String entity,
  String ids,
  Object? revision,
});

final _batchProvider = FutureProvider.autoDispose
    .family<Map<String, BookingAlertEvent>, _BatchRequest>((
      ref,
      request,
    ) async {
      final repository = ref.watch(bookingAlertsRepositoryProvider);
      if (repository == null ||
          ref.watch(ownerBookingAlertsSessionProvider) != request.session) {
        return const {};
      }
      final ids = (jsonDecode(request.ids) as List).cast<String>();
      if (ids.isEmpty) return const {};
      // Poll only while a visible, resumed screen watches this batch. Never issue
      // one request per card, and respect the server's 500-booking request bound.
      final timer = Timer(const Duration(seconds: 30), ref.invalidateSelf);
      ref.onDispose(timer.cancel);
      final events = <String, BookingAlertEvent>{};
      for (var start = 0; start < ids.length; start += 500) {
        if (!ref.mounted) return const {};
        final end = (start + 500).clamp(0, ids.length);
        final batch = ids.sublist(start, end);
        final allowed = batch.toSet();
        for (final event in await repository.getOwnerAlerts(
          request.entity,
          batch,
        )) {
          if (event.entity == request.entity &&
              allowed.contains(event.bookingId)) {
            events[event.bookingId] = event;
          }
        }
      }
      return Map.unmodifiable(events);
    });

class OwnerBookingAlertsScope extends ConsumerStatefulWidget {
  const OwnerBookingAlertsScope({
    super.key,
    required this.entity,
    required this.bookingIds,
    required this.child,
    this.revision,
  });

  final String entity;
  final Iterable<String> bookingIds;
  final Object? revision;
  final Widget child;

  @override
  ConsumerState<OwnerBookingAlertsScope> createState() =>
      _OwnerBookingAlertsScopeState();
}

class _OwnerBookingAlertsScopeState
    extends ConsumerState<OwnerBookingAlertsScope>
    with WidgetsBindingObserver {
  bool _resumed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _resumed = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(() => _resumed = state == AppLifecycleState.resumed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _resumed && TickerMode.valuesOf(context).enabled
        ? ref.watch(ownerBookingAlertsSessionProvider)
        : null;
    final ids = widget.bookingIds.where((id) => id.isNotEmpty).toSet().toList()
      ..sort();
    final request = (
      session: session ?? '',
      entity: widget.entity,
      ids: jsonEncode(ids),
      revision: widget.revision,
    );
    final data = session == null || ids.isEmpty
        ? const AsyncData<Map<String, BookingAlertEvent>>({})
        : ref.watch(_batchProvider(request));
    return _OwnerBookingAlertsData(
      events: data.asData?.value ?? const {},
      repository: session == null
          ? null
          : ref.watch(bookingAlertsRepositoryProvider),
      reload: () {
        if (mounted) ref.invalidate(_batchProvider(request));
      },
      child: widget.child,
    );
  }
}

class _OwnerBookingAlertsData extends InheritedWidget {
  const _OwnerBookingAlertsData({
    required this.events,
    required this.repository,
    required this.reload,
    required super.child,
  });

  final Map<String, BookingAlertEvent> events;
  final BookingAlertsRepository? repository;
  final VoidCallback reload;

  @override
  bool updateShouldNotify(_OwnerBookingAlertsData oldWidget) =>
      events != oldWidget.events || repository != oldWidget.repository;
}

/// Small checks open the same receipt/resend panel on phone and desktop. There
/// is no check before the server creates an event, or while status is unknown.
class OwnerBookingAlertStatus extends StatelessWidget {
  const OwnerBookingAlertStatus({
    super.key,
    required this.bookingId,
    this.compact = false,
  });

  final String bookingId;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final data = context
        .dependOnInheritedWidgetOfExactType<_OwnerBookingAlertsData>();
    final event = data?.events[bookingId];
    final repository = data?.repository;
    if (event == null || repository == null) return const SizedBox.shrink();
    if (!compact) {
      return _ReceiptActions(
        event: event,
        repository: repository,
        reload: data!.reload,
      );
    }
    return Semantics(
      button: true,
      label: event.isRead
          ? 'تمت قراءة تنبيه الحجز'
          : 'حالة تنبيه الحجز وإعادة التنبيه',
      child: InkWell(
        key: Key('booking-alert-status-$bookingId'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => showModalBottomSheet<void>(
          context: context,
          showDragHandle: true,
          builder: (_) => SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'حالة تنبيه الحجز',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    event.isRead
                        ? 'قرأه: ${event.readBy.map((r) => r.label.isEmpty ? 'حساب العيادة' : r.label).join('، ')}'
                        : 'لم يقرأه حساب العيادة بعد',
                  ),
                  const SizedBox(height: 8),
                  _ReceiptActions(
                    event: event,
                    repository: repository,
                    reload: data!.reload,
                  ),
                ],
              ),
            ),
          ),
        ),
        child: Padding(
          // Weekly cards can be only 22 px high. Keep the checks within their
          // 16 px line instead of forcing a taller row and an overflow.
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: BookingAlertReadBadge(event: event, compact: true),
        ),
      ),
    );
  }
}

class _ReceiptActions extends StatefulWidget {
  const _ReceiptActions({
    required this.event,
    required this.repository,
    required this.reload,
  });

  final BookingAlertEvent event;
  final BookingAlertsRepository repository;
  final VoidCallback reload;

  @override
  State<_ReceiptActions> createState() => _ReceiptActionsState();
}

class _ReceiptActionsState extends State<_ReceiptActions> {
  bool _busy = false;

  Future<void> _resend() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await widget.repository.resend(widget.event.eventId);
      widget.reload();
      if (mounted) {
        showAppToast(context, 'تم طلب إرسال تنبيه جديد');
      }
    } catch (error) {
      if (mounted) {
        showAppToast(context, '$error');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => BookingAlertReadBadge(
    event: widget.event,
    onResend: _resend,
    resending: _busy,
  );
}
