/// A realtime wake-up and a tray delivery are separate things. Never send
/// delivery receipts for a pull, resume, opening a list or changing tabs.
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateProvider;

import '../../app/providers.dart';
import '../../core/utils/js_compat.dart' show getCurrentDate;
import '../../data/cloud/booking_alerts_transport.dart';
import '../../data/push/android_booking_push.dart';
import '../auth/idle_lock.dart' show lockedProvider;
import 'owner_booking_alerts.dart' show newBookingBadgeProvider;

final bookingOpenRequestProvider = StateProvider<({String uid, String id})?>(
  (ref) => null,
);

class ClinicDeliveryAcker with WidgetsBindingObserver {
  ClinicDeliveryAcker(
    this.repository, {
    this.poll = const Duration(seconds: 45),
    this.onError,
    this.onEvents,
    this.onWake,
    this.post,
  });
  final BookingAlertsRepository repository;
  final Duration poll;
  final void Function(Object error)? onError;
  final void Function(List<BookingAlertEvent>)? onEvents;
  final VoidCallback? onWake;
  final Future<bool> Function(BookingAlertEvent)? post;
  StreamSubscription<void>? _sub;
  Timer? _timer;
  bool _running = false, _again = false, _disposed = false;
  int? _cursor;
  final _confirmed = <String>{};

  void start() {
    WidgetsBinding.instance.addObserver(this);
    _sub = repository.clinicInboxChanges().listen((_) {
      if (_disposed) return;
      onWake?.call();
      unawaited(sync());
    }, onError: (Object e, StackTrace _) => onError?.call(e));
    _timer = Timer.periodic(poll, (_) => unawaited(sync()));
    unawaited(sync());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(sync());
  }

  Future<void> sync() async {
    if (_disposed) return;
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        final page = await repository.getClinicInbox(limit: 100);
        if (_disposed) return;
        onEvents?.call(page.events);
        if (post == null) continue;
        // Baseline on first attach. Opening the application is never an alert.
        final old = _cursor;
        _cursor = page.events.fold<int>(
          old ?? 0,
          (value, e) => (e.eventSeq ?? 0) > value ? e.eventSeq! : value,
        );
        if (old != null) {
          for (final event in page.events.reversed) {
            if (_disposed) return;
            if ((event.eventSeq ?? 0) <= old ||
                event.isReadByMe ||
                !event.autoSend ||
                event.bookingDate != getCurrentDate() ||
                !const {'created', 'cancelled'}.contains(event.notifyKind)) {
              continue;
            }
            try {
              if (await post!(event) && !_disposed) {
                _confirmed.add(event.eventId);
              }
            } catch (e) {
              onError?.call(e);
            }
          }
        }
        if (!_disposed && _confirmed.isNotEmpty) {
          final recorded = await repository.markReceivedMany(
            _confirmed.take(100).toList(),
          );
          _confirmed.removeAll(recorded);
        }
      } while (_again && !_disposed);
    } catch (e) {
      onError?.call(e);
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _timer?.cancel();
  }
}

class _WindowsBookingNotifications {
  static final instance = _WindowsBookingNotifications();
  final _local = FlutterLocalNotificationsPlugin();
  Future<bool?>? _ready;
  void Function(String)? onOpen;
  String? _account;

  void attach(String uid, void Function(String) callback) {
    _account = uid;
    onOpen = callback;
    unawaited(initialize().catchError((_) => false));
  }

  static const _window = MethodChannel('dentshine/booking_window');

  Future<void> _activate() async {
    try {
      await _window.invokeMethod<void>('activate');
    } catch (_) {
      // The PIN and account checks still run in the regular route handler.
    }
  }

  void detach(void Function(String) callback) {
    if (onOpen != callback) return;
    final account = _account;
    onOpen = null;
    _account = null;
    // Avoid clearing a same-session refresh. A sign-out or revoked access
    // must not leave this clinic's names in Windows notification history.
    scheduleMicrotask(() async {
      try {
        if (await _ready == true && _account != account) {
          await _local.cancelAll();
        }
      } catch (_) {
        // History is controlled by Windows and may be unavailable.
      }
    });
  }

  // The Windows plugin binds one activation callback per process, even
  // across user changes. Use only the currently attached membership.
  Future<bool?> initialize() => _ready ??= _local.initialize(
    settings: const InitializationSettings(
      windows: WindowsInitializationSettings(
        appName: 'DENTSHINE',
        appUserModelId: 'Dentshine.Clinic.Desktop',
        guid: 'f7bdfbdd-c037-46b9-9be5-07690d54e245',
      ),
    ),
    onDidReceiveNotificationResponse: (r) {
      final id = bookingEventIdFromPushData({'event_id': r.payload});
      if (id == null || onOpen == null) return;
      unawaited(_activate());
      onOpen?.call(id);
    },
  );

  Future<bool> post(
    BookingEventDetails details,
    bool Function() current,
  ) async {
    final notice = bookingNotificationCopy(details);
    if (notice == null || await initialize() != true || !current()) {
      return false;
    }
    final id = bookingNotificationId(details.event.eventId);
    await _local.show(
      id: id,
      title: notice.title,
      body: notice.body,
      payload: details.event.eventId,
      notificationDetails: NotificationDetails(
        windows: WindowsNotificationDetails(
          audio: WindowsNotificationAudio.preset(
            sound: details.event.bookingStatus == 'cancelled'
                ? WindowsNotificationSound.reminder
                : WindowsNotificationSound.im,
          ),
        ),
      ),
    );
    // Windows only exposes notification history to packaged apps. Do not
    // infer a tray receipt from a successful call to Show on unpackaged builds.
    if (!current()) {
      await _local.cancel(id: id);
      return false;
    }
    for (final delay in [0, 100, 350]) {
      if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
      if (!current()) return false;
      if ((await _local.getActiveNotifications()).any((n) => n.id == id)) {
        return true;
      }
    }
    return false;
  }
}

