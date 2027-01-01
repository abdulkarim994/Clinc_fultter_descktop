/// Android booking notifications. Firebase failures never block local app use.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../cloud/booking_alerts_transport.dart';
import 'booking_push_ack.dart';
import 'booking_push_display.dart';

StreamSubscription<RemoteMessage>? _earlyForegroundSubscription;
AndroidBookingPushManager? _foregroundOwner;
bool _suppressUnownedForegroundDisplay = false;
int _foregroundGeneration = 0;

/// Register immediately after WidgetsFlutterBinding.ensureInitialized(), before
/// database/auth initialization. Foreground arrivals during bootstrap also ack
/// without waiting for a session. Registration is idempotent for the app lifetime.
void registerAndroidBookingPushBackgroundHandler() {
  if (!Platform.isAndroid) return;
  FirebaseMessaging.onBackgroundMessage(androidBookingPushBackgroundHandler);
  _earlyForegroundSubscription ??= FirebaseMessaging.onMessage.listen((
    message,
  ) {
    if (message.data['type'] != 'booking_alert') return;
    final owner = _foregroundOwner;
    final session = owner?._session;
    if (owner != null && session != null) {
      unawaited(owner._showForeground(session, message));
    } else {
      final generation = _foregroundGeneration;
      unawaited(
        _handleIndependentAndroidBookingPush(
          message,
          mayDisplay: () =>
              generation == _foregroundGeneration &&
              !_suppressUnownedForegroundDisplay,
        ),
      );
    }
  }, onError: (Object error, StackTrace stack) {});
}

@pragma('vm:entry-point')
Future<void> androidBookingPushBackgroundHandler(RemoteMessage message) =>
    _handleIndependentAndroidBookingPush(message);

Future<void> _handleIndependentAndroidBookingPush(
  RemoteMessage message, {
  bool Function()? mayDisplay,
}) async {
  if (!Platform.isAndroid || message.notification != null) return;
  if (BookingPushEnvelope.parse(message.data) == null) return;
  try {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    final platform = _FirebaseAndroidBookingPushPlatform();
    // Ack first even if the native notification plugin/permission is unavailable.
    await handleBookingDataPush(
      data: message.data,
      acknowledger: PublicBookingPushAcknowledger.fromEnvironment(),
      mayDisplay: mayDisplay,
      display: BookingPushNotificationDisplay(
        showNotification:
            (
              eventId,
              notificationId, {
              required title,
              required body,
              required kind,
            }) async {
              await platform.initialize((_) {});
              await platform.showBookingNotification(
                eventId,
                notificationId,
                title: title,
                body: body,
                kind: kind,
              );
            },
      ),
    );
  } catch (_) {
    // Firebase/config/network/plugin failures must never expose secrets in logs.
  }
}

const bookingPushChannelId = 'booking_added_private_v1';
const bookingCancelledPushChannelId = 'booking_cancelled_private_v1';

String bookingPushChannelForKind(String kind) => kind == 'booking_cancelled'
    ? bookingCancelledPushChannelId
    : bookingPushChannelId;

String bookingPushSoundForKind(String kind) =>
    kind == 'booking_cancelled' ? 'booking_cancelled' : 'booking_added';

/// Shared by foreground/background, with no patient text in public metadata.
AndroidNotificationDetails bookingPushAndroidDetails({
  required String eventId,
  required String kind,
}) => AndroidNotificationDetails(
  bookingPushChannelForKind(kind),
  kind == 'booking_cancelled' ? 'إلغاء الحجوزات' : 'تنبيهات الحجوزات',
  channelDescription: 'تنبيهات المواعيد وحجوزات الدور من المركز',
  importance: Importance.high,
  priority: Priority.high,
  icon: '@mipmap/ic_launcher',
  // Android's default public version hides title/body and shows generic
  // app metadata on the lock screen. Never use public visibility here.
  visibility: NotificationVisibility.private,
  tag: eventId.toLowerCase(),
  onlyAlertOnce: true,
  sound: RawResourceAndroidNotificationSound(bookingPushSoundForKind(kind)),
);

