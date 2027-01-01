/// Batched owner booking receipts shared by the phone and desktop schedules.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../data/cloud/booking_alerts_transport.dart';
import 'booking_receipt_cache.dart';
import 'booking_alerts_screen.dart' show BookingAlertReadBadge;

/// A changed identity discards the previous owner's receipts immediately.
final ownerBookingAlertsSessionProvider = Provider<String?>((ref) {
  final auth = ref.watch(authProvider);
  if (auth is! SignedIn || !ref.watch(membershipProvider).isOwner) {
    return null;
  }
  return auth.user.uid;
});

typedef _OptimisticOwnerBooking = ({
  String session,
  String entity,
  String bookingId,
});

final _optimisticOwnerBookingsProvider =
    StateProvider<Set<_OptimisticOwnerBooking>>((ref) {
      // A gray check from the previous login must not survive an account
      // switch, even if both accounts happen to use the same booking ID.
      ref.watch(ownerBookingAlertsSessionProvider);
      return const {};
    });

/// Shows a pending gray receipt immediately after a successful owner save.
/// Clinic member saves are ignored because they have no owner session here.
void markOwnerBookingCreated(
  WidgetRef ref, {
  required String entity,
  required String bookingId,
}) {
  final session = ref.read(ownerBookingAlertsSessionProvider);
  if (session == null || entity.isEmpty || bookingId.isEmpty) return;
  if (entity == 'appointments' && ref.exists(reposProvider)) {
    final day = ref
        .read(reposProvider)
        .appointments
        .getById(bookingId)?['date'];
    if (day != null && day != getCurrentDate()) return;
  }
  final key = (session: session, entity: entity, bookingId: bookingId);
  ref
      .read(_optimisticOwnerBookingsProvider.notifier)
      .update((pending) => {...pending, key});
}

void clearOwnerBookingCreated(
  WidgetRef ref, {
  required String entity,
  required String bookingId,
}) {
  final session = ref.read(ownerBookingAlertsSessionProvider);
  if (session == null || entity.isEmpty || bookingId.isEmpty) return;
  final key = (session: session, entity: entity, bookingId: bookingId);
  ref
      .read(_optimisticOwnerBookingsProvider.notifier)
      .update((pending) => pending.difference({key}));
}

void clearOwnerBookingCreatedFromRef(
  Ref ref, {
  required String entity,
  required String bookingId,
}) {
  final session = ref.read(ownerBookingAlertsSessionProvider);
  if (session == null || entity.isEmpty || bookingId.isEmpty) return;
  final key = (session: session, entity: entity, bookingId: bookingId);
  ref
      .read(_optimisticOwnerBookingsProvider.notifier)
      .update((pending) => pending.difference({key}));
}

typedef _BatchRequest = ({
  String session,
  String entity,
  String ids,
  Object? revision,
});

final _receiptCache = Provider<BookingReceiptCache?>((ref) {
  final uid = ref.watch(ownerBookingAlertsSessionProvider);
  if (uid == null) return null;
  return BookingReceiptCache(
    uid,
    ref.exists(localDbProvider) ? ref.watch(localDbProvider) : null,
  );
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
      final cache = ref.watch(_receiptCache);
      if (cache == null) return const {};
      final events = cache.load(request.entity, ids);
      for (var start = 0; start < ids.length; start += 500) {
        if (!ref.mounted) return const {};
        final end = (start + 500).clamp(0, ids.length);
        final batch = ids.sublist(start, end);
        final allowed = batch.toSet();
        final fresh = await repository.getOwnerAlerts(request.entity, batch);
        if (!ref.mounted ||
            ref.read(ownerBookingAlertsSessionProvider) != request.session) {
          return const {};
        }
        cache.accept(
          events,
          fresh.where(
            (event) =>
                event.entity == request.entity &&
                allowed.contains(event.bookingId),
          ),
        );
      }
      // Poll as a fallback to Realtime, never invalidate a slow in-flight RPC.
      final waiting = events.values.any(
        (event) => !event.isRead && event.status != 'no_recipients',
      );
      final timer = Timer(
        Duration(seconds: waiting ? 8 : 30),
        ref.invalidateSelf,
      );
      ref.onDispose(timer.cancel);
      return Map.unmodifiable(events);
    });