final clinicDeliveryAckerProvider =
    StreamProvider.autoDispose<List<BookingAlertEvent>>((ref) {
      ref.watch(accountEpochProvider);
      final auth = ref.watch(authProvider);
      final membership = ref.watch(membershipProvider);
      if (auth is! SignedIn ||
          membership.membership?.isClinicScoped != true ||
          membership.membership?.active != true ||
          membership.locked ||
          membership.permissionLeaseExpired) {
        return const Stream.empty();
      }
      final repository = ref.watch(bookingAlertsRepositoryProvider);
      if (repository == null) return const Stream.empty();
      final stream = StreamController<List<BookingAlertEvent>>();
      final desktop = Platform.isWindows
          ? _WindowsBookingNotifications.instance
          : null;
      var disposed = false;
      StreamSubscription<Map<String, dynamic>>? signals;
      final posted = <String>{};
      Future<bool> showWindows(String eventId) async {
        if (disposed || desktop == null || !posted.add(eventId)) return false;
        try {
          final details = await repository.getEventDetails(eventId);
          if (disposed) return false;
          if (posted.length > 256) posted.remove(posted.first);
          return await desktop.post(details, () => !disposed);
        } catch (_) {
          posted.remove(eventId);
          return false;
        }
      }

      void open(String id) {
        if (!disposed) {
          ref.read(bookingOpenRequestProvider.notifier).state = (
            uid: auth.user.uid,
            id: id,
          );
        }
      }

      if (desktop != null) {
        desktop.attach(auth.user.uid, open);
        if (repository is SupabaseBookingAlertsTransport) {
          signals = repository.traySignals.listen((data) async {
            final id = bookingEventIdFromPushData(data);
            if (id == null || !await showWindows(id) || disposed) return;
            try {
              await repository.markReceivedMany([id]);
            } catch (_) {
              // No local read is inferred on an unavailable connection.
            }
          });
        }
      }
      final monitor = ClinicDeliveryAcker(
        repository,
        onEvents: stream.add,
        onWake: () {
          if (!disposed && ref.exists(syncEngineProvider)) {
            ref.read(syncEngineProvider).wakeForBookings();
          }
        },
        post: desktop == null ? null : (event) => showWindows(event.eventId),
      )..start();
      ref.onDispose(() {
        disposed = true;
        signals?.cancel();
        desktop?.detach(open);
        monitor.dispose();
        stream.close();
      });
      return stream.stream;
    });

// Scope in-flight reads and highlights to the account, never to a global id.
final _claimedReads = Provider<Set<String>>((ref) {
  ref.watch(accountEpochProvider);
  ref.watch(bookingAlertsRepositoryProvider);
  return <String>{};
});

void observeVisibleBookings(
  WidgetRef ref,
  Iterable<Map<String, Object?>> rows, {
  String entity = 'appointments',
}) {
  final member = ref.watch(membershipProvider).membership;
  if (member?.isClinicScoped != true ||
      ref.watch(lockedProvider) ||
      !TickerMode.valuesOf(ref.context).enabled ||
      ModalRoute.of(ref.context)?.isCurrent == false) {
    return;
  }
  final page = ref.watch(clinicDeliveryAckerProvider).asData?.value;
  if (page == null || page.isEmpty) return;
  final uid = ref.watch(authProvider);
  if (uid is! SignedIn) return;
  final today = getCurrentDate();
  final display = {
    for (final row in rows)
      if (row['date'] == today) '${row['id']}': row,
  };
  final claimed = ref.watch(_claimedReads);
  final unseen = page.where((e) {
    final row = display[e.bookingId];
    if (row == null ||
        e.entity != entity ||
        e.isReadByMe ||
        claimed.contains(e.eventId) ||
        e.bookingDate != today ||
        !member!.clinics.contains(e.clinicId)) {
      return false;
    }
    // Never read a cancellation before the corresponding row has arrived.
    return (e.bookingStatus == 'cancelled') ==
        ((row['status'] ?? row['state']) == 'cancelled');
  }).toList();
  if (unseen.isEmpty) return;
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    if (!ref.context.mounted ||
        !bookingAlertsSessionAllowed(ref, uid.user.uid, member?.epoch) ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        !TickerMode.valuesOf(ref.context).enabled ||
        ModalRoute.of(ref.context)?.isCurrent == false ||
        !identical(claimed, ref.read(_claimedReads))) {
      return;
    }
    final repo = ref.read(bookingAlertsRepositoryProvider);
    if (repo == null) return;
    final batch = unseen.where((e) => claimed.add(e.eventId)).toList();
    if (batch.isEmpty) return;
    ref.read(newBookingBadgeProvider.notifier).state = {
      ...ref.read(newBookingBadgeProvider),
      for (final e in batch) e.bookingId,
    };
    final ids = [for (final e in batch) e.eventId];
    final confirmed = <String>{};
    try {
      if (repo is SupabaseBookingAlertsTransport) {
        confirmed.addAll(await repo.readBatch(ids));
      } else {
        for (final e in batch) {
          await repo.markRead(e.eventId, e.revision);
          confirmed.add(e.eventId);
        }
      }
    } catch (_) {
      // The next visible refresh can retry, without marking an unseen event.
    } finally {
      claimed.removeAll(ids.where((id) => !confirmed.contains(id)));
    }
  });
}