const _installationIdKey = 'booking-push.installation-id.v1';
const _channel = AndroidNotificationChannel(
  bookingPushChannelId,
  'تنبيهات الحجوزات',
  description: 'تنبيهات المواعيد وحجوزات الدور من المركز',
  importance: Importance.high,
  showBadge: true,
  sound: RawResourceAndroidNotificationSound('booking_added'),
);
const _cancelledChannel = AndroidNotificationChannel(
  bookingCancelledPushChannelId,
  'إلغاء الحجوزات',
  description: 'تنبيه إلغاء حجز',
  importance: Importance.high,
  sound: RawResourceAndroidNotificationSound('booking_cancelled'),
);

/// Extract only the opaque server event identifier. No patient details are
/// retained in local-notification payloads or routing state.
String? bookingEventIdFromPushData(Map<String, Object?> data) {
  final eventId = data['event_id'];
  if (eventId is! String ||
      !RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        caseSensitive: false,
      ).hasMatch(eventId)) {
    return null;
  }
  return eventId;
}

String? bookingEventIdFromLocalPayload(String? payload) {
  if (payload == null || payload.isEmpty) return null;
  try {
    final value = jsonDecode(payload);
    if (value is Map) {
      return bookingEventIdFromPushData(Map<String, Object?>.from(value));
    }
  } on FormatException {
    return null;
  } on TypeError {
    return null;
  }
  return null;
}

String bookingPushTitle(Map<String, Object?> data) {
  final isQueue = data['entity'] == 'queue_patients';
  final kind = data['booking_kind'] == 'review' ? 'review' : 'new';
  if (isQueue) return kind == 'review' ? 'مراجعة في الدور' : 'دور جديد';
  return kind == 'review' ? 'موعد متابعة' : 'موعد جديد';
}

String bookingPushBody(Map<String, Object?> data) {
  final isQueue = data['entity'] == 'queue_patients';
  final status = '${data['booking_status'] ?? ''}';
  final label = isQueue
      ? switch (status) {
          'done' => 'مكتمل',
          'waiting' => 'في الانتظار',
          _ => 'في الانتظار',
        }
      : switch (status) {
          'pending' || 'upcoming' => 'قادم',
          'scheduled' => 'مجدول',
          'completed' => 'مكتمل',
          'cancelled' => 'ملغى',
          'no_show' => 'لم يحضر',
          _ => 'مجدول',
        };
  return 'الحالة: $label';
}

/// The native boundary, kept injectable so session races can be exercised
/// without loading Firebase or Android plugins in a test process.
abstract interface class AndroidBookingPushPlatform {
  bool get isSupported;
  Future<void> initialize(void Function(String? payload) onOpened);
  Stream<RemoteMessage> get foregroundMessages;
  Stream<RemoteMessage> get openedMessages;
  Stream<String> get tokenChanges;
  Future<bool> requestPermission();
  Future<String?> getToken();
  Future<RemoteMessage?> getInitialMessage();
  Future<String?> getInitialLocalPayload();
  Future<void> showForeground(
    String eventId,
    int notificationId, {
    required String title,
    required String body,
  });
  Future<void> cancelNotification(int notificationId);
}

/// Optional richer native boundary; old platform fakes remain compatible.
abstract interface class AndroidBookingPushKindPlatform {
  Future<void> showBookingNotification(
    String eventId,
    int notificationId, {
    required String title,
    required String body,
    required String kind,
  });
}