final _ownerBookingChangesProvider = StreamProvider.autoDispose
    .family<int, String>((ref, ownerId) {
      final repository = ref.watch(bookingAlertsRepositoryProvider);
      if (repository == null) return const Stream<int>.empty();
      final stream = repository is SupabaseBookingAlertsTransport
          ? repository.ownerUpdates(ownerId)
          : repository.ownerChanges(ownerId).map((_) => false);
      // Every wake must be distinct: StreamProvider may coalesce equal nulls.
      var serial = 0;
      return stream.map((rowChanged) {
        if (ref.mounted && rowChanged && ref.exists(syncEngineProvider)) {
          ref.read(syncEngineProvider).wakeForBookings();
        }
        return ++serial;
      });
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
  Timer? _refresh;
  bool get _isDesktop =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS;
  _BatchRequest? _lastRequest;
  Map<String, BookingAlertEvent>? _lastEvents;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _resumed = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // `inactive` on desktop only means the window lost focus; it is still on
    // screen, so keep treating it as visible. Hidden/paused/detached pause.
    final visibleNow =
        state == AppLifecycleState.resumed ||
        (state == AppLifecycleState.inactive && _isDesktop);
    if (mounted && visibleNow != _resumed) {
      setState(() => _resumed = visibleNow);
    }
  }

  @override
  void dispose() {
    _refresh?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Identity never depends on focus: losing window focus or opening a dialog
    // only pauses querying. Clearing the displayed receipts here is what made
    // the checks vanish.
    final session = ref.watch(ownerBookingAlertsSessionProvider);
    final cache = ref.watch(_receiptCache);
    final visible = _resumed && TickerMode.valuesOf(context).enabled;
    final canQuery = session != null && visible && ref.watch(onlineProvider);
    final ids = widget.bookingIds.where((id) => id.isNotEmpty).toSet().toList()
      ..sort();
    final request = (
      session: session ?? '',
      entity: widget.entity,
      ids: jsonEncode(ids),
      revision: widget.revision,
    );
    final pending = session == null
        ? const <_OptimisticOwnerBooking>{}
        : ref
              .watch(_optimisticOwnerBookingsProvider)
              .where(
                (item) =>
                    item.session == session &&
                    item.entity == widget.entity &&
                    ids.contains(item.bookingId),
              )
              .toSet();
    if (session == null) {
      _lastRequest = null;
      _lastEvents = null;
    } else if (_lastRequest != request) {
      // Keep receipts for the same visible owner/entity while a new booking
      // revision loads. Drop them immediately on account/entity changes, and
      // discard only IDs that have left the current schedule.
      final previous = _lastRequest;
      if (previous == null ||
          previous.session != request.session ||
          previous.entity != request.entity) {
        _lastEvents = null;
      } else {
        final visibleIds = ids.toSet();
        _lastEvents = {
          for (final entry
              in (_lastEvents ?? const <String, BookingAlertEvent>{}).entries)
            if (visibleIds.contains(entry.key)) entry.key: entry.value,
        };
      }
      _lastRequest = request;
      _lastEvents = {...?cache?.load(widget.entity, ids), ...?_lastEvents};
    }
    if (canQuery && ids.isNotEmpty) {
      ref.listen(_ownerBookingChangesProvider(session), (previous, next) {
        if (!next.hasValue) return;
        if (ref.read(bookingAlertsRepositoryProvider)
            is! SupabaseBookingAlertsTransport) {
          ref.invalidate(_batchProvider(request));
          return;
        }
        if (_refresh?.isActive == true) return;
        _refresh = Timer(const Duration(milliseconds: 90), () {
          final current = _lastRequest;
          if (mounted &&
              _resumed &&
              current != null &&
              current.session == session) {
            ref.invalidate(_batchProvider(current));
          }
        });
      });
      ref.listen(_batchProvider(request), (previous, next) {
        final loaded = next.asData?.value;
        if (loaded == null || loaded.isEmpty) return;
        final confirmed = pending
            .where((item) => loaded.containsKey(item.bookingId))
            .toSet();
        if (confirmed.isNotEmpty) {
          ref
              .read(_optimisticOwnerBookingsProvider.notifier)
              .update((current) => current.difference(confirmed));
        }
      });
    }
    final latest = canQuery && ids.isNotEmpty
        ? ref.watch(_batchProvider(request)).asData?.value
        : null;
    if (latest != null && !identical(_lastEvents, latest)) {
      _lastEvents = {
        ...?_lastEvents,
        for (final e in latest.entries)
          e.key: BookingReceiptCache.advance(_lastEvents?[e.key], e.value),
      };
    }
    return _OwnerBookingAlertsData(
      events: _lastEvents ?? const <String, BookingAlertEvent>{},
      pendingBookingIds: pending.map((item) => item.bookingId).toSet(),
      repository: !canQuery ? null : ref.watch(bookingAlertsRepositoryProvider),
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
    required this.pendingBookingIds,
    required this.repository,
    required this.reload,
    required super.child,
  });

  final Map<String, BookingAlertEvent> events;
  final Set<String> pendingBookingIds;
  final BookingAlertsRepository? repository;
  final VoidCallback reload;

  @override
  bool updateShouldNotify(_OwnerBookingAlertsData oldWidget) =>
      events != oldWidget.events ||
      pendingBookingIds != oldWidget.pendingBookingIds ||
      repository != oldWidget.repository;
}

