/// A realtime wake-up and a tray delivery are separate things. Never send
/// delivery receipts for a pull, resume, opening a list or changing tabs.
library;

import 'dart:async';
import 'dart:convert';
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/sync/db_sync.dart' show getMetaJson, setMetaValue;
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
    this.onPosted,
  });
  final BookingAlertsRepository repository;
  final Duration poll;
  final void Function(Object error)? onError;
  final void Function(List<BookingAlertEvent>)? onEvents;
  final VoidCallback? onWake;
  final Future<bool> Function(BookingAlertEvent)? post;
  final void Function(String eventId)? onPosted;
  StreamSubscription<void>? _sub;
  Timer? _timer, _retry;
  int _failures = 0;
  bool _running = false, _again = false, _disposed = false;
  int? _cursor;
  bool _woken = false;
  final _confirmed = <String>{};

  void start() {
    WidgetsBinding.instance.addObserver(this);
    _sub = repository.clinicInboxChanges().listen((_) {
      if (_disposed) return;
      _woken = true;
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
        final source = repository;
        final page =
            source is SupabaseBookingAlertsTransport &&
                source.expectedUserId != null
            ? await source.daySignals()
            : await repository.getClinicInbox(limit: 100);
        _retry?.cancel();
        _failures = 0;
        if (_disposed) return;
        onEvents?.call(page.events);
        // Baseline on first attach. Opening the application is never an alert.
        final old = _cursor;
        _cursor = page.events.fold<int>(
          old ?? 0,
          (value, e) => (e.eventSeq ?? 0) > value ? e.eventSeq! : value,
        );
        if (old != null && old < _cursor! && !_woken) {
          // A dropped WebSocket may otherwise leave the schedule stale until
          // the next long idle sync interval despite a successful inbox poll.
          onWake?.call();
        }
        _woken = false;
        if (post == null) continue;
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
                final handler = onPosted;
                if (handler == null) {
                  _confirmed.add(event.eventId);
                } else {
                  handler(event.eventId);
                }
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
      if (!_disposed) {
        _retry?.cancel();
        final delay = [1, 2, 5, 10, 25][_failures.clamp(0, 4)];
        _failures++;
        _retry = Timer(Duration(seconds: delay), () => unawaited(sync()));
      }
    } finally {
      _running = false;
    }
  }

  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _timer?.cancel();
    _retry?.cancel();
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
      // Recomputing the lease every 15 seconds must not tear down Realtime.
      final access = ref.watch(_bookingAccess);
      if (auth is! SignedIn || access == null) return const Stream.empty();
      final repository = ref.watch(bookingAlertsRepositoryProvider);
      if (repository == null) return const Stream.empty();
      final reads = ref.watch(_readQueue);
      final stream = StreamController<List<BookingAlertEvent>>();
      final desktop = Platform.isWindows
          ? _WindowsBookingNotifications.instance
          : null;
      final deliveries = desktop == null
          ? null
          : BookingAckQueue(
              repository,
              uid: auth.user.uid,
              db: ref.exists(localDbProvider)
                  ? ref.read(localDbProvider)
                  : null,
              storageKey:
                  'booking.tray.v10.${auth.user.uid}.${access.tenant}.${access.epoch}.${access.permission}',
              deliveryOnly: true,
            );
      var disposed = false;
      StreamSubscription<Map<String, dynamic>>? signals;
      final posted = <String>{};
      Future<bool> showWindows(String eventId) async {
        if (disposed || desktop == null || !posted.add(eventId)) return false;
        try {
          for (final delay in [0, 1, 3]) {
            if (delay != 0) {
              await Future<void>.delayed(Duration(seconds: delay));
            }
            if (disposed) return false;
            BookingEventDetails details;
            try {
              details = await repository.getEventDetails(eventId);
            } on BookingAlertsException catch (e) {
              if (e.code == 'offline' || (e.statusCode ?? 0) >= 500) continue;
              rethrow;
            }
            if (disposed) return false;
            if (posted.length > 256) posted.remove(posted.first);
            return await desktop.post(details, () => !disposed);
          }
          posted.remove(eventId);
          return false;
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
            deliveries?.delivered(id);
          });
        }
      }
      final monitor = ClinicDeliveryAcker(
        repository,
        poll: const Duration(seconds: 15),
        onPosted: deliveries?.delivered,
        onEvents: (events) {
          if (disposed ||
              !ref.mounted ||
              !identical(reads, ref.read(_readQueue))) {
            return;
          }
          final late = reads?.resolveDisplayed(events) ?? const <String>{};
          if (late.isNotEmpty) {
            ref.read(newBookingBadgeProvider.notifier).state = {
              ...ref.read(newBookingBadgeProvider),
              ...late,
            };
          }
          reads?.resume();
          stream.add(events);
        },
        onWake: () {
          if (!disposed && ref.exists(syncEngineProvider)) {
            ref.read(syncEngineProvider).wakeForBookings();
          }
        },
        post: desktop == null ? null : (event) => showWindows(event.eventId),
      )..start();
      if (repository is SupabaseBookingAlertsTransport) {
        ref.listen(onlineProvider, (before, online) {
          if (online && before != true && !disposed) {
            reads?.resume();
            deliveries?.resume();
            unawaited(monitor.sync());
          }
        });
      }
      ref.onDispose(() {
        disposed = true;
        signals?.cancel();
        deliveries?.dispose();
        desktop?.detach(open);
        monitor.dispose();
        stream.close();
      });
      return stream.stream;
    });