class _FirebaseAndroidBookingPushPlatform
    implements AndroidBookingPushPlatform, AndroidBookingPushKindPlatform {
  _FirebaseAndroidBookingPushPlatform({
    FlutterLocalNotificationsPlugin? localNotifications,
    this._messaging,
  }) : _localNotifications =
           localNotifications ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _localNotifications;
  final _notificationTags = <int, String>{};
  FirebaseMessaging? _messaging;
  FirebaseMessaging get _fcm => _messaging ??= FirebaseMessaging.instance;

  @override
  bool get isSupported => Platform.isAndroid;

  @override
  Future<void> initialize(void Function(String?) onOpened) async {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    await _localNotifications.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
      onDidReceiveNotificationResponse: (response) =>
          onOpened(response.payload),
    );
    await _localNotifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(_channel);
    await _localNotifications
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(_cancelledChannel);
  }

  @override
  Stream<RemoteMessage> get foregroundMessages => FirebaseMessaging.onMessage;
  @override
  Stream<RemoteMessage> get openedMessages =>
      FirebaseMessaging.onMessageOpenedApp;

  // firebase_messaging 17's register/onRegistered returns a FID. The current
  // sender uses FCM message.token, so changing this boundary alone would break
  // delivery. Migrate sender and Android FID opt-in together before removing
  // these legacy token calls. See firebase.google.com/docs/cloud-messaging/
  // flutter/get-started#access-firebase-installation-id.
  @override
  Stream<String> get tokenChanges =>
      // ignore: deprecated_member_use
      _fcm.onTokenRefresh;
  @override
  Future<String?> getToken() =>
      // ignore: deprecated_member_use
      _fcm.getToken();

  @override
  Future<bool> requestPermission() async {
    final permission = await _fcm.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    return permission.authorizationStatus == AuthorizationStatus.authorized ||
        permission.authorizationStatus == AuthorizationStatus.provisional;
  }

  @override
  Future<RemoteMessage?> getInitialMessage() => _fcm.getInitialMessage();

  @override
  Future<String?> getInitialLocalPayload() async {
    final launch = await _localNotifications.getNotificationAppLaunchDetails();
    return launch?.didNotificationLaunchApp == true
        ? launch?.notificationResponse?.payload
        : null;
  }

  @override
  Future<void> showForeground(
    String eventId,
    int notificationId, {
    required String title,
    required String body,
  }) => showBookingNotification(
    eventId,
    notificationId,
    title: title,
    body: body,
    kind: 'booking_added',
  );

  @override
  Future<void> showBookingNotification(
    String eventId,
    int notificationId, {
    required String title,
    required String body,
    required String kind,
  }) async {
    _notificationTags[notificationId] = eventId.toLowerCase();
    if (_notificationTags.length > 256) {
      _notificationTags.remove(_notificationTags.keys.first);
    }
    await _localNotifications.show(
      id: notificationId,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: bookingPushAndroidDetails(eventId: eventId, kind: kind),
      ),
      payload: jsonEncode({'event_id': eventId}),
    );
  }

  @override
  Future<void> cancelNotification(int notificationId) =>
      _localNotifications.cancel(
        id: notificationId,
        tag: _notificationTags.remove(notificationId),
      );
}

/// Own this object for the authenticated app lifetime. Call
/// [registerForClinicAccount] only after a current, active `clinic` membership
/// has been renewed. Call [unregisterForCurrentSession] before Supabase logout
/// so the authenticated RPC can remove this installation's token.
class AndroidBookingPushManager {
  AndroidBookingPushManager({
    this._storage = const FlutterSecureStorage(),
    FlutterLocalNotificationsPlugin? localNotifications,
    FirebaseMessaging? messaging,
    AndroidBookingPushPlatform? platform,
    Random? random,
    BookingPushAcknowledger? acknowledger,
    BookingPushDisplay? dataPushDisplay,
  }) : _platform =
           platform ??
           _FirebaseAndroidBookingPushPlatform(
             localNotifications: localNotifications,
             messaging: messaging,
           ),
       _random = random ?? Random.secure(),
       _acknowledger =
           acknowledger ?? PublicBookingPushAcknowledger.fromEnvironment(),
       _injectedDataPushDisplay = dataPushDisplay;

  final FlutterSecureStorage _storage;
  final AndroidBookingPushPlatform _platform;
  final Random _random;
  final BookingPushAcknowledger _acknowledger;
  final BookingPushDisplay? _injectedDataPushDisplay;
  Future<void> _dataPushWork = Future<void>.value();
  static int _nextNotificationId =
      DateTime.now().microsecondsSinceEpoch & 0x7fffffff;

  _BookingPushSession? _session;
  int _generation = 0;
  String? _installationId;
  Future<String>? _installationIdLoading;
  Future<bool>? _initializing;
  Future<void> _serverWork = Future<void>.value();
  bool _initialNotificationsRequested = false;
  bool _ready = false;
  bool _disposed = false;

  bool get isSupported => _platform.isSupported;

  Future<bool> _ensureReady() async {
    if (!isSupported || _disposed) return false;
    if (_ready) return true;
    return _initializing ??= _initialize();
  }

  Future<bool> _initialize() async {
    try {
      await _platform.initialize((payload) {
        final session = _session;
        if (session == null) return;
        _openEvent(session, bookingEventIdFromLocalPayload(payload));
      });
      if (_disposed) return false;
      _ready = true;
      return true;
    } catch (_) {
      return false;
    } finally {
      _initializing = null;
    }
  }