/// Booking ids opened from a notification and not yet acknowledged on the card.
/// Local UI state only; receipts/read state stay on the server per account.
final newBookingBadgeProvider = StateProvider<Set<String>>((ref) {
  ref.watch(accountEpochProvider);
  return const {};
});

/// «جديد» chip next to a booking card; tapping it (or opening the booking)
/// clears it.
class NewBookingChip extends ConsumerWidget {
  const NewBookingChip({super.key, required this.bookingId});
  final String bookingId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(newBookingBadgeProvider).contains(bookingId)) {
      return const SizedBox.shrink();
    }
    return InkWell(
      key: Key('booking-new-$bookingId'),
      onTap: () => ref.read(newBookingBadgeProvider.notifier).state = {
        for (final b in ref.read(newBookingBadgeProvider))
          if (b != bookingId) b,
      },
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 3),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          color: const Color(0xFF16A34A),
          borderRadius: BorderRadius.circular(8),
        ),
        child: const Text(
          'جديد',
          style: TextStyle(
            color: Colors.white,
            fontSize: 9.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }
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
    if (event == null) {
      return data?.pendingBookingIds.contains(bookingId) == true
          ? BookingAlertReadBadge(event: null, compact: true)
          : const SizedBox.shrink();
    }
    if (!compact) {
      if (repository == null) {
        // Keep the last confirmed state visible while offline; actions remain
        // unavailable until the authenticated transport is back online.
        return BookingAlertReadBadge(event: event);
      }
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
          builder: (_) => _ReceiptStatusSheet(
            event: event,
            repository: repository,
            reload: data!.reload,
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

class _ReceiptStatusSheet extends ConsumerWidget {
  const _ReceiptStatusSheet({
    required this.event,
    required this.repository,
    required this.reload,
  });

  final BookingAlertEvent event;
  final BookingAlertsRepository? repository;
  final VoidCallback reload;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(ownerBookingAlertsSessionProvider);
    final online = ref.watch(onlineProvider);
    final current = session == null || !online
        ? event
        : ref
                  .watch(
                    _batchProvider((
                      session: session,
                      entity: event.entity,
                      ids: jsonEncode([event.bookingId]),
                      revision: event.revision,
                    )),
                  )
                  .asData
                  ?.value[event.bookingId] ??
              event;
    if (session != null && online) {
      ref.listen(_ownerBookingChangesProvider(session), (previous, next) {
        if (next.hasValue) {
          ref.invalidate(
            _batchProvider((
              session: session,
              entity: event.entity,
              ids: jsonEncode([event.bookingId]),
              revision: event.revision,
            )),
          );
        }
      });
    }
    return SafeArea(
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
            _DeliveryStatus(event: current),
            const SizedBox(height: 8),
            if (online && repository != null)
              _ReceiptActions(
                key: ValueKey((
                  current.eventId,
                  current.deliveryState,
                  current.isRead,
                )),
                event: current,
                repository: repository!,
                reload: reload,
              ),
          ],
        ),
      ),
    );
  }
}

class _ReceiptActions extends StatefulWidget {
  const _ReceiptActions({
    super.key,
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
  String? _message;
  bool? _messageIsError;

  @override
  void didUpdateWidget(covariant _ReceiptActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.event.eventId != widget.event.eventId ||
        oldWidget.event.deliveryState != widget.event.deliveryState ||
        oldWidget.event.isRead != widget.event.isRead) {
      _message = null;
      _messageIsError = null;
    }
  }

  Future<void> _resend() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = 'جارٍ إرسال التنبيه…';
      _messageIsError = false;
    });
    try {
      await widget.repository.resend(widget.event.eventId);
      widget.reload();
      if (mounted) {
        setState(() {
          _message = 'تم طلب إعادة إرسال التنبيه';
          _messageIsError = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _message = '$error';
          _messageIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      BookingAlertReadBadge(
        event: widget.event,
        onResend: _resend,
        resending: _busy,
        statusMessage: _message,
        messageIsError: _messageIsError ?? false,
      ),
    ],
  );
}

class _DeliveryStatus extends StatelessWidget {
  const _DeliveryStatus({required this.event});

  final BookingAlertEvent event;

  @override
  Widget build(BuildContext context) {
    if (event.isRead) {
      final readers = event.readBy
          .map(
            (receipt) =>
                receipt.label.trim().isEmpty ? 'حساب العيادة' : receipt.label,
          )
          .join('، ');
      return Text(readers.isEmpty ? 'تمت القراءة' : 'قرأه: $readers');
    }
    return Text(event.deliveryLabel);
  }
}