final _bookingAccess = Provider<({String tenant, int epoch, int permission})?>((
  ref,
) {
  final access = ref.watch(membershipProvider);
  final m = access.membership;
  if (m == null ||
      !m.isClinicScoped ||
      !m.active ||
      access.locked ||
      access.permissionLeaseExpired ||
      m.clinics.isEmpty) {
    return null;
  }
  return (tenant: m.tenantId, epoch: m.epoch, permission: m.permissionEpoch);
});

/// Persist only opaque, already observed event revisions. Retrying a failed
/// read cannot turn a later cancellation blue. A new scope gets a new queue.
class BookingAckQueue {
  BookingAckQueue(
    this.repo, {
    this.db,
    required this.uid,
    required this.storageKey,
    this.deliveryOnly = false,
  }) {
    if (db != null && db!.getOwnerUid() == uid) {
      final saved = getMetaJson<Map>(db!, storageKey, const {});
      for (final e in saved.entries) {
        if (e.key is String && e.value is int) pending[e.key] = e.value;
      }
    }
    if (!deliveryOnly && db != null && db!.getOwnerUid() == uid) {
      final saved = getMetaJson<Map>(db!, '$storageKey.displayed', const {});
      if (saved['day'] == _day && saved['rows'] is Map) {
        for (final entry in (saved['rows'] as Map).entries) {
          if (entry.key is String && entry.value is int) {
            _displayed[entry.key] = entry.value;
          }
        }
      }
    }
    claimed.addAll(pending.keys);
    resume();
  }
  final BookingAlertsRepository repo;
  final LocalDb? db;
  final String uid, storageKey;
  final bool deliveryOnly;
  final pending = <String, int>{};
  final claimed = <String>{};
  bool _disposed = false, _busy = false;
  int _failures = 0;
  Timer? _retry;
  void _save() {
    if (!_disposed && db != null && db!.getOwnerUid() == uid) {
      setMetaValue(db!, storageKey, jsonEncode(pending), uid);
    }
  }

  // A user can leave the schedule before the event lookup finishes. Remember
  // only visible server revisions, never names, services or unconfirmed rows.
  final _displayed = <String, int>{};
  String _day = getCurrentDate();