  /// Returns false when Firebase, Android notification permission, or an FCM
  /// token is unavailable. The rest of the app continues normally.
  Future<bool> registerForClinicAccount({
    required String userId,
    required SupabaseBookingAlertsTransport transport,
    required void Function(String eventId) onOpened,
  }) async {
    if (_disposed || !isSupported || userId.trim().isEmpty) return false;
    final previous = _invalidateSession();
    unawaited(_cancelSubscriptions(previous));
    final session = _BookingPushSession(
      userId: userId,
      generation: _generation,
      transport: transport,
      onOpened: onOpened,
      launchOwner: previous?.userId == userId
          ? previous!.launchOwner
          : Object(),
    );
    _session = session;
    _foregroundOwner = this;
    _foregroundGeneration++;
    _suppressUnownedForegroundDisplay = false;
    try {
      if (!await _ensureReady() || !_isCurrent(session)) return false;
      session.subscriptions.add(
        _platform.foregroundMessages.listen((message) {
          if (_earlyForegroundSubscription != null &&
              message.data['type'] == 'booking_alert') {
            return;
          }
          unawaited(_showForeground(session, message));
        }, onError: _ignoreStreamError),
      );
      session.subscriptions.add(
        _platform.openedMessages.listen(
          (message) => _handleOpened(session, message),
          onError: _ignoreStreamError,
        ),
      );
      if (!_initialNotificationsRequested) {
        _initialNotificationsRequested = true;
        unawaited(_readInitialRemoteNotification(session));
        unawaited(_readInitialLocalNotification(session));
      }

      final permission = await _platform.requestPermission();
      if (!_isCurrent(session) || !permission) return false;
      session.notificationsAllowed = true;
      // Listen before requesting the token: a refresh may arrive while the
      // original lookup is still pending, and must supersede its older value.
      session.subscriptions.add(
        _platform.tokenChanges.listen((nextToken) {
          if (!_isCurrent(session) || nextToken.trim().isEmpty) return;
          final version = ++session.tokenVersion;
          session.latestRegistration = _registerToken(
            session,
            nextToken,
            version,
          );
          unawaited(session.latestRegistration!);
        }, onError: _ignoreStreamError),
      );
      final tokenVersion = session.tokenVersion;
      final token = await _platform.getToken();
      if (!_isCurrent(session)) return false;
      if (tokenVersion != session.tokenVersion) {
        final registered = await session.latestRegistration ?? false;
        return registered && _isCurrent(session);
      }
      if (token == null || token.trim().isEmpty) return false;
      final registered = await _registerToken(session, token, tokenVersion);
      return registered && _isCurrent(session);
    } catch (_) {
      // Registration is retried on the next session/app start and token change.
      return false;
    }
  }

  bool _isCurrent(_BookingPushSession session) =>
      !_disposed &&
      identical(_session, session) &&
      session.generation == _generation;

  Future<bool> _registerToken(
    _BookingPushSession session,
    String token,
    int version,
  ) async {
    try {
      if (!_isCurrent(session)) return false;
      final installationId = await _getInstallationId();
      if (!_isCurrent(session) || version != session.tokenVersion) return false;
      final registered = await _withServerOrder(() async {
        if (!_isCurrent(session) || version != session.tokenVersion) {
          return false;
        }
        await session.transport.registerInstallation(installationId, token);
        return _isCurrent(session) && version == session.tokenVersion;
      });
      return registered &&
          _isCurrent(session) &&
          version == session.tokenVersion;
    } catch (_) {
      return false;
    }
  }

  // A request already sent to the server cannot be cancelled by a generation
  // check. Keep removal and subsequent registration ordered behind it, so its
  // late completion cannot restore a signed-out account's device registration.
  Future<T> _withServerOrder<T>(Future<T> Function() action) {
    final result = _serverWork.then((_) => action());
    _serverWork = result.then<void>((_) {}, onError: _ignoreStreamError);
    return result;
  }

  Future<String> _getInstallationId() =>
      _installationIdLoading ??= _loadInstallationId();

  Future<String> _loadInstallationId() async {
    try {
      final existing =
          _installationId ?? await _storage.read(key: _installationIdKey);
      if (existing != null && existing.trim().isNotEmpty) {
        return _installationId = existing;
      }
      final bytes = List<int>.generate(24, (_) => _random.nextInt(256));
      final created = base64Url.encode(bytes).replaceAll('=', '');
      await _storage.write(key: _installationIdKey, value: created);
      return _installationId = created;
    } finally {
      _installationIdLoading = null;
    }
  }

  Future<void> _readInitialRemoteNotification(
    _BookingPushSession session,
  ) async {
    try {
      final initial = await _platform.getInitialMessage();
      if (initial != null) {
        _openInitialEvent(session, bookingEventIdFromPushData(initial.data));
      }
    } catch (_) {
      // Cold-start lookup failure must not interrupt device registration.
    }
  }

  Future<void> _readInitialLocalNotification(
    _BookingPushSession session,
  ) async {
    try {
      final payload = await _platform.getInitialLocalPayload();
      _openInitialEvent(session, bookingEventIdFromLocalPayload(payload));
    } catch (_) {
      // Native notifications have a separate cold-start path from FCM.
    }
  }

  void _handleOpened(_BookingPushSession session, RemoteMessage message) =>
      _openEvent(session, bookingEventIdFromPushData(message.data));

  void _openInitialEvent(_BookingPushSession session, String? eventId) {
    final active = _session;
    // Lease renewal may replace the same user's registration while the native
    // launch query is pending. Logout and account switches break this lineage.
    if (active == null || !identical(active.launchOwner, session.launchOwner)) {
      return;
    }
    _openEvent(active, eventId);
  }

  void _openEvent(_BookingPushSession session, String? eventId) {
    if (!_isCurrent(session) || eventId == null) return;
    try {
      session.onOpened(eventId);
    } catch (_) {
      // A disposed router or failed detail lookup cannot crash the push stream.
    }
  }

  Future<void> _showForeground(
    _BookingPushSession session,
    RemoteMessage message,
  ) async {
    if (!_isCurrent(session)) return;
    if (message.data['type'] == 'booking_alert') {
      // Data-only is mandatory: the OS must never render sender-supplied text.
      if (message.notification != null) return;
      final work = _dataPushWork.then((_) async {
        await handleBookingDataPush(
          data: message.data,
          acknowledger: _acknowledger,
          display:
              _injectedDataPushDisplay ??
              BookingPushNotificationDisplay(
                storage: _storage,
                showNotification:
                    (
                      eventId,
                      notificationId, {
                      required title,
                      required body,
                      required kind,
                    }) async {
                      if (!_isCurrent(session)) return;
                      final platform = _platform;
                      if (platform is AndroidBookingPushKindPlatform) {
                        await (platform as AndroidBookingPushKindPlatform)
                            .showBookingNotification(
                              eventId,
                              notificationId,
                              title: title,
                              body: body,
                              kind: kind,
                            );
                      } else {
                        await platform.showForeground(
                          eventId,
                          notificationId,
                          title: title,
                          body: body,
                        );
                      }
                      if (!_isCurrent(session)) {
                        await _platform.cancelNotification(notificationId);
                      }
                    },
              ),
          mayDisplay: () => _isCurrent(session) && session.notificationsAllowed,
        );
      });
      // Serialize show/cancel across account generations, so a late old native
      // show cannot overwrite or cancel a replacement's stable event ID.
      _dataPushWork = work.then<void>((_) {}, onError: _ignoreStreamError);
      await _dataPushWork;
      return;
    }
    final eventId = bookingEventIdFromPushData(message.data);
    if (eventId == null) return;
    final deliveryId = bookingEventIdFromPushData({
      'event_id': message.data['delivery_id'],
    });
    // A delayed legacy push must not acknowledge the newest resend instead of
    // the attempt that actually reached this app. Inbox fetches reconcile old
    // pushes that do not have an opaque delivery identifier.
    if (deliveryId != null) _acknowledgeReceipt(session, eventId, deliveryId);
    if (!_isCurrent(session) || !session.notificationsAllowed) return;
    final displayKey = '$eventId:${deliveryId ?? eventId}';
    if (!session.displayedEvents.add(displayKey)) return;
    // Bound deduplication memory for a long-running clinic session.
    if (session.displayedEvents.length > 128) {
      session.displayedEvents.remove(session.displayedEvents.first);
    }
    // Native IDs identify this display attempt, so a late old show/cancel
    // cannot remove a new session's notification for the same booking event.
    final notificationId = _nextNotificationId++ & 0x7fffffff;
    try {
      final data = Map<String, Object?>.from(message.data);
      await _platform.showForeground(
        eventId,
        notificationId,
        title: bookingPushTitle(data),
        body: bookingPushBody(data),
      );
      if (!_isCurrent(session)) {
        await _platform.cancelNotification(notificationId);
      }
    } catch (_) {
      session.displayedEvents.remove(displayKey);
    }
  }