  void _saveDisplayed() {
    if (!_disposed && db != null && db!.getOwnerUid() == uid) {
      setMetaValue(
        db!,
        '$storageKey.displayed',
        jsonEncode({'day': _day, 'rows': _displayed}),
        uid,
      );
    }
  }

  String displayKey(String entity, String id, String clinic, bool cancelled) =>
      jsonEncode([entity, id, clinic, cancelled]);

  void rememberDisplayed(Map<String, int> rows, String day) {
    if (_disposed || day != getCurrentDate()) return;
    if (_day != day) {
      _displayed.clear();
      _day = day;
    }
    var changed = false;
    for (final row in rows.entries) {
      if ((_displayed[row.key] ?? 0) >= row.value) continue;
      _displayed[row.key] = row.value;
      changed = true;
    }
    if (changed) _saveDisplayed();
  }

  Set<String> resolveDisplayed(List<BookingAlertEvent> events) {
    if (_disposed || _displayed.isEmpty || _day != getCurrentDate()) return {};
    final confirmed = <BookingAlertEvent>[];
    var changed = false;
    for (final event in events) {
      final key = displayKey(
        event.entity,
        event.bookingId,
        event.clinicId,
        event.bookingStatus == 'cancelled',
      );
      final seq = _displayed[key];
      if (seq == null ||
          event.bookingDate != _day ||
          event.revision > seq ||
          event.revision <= 0) {
        continue;
      }
      if (!event.isReadByMe && !claimed.contains(event.eventId)) {
        confirmed.add(event);
      }
      _displayed.remove(key);
      changed = true;
    }
    if (confirmed.isNotEmpty) enqueue(confirmed);
    if (changed) _saveDisplayed();
    return {for (final e in confirmed) e.bookingId};
  }

  // A confirmed Windows tray entry has its own durable queue. It must
  // never be replayed through the read RPC, even after a restart.
  void delivered(String eventId) {
    if (!deliveryOnly || _disposed || !claimed.add(eventId)) return;
    pending[eventId] = 0;
    _save();
    resume();
  }

  void enqueue(List<BookingAlertEvent> events) {
    if (deliveryOnly || _disposed) return;
    for (final e in events) {
      if (claimed.add(e.eventId)) pending[e.eventId] = e.revision;
    }
    _save();
    resume();
  }

  void resume() {
    if (_disposed || _busy || pending.isEmpty) return;
    _retry?.cancel();
    unawaited(_drain());
  }

  Future<void> _drain() async {
    _busy = true;
    try {
      while (!_disposed && pending.isNotEmpty) {
        final batch = pending.keys.take(100).toList();
        final source = repo;
        if (deliveryOnly || source is SupabaseBookingAlertsTransport) {
          final confirmed = deliveryOnly
              ? await source.markReceivedMany(batch)
              : await (source as SupabaseBookingAlertsTransport).readBatch(
                  batch,
                );
          if (_disposed) return;
          // A completed response omits events the caller can no longer access.
          for (final id in batch) {
            pending.remove(id);
            if (!confirmed.contains(id)) claimed.remove(id);
          }
        } else {
          for (final id in batch) {
            if (_disposed) return;
            await source.markRead(id, pending[id]!);
            pending.remove(id);
          }
        }
        _save();
        _failures = 0;
        if (claimed.length > 2048) {
          claimed.removeWhere((id) => !pending.containsKey(id));
        }
      }
    } catch (_) {
      if (!_disposed) {
        _save();
        final seconds = [1, 2, 4, 8, 15, 30][_failures.clamp(0, 5)];
        _failures++;
        _retry = Timer(Duration(seconds: seconds), resume);
      }
    } finally {
      _busy = false;
    }
  }

  void dispose() {
    _disposed = true;
    _retry?.cancel();
  }
}