  static const _receiptRetryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 3),
    Duration(seconds: 10),
  ];

  void _acknowledgeReceipt(
    _BookingPushSession session,
    String eventId,
    String deliveryId,
  ) {
    final key = '$eventId:$deliveryId';
    if (!_isCurrent(session) ||
        session.receivedEvents.contains(key) ||
        session.pendingReceipts.length >= 128 ||
        !session.pendingReceipts.add(key)) {
      return;
    }
    // Receipt storage is independent of displaying the notification: the
    // sender may not yet have committed its FCM success or the RPC may be slow.
    unawaited(_tryReceipt(session, eventId, deliveryId, key, 0));
  }

  Future<void> _tryReceipt(
    _BookingPushSession session,
    String eventId,
    String deliveryId,
    String key,
    int attempt,
  ) async {
    if (!_isCurrent(session)) return;
    var confirmed = false;
    try {
      confirmed = await session.transport.markReceived(
        eventId,
        deliveryId: deliveryId,
      );
    } catch (_) {
      // A transient network failure follows the same bounded retry path as an
      // FCM message that arrived before its sender finished the DB lease.
    }
    if (!_isCurrent(session)) return;
    if (confirmed) {
      session.pendingReceipts.remove(key);
      session.receivedEvents.add(key);
      if (session.receivedEvents.length > 128) {
        session.receivedEvents.remove(session.receivedEvents.first);
      }
      return;
    }
    if (attempt >= _receiptRetryDelays.length) {
      session.pendingReceipts.remove(key);
      return;
    }
    session.receiptTimers[key] = Timer(_receiptRetryDelays[attempt], () {
      session.receiptTimers.remove(key);
      unawaited(_tryReceipt(session, eventId, deliveryId, key, attempt + 1));
    });
  }

  static void _ignoreStreamError(Object error, StackTrace stack) {}

  _BookingPushSession? _invalidateSession() {
    if (identical(_foregroundOwner, this)) {
      _foregroundOwner = null;
      _foregroundGeneration++;
      _suppressUnownedForegroundDisplay = true;
    }
    final previous = _session;
    _generation++;
    _session = null;
    if (previous != null) {
      for (final timer in previous.receiptTimers.values) {
        timer.cancel();
      }
      previous.receiptTimers.clear();
      previous.pendingReceipts.clear();
    }
    return previous;
  }

  Future<void> _cancelSubscriptions(_BookingPushSession? session) async {
    if (session == null) return;
    for (final subscription in session.subscriptions) {
      try {
        await subscription.cancel();
      } catch (_) {
        // A native stream cancellation failure must not interrupt sign-out.
      }
    }
    session.subscriptions.clear();
  }

  /// Must run before sign-out/account-switch invalidates the old auth token.
  Future<void> unregisterForCurrentSession() async {
    // Invalidate before the first await, including when secure storage is empty
    // or unavailable. No queued callback can route or display after this point.
    final previous = _invalidateSession();
    final cancellation = _cancelSubscriptions(previous);
    try {
      if (previous != null) {
        // Reserve this position before reading storage; a new account's
        // registration must not be removed by a delayed logout cleanup.
        await _withServerOrder(() async {
          final installationId =
              _installationId ?? await _storage.read(key: _installationIdKey);
          if (installationId == null || installationId.trim().isEmpty) return;
          await previous.transport.unregisterInstallation(installationId);
        });
      }
    } catch (_) {
      // Do not block account logout; sender still checks active membership.
    }
    await cancellation;
  }

  Future<void> dispose() async {
    _disposed = true;
    final previous = _invalidateSession();
    _ready = false;
    await _cancelSubscriptions(previous);
  }
}

class _BookingPushSession {
  _BookingPushSession({
    required this.userId,
    required this.generation,
    required this.transport,
    required this.onOpened,
    required this.launchOwner,
  });

  final String userId;
  final int generation;
  final SupabaseBookingAlertsTransport transport;
  final void Function(String eventId) onOpened;
  final Object launchOwner;
  final subscriptions = <StreamSubscription<Object?>>[];
  final receivedEvents = <String>{};
  final pendingReceipts = <String>{};
  final receiptTimers = <String, Timer>{};
  final displayedEvents = <String>{};
  bool notificationsAllowed = false;
  int tokenVersion = 0;
  Future<bool>? latestRegistration;
}