final _readQueue = Provider<BookingAckQueue?>((ref) {
  ref.watch(accountEpochProvider);
  final access = ref.watch(_bookingAccess);
  final auth = ref.watch(authProvider);
  final repo = ref.watch(bookingAlertsRepositoryProvider);
  if (access == null || auth is! SignedIn || repo == null) return null;
  final uid = auth.user.uid;
  final queue = BookingAckQueue(
    repo,
    uid: uid,
    db: ref.exists(localDbProvider) ? ref.read(localDbProvider) : null,
    storageKey:
        'booking.read.v10.$uid.${access.tenant}.${access.epoch}.${access.permission}',
  );
  ref.onDispose(queue.dispose);
  return queue;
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
  final page =
      ref.watch(clinicDeliveryAckerProvider).asData?.value ??
      const <BookingAlertEvent>[];
  final uid = ref.watch(authProvider);
  if (uid is! SignedIn) return;
  final today = getCurrentDate();
  final display = {
    for (final row in rows)
      if (row['date'] == today) '${row['id']}': row,
  };
  final queue = ref.watch(_readQueue);
  if (queue == null) return;
  final claimed = queue.claimed;
  final observed = <String, int>{};
  for (final entry in display.entries) {
    final row = entry.value;
    final seq = row['server_seq'];
    final clinic = row['clinic_id'];
    if (seq is! int ||
        seq <= 0 ||
        clinic is! String ||
        !member!.clinics.contains(clinic) ||
        row['_dirty'] == 1 ||
        row['_src'] == 'rec' ||
        row['isBreak'] == true) {
      continue;
    }
    observed[queue.displayKey(
          entity,
          entry.key,
          clinic,
          row[entity == 'queue_patients' ? 'state' : 'status'] == 'cancelled',
        )] =
        seq;
  }
  final unseen = page.where((e) {
    final row = display[e.bookingId];
    if (row == null ||
        e.entity != entity ||
        e.bookingDate != today ||
        !member!.clinics.contains(e.clinicId)) {
      return false;
    }
    // Never read a cancellation before the corresponding row has arrived.
    final cancelled = e.bookingStatus == 'cancelled';
    final status = row[entity == 'queue_patients' ? 'state' : 'status'];
    if (cancelled != (status == 'cancelled') ||
        (row['clinic_id'] != null && row['clinic_id'] != e.clinicId) ||
        (row['server_seq'] is int && (row['server_seq'] as int) < e.revision)) {
      return false;
    }
    observed.remove(
      queue.displayKey(entity, e.bookingId, e.clinicId, cancelled),
    );
    return !e.isReadByMe && !claimed.contains(e.eventId);
  }).toList();
  if (unseen.isEmpty && observed.isEmpty) return;
  WidgetsBinding.instance.addPostFrameCallback((_) async {
    if (!ref.context.mounted ||
        !bookingAlertsSessionAllowed(ref, uid.user.uid, member?.epoch) ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        !TickerMode.valuesOf(ref.context).enabled ||
        ModalRoute.of(ref.context)?.isCurrent == false ||
        !identical(queue, ref.read(_readQueue))) {
      return;
    }
    if (observed.isNotEmpty) {
      queue.rememberDisplayed(observed, today);
      // The lookup can have completed between build and the displayed frame.
      final latest = ref.read(clinicDeliveryAckerProvider).asData?.value;
      if (latest != null && !identical(page, latest)) {
        final late = queue.resolveDisplayed(latest);
        if (late.isNotEmpty) {
          ref.read(newBookingBadgeProvider.notifier).state = {
            ...ref.read(newBookingBadgeProvider),
            ...late,
          };
        }
      }
    }
    final batch = unseen.where((e) => !claimed.contains(e.eventId)).toList();
    if (batch.isEmpty) return;
    ref.read(newBookingBadgeProvider.notifier).state = {
      ...ref.read(newBookingBadgeProvider),
      for (final e in batch) e.bookingId,
    };
    queue.enqueue(batch);
  });
}
