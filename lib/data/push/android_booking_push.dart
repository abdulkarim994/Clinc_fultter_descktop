/// Android booking notifications. Firebase failures never block local app use.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math';
import 'dart:typed_data';
import 'package:pointycastle/export.dart'
    show AESEngine, AEADParameters, GCMBlockCipher, KeyParameter;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:flutter/widgets.dart' show WidgetsBinding, AppLifecycleState;
import 'package:http/http.dart' as http;
import '../cloud/booking_alerts_transport.dart';
import '../cloud/session_store.dart' show SecureStorageKv, SecureSessionStore;
import '../cloud/gotrue_client.dart' show GotrueSession;
import '../cloud/supabase_boot.dart' show sdkSessionKeyFor;

const _scopeKey = 'booking-push.scope.v9';
const _kv = SecureStorageKv();
const _cancelChannel = 'booking_cancel_v9';

// Bounded opaque receipts also cover foreground → background isolate handover.
// A slot collision may replace an old marker but never suppress a different id.
String _postKey(String delivery) =>
    'booking.posted.v9.${bookingNotificationId(delivery) % 128}';
Future<void> _rememberPost(String delivery) async {
  try {
    await _kv.write(_postKey(delivery), delivery);
  } catch (_) {}
}

int bookingNotificationId(String id) => id.codeUnits.fold<int>(
  5381,
  (hash, unit) => (hash * 33 + unit) & 0x7fffffff,
);

typedef BookingNotice = ({String title, String body});

BookingNotice? bookingNotificationCopy(BookingEventDetails details) {
  final booking = details.booking;
  final event = details.event;
  final status = booking[event.entity == 'queue_patients' ? 'state' : 'status'];
  final cancelled = event.bookingStatus == 'cancelled';
  if (!details.trayEligible ||
      event.isRead ||
      cancelled != (status == 'cancelled') ||
      const {'completed', 'done', 'no_show', 'archived'}.contains(status)) {
    return null;
  }
  return _formatNotice(booking, cancelled);
}

BookingNotice _formatNotice(Map<String, Object?> booking, bool cancelled) {
  final subject = bookingSubjectLine(booking) ?? 'حجز';
  final raw = (booking['time'] ?? booking['est_time'] ?? '').toString();
  final match = RegExp(
    r'^(\d{1,2}):([0-5]\d)(?::\d{2})?$',
  ).firstMatch(raw.trim());
  final hour = int.tryParse(match?[1] ?? '') ?? -1;
  final label = hour >= 0 && hour < 24
      ? 'الساعة ${hour % 12 == 0 ? 12 : hour % 12}:${match![2]} ${hour < 12 ? "صباحًا" : "مساءً"}'
      : cancelled
      ? 'لم يتم تعيين وقت'
      : 'لم يتم تعيين وقت، بانتظارك لتعيين وقت للمريض';
  return (title: cancelled ? 'إلغاء موعد · $subject' : subject, body: label);
}

// The device key never travels via FCM. A message cannot be replayed under
// another delivery id, or on a device/account with a different key.
BookingNotice? openBookingNotice(
  String sealed,
  String key,
  String eventId,
  String deliveryId, {
  DateTime? now,
}) {
  try {
    final bytes = base64Url.decode(base64Url.normalize(sealed));
    if (bytes.length <= 28 || bytes.length > 3000) return null;
    final aes = GCMBlockCipher(AESEngine())
      ..init(
        false,
        AEADParameters(
          KeyParameter(base64.decode(key)),
          128,
          bytes.sublist(0, 12),
          Uint8List.fromList(utf8.encode('booking10:$eventId:$deliveryId')),
        ),
      );
    final plain = aes.process(bytes.sublist(12));
    final notice = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    if ((notice['expires'] as int) * 1000 <=
        (now ?? DateTime.now()).millisecondsSinceEpoch) {
      return null;
    }
    return _formatNotice(notice, notice['cancelled'] as bool);
  } catch (_) {
    return null;
  }
}

// Delivery and display use the session already bound to this installation.
// Never rotate a refresh token in the background isolate.
@pragma('vm:entry-point')
Future<void> bookingBackgroundMessage(RemoteMessage message) async {
  if (message.data['schema'] != '9') return;
  final eventId = bookingEventIdFromPushData(message.data);
  final deliveryId = bookingEventIdFromPushData({
    'event_id': message.data['delivery_id'],
  });
  if (eventId == null || deliveryId == null) return;
  final client = http.Client();
  try {
    final scope = await _kv.read(_scopeKey);
    if (scope == null) return;
    final config = jsonDecode(scope) as Map;
    final url = config['url'] as String;
    final raw =
        await _kv.read(SecureSessionStore.storageKey) ??
        await _kv.read(sdkSessionKeyFor(url));
    if (raw == null) return;
    final session = GotrueSession.fromJson(jsonDecode(raw));
    if (session == null || session.userId != config['uid']) return;
    final transport = SupabaseBookingAlertsTransport(
      baseUrl: url,
      anonKey: config['key'] as String,
      accessToken: () async => session.accessToken,
      expectedUserId: session.userId,
      timeout: const Duration(seconds: 5),
      httpClient: client,
    );
    if (await _kv.read(_postKey(deliveryId)) == deliveryId) return;
    final platform = _FirebaseAndroidBookingPushPlatform();
    await platform.initLocal((_) {});
    final sealed = message.data['sealed'];
    BookingNotice? notice = sealed is String
        ? openBookingNotice(
            sealed,
            config['noticeKey'] as String? ?? '',
            eventId,
            deliveryId,
          )
        : null;
    // Older senders or a just-rotated device key require an authorized lookup.
    // Never replace a clinical notice with a generic prompt on a failed fetch.
    if (notice == null) {
      for (final delay in [0, 1, 2]) {
        if (delay > 0) await Future<void>.delayed(Duration(seconds: delay));
        if (await _kv.read(_scopeKey) != scope) return;
        try {
          notice = bookingNotificationCopy(
            await transport.getEventDetails(eventId),
          );
          break;
        } on BookingAlertsException catch (e) {
          if (e.code != 'offline' && (e.statusCode ?? 0) < 500) return;
        }
      }
    }
    if (notice == null || await _kv.read(_scopeKey) != scope) return;
    final id = bookingNotificationId(deliveryId);
    await platform.showForeground(
      eventId,
      id,
      title: notice.title,
      body: notice.body,
    );
    if (await _kv.read(_scopeKey) != scope) {
      await platform.cancelNotification(id);
      return;
    }
    await _rememberPost(deliveryId);
    final pendingKey = 'booking.receipt.${session.userId}.$deliveryId';
    try {
      await _kv.write(pendingKey, eventId);
    } catch (_) {}
    for (final delay in [0, 1, 3]) {
      if (delay > 0) await Future<void>.delayed(Duration(seconds: delay));
      if (await _kv.read(_scopeKey) != scope) return;
      try {
        if (await transport.markReceived(eventId, deliveryId: deliveryId)) {
          await _kv.delete(pendingKey);
          return;
        }
      } on BookingAlertsException catch (e) {
        if (e.statusCode == 401) break;
      }
    }
  } catch (_) {
    // A revoked membership or blocked channel cannot generate a receipt.
  } finally {
    client.close();
  }
}

const bookingPushChannelId = 'booking_alerts';
const _installationIdKey = 'booking-push.installation-id.v1';
const _channel = AndroidNotificationChannel(
  bookingPushChannelId,
  'تنبيهات الحجوزات',
  description: 'تنبيهات المواعيد وحجوزات الدور من المركز',
  importance: Importance.high,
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

class _FirebaseAndroidBookingPushPlatform
    implements AndroidBookingPushPlatform {
  _FirebaseAndroidBookingPushPlatform({
    FlutterLocalNotificationsPlugin? localNotifications,
    this._messaging,
  }) : _localNotifications =
           localNotifications ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _localNotifications;
  FirebaseMessaging? _messaging;
  FirebaseMessaging get _fcm => _messaging ??= FirebaseMessaging.instance;

  @override
  bool get isSupported => Platform.isAndroid;

  @override
  Future<void> initialize(void Function(String?) onOpened) async {
    if (Firebase.apps.isEmpty) await Firebase.initializeApp();
    FirebaseMessaging.onBackgroundMessage(bookingBackgroundMessage);
    await initLocal(onOpened);
  }

  Future<void> initLocal(void Function(String?) onOpened) async {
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
  }) async {
    final cancel = title.startsWith('إلغاء موعد');
    await _localNotifications.show(
      id: notificationId,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          cancel ? _cancelChannel : bookingPushChannelId,
          cancel ? 'إلغاء الحجوزات' : 'تنبيهات الحجوزات',
          visibility: NotificationVisibility.private,
          onlyAlertOnce: true,
          sound: cancel
              ? const RawResourceAndroidNotificationSound('booking_cancel')
              : null,
          channelDescription: 'تنبيهات المواعيد وحجوزات الدور من المركز',
          importance: Importance.high,
          priority: Priority.high,
          icon: '@mipmap/ic_launcher',
        ),
      ),
      payload: jsonEncode({'event_id': eventId}),
    );
    // Android may discard a post to a disabled notification channel silently.
    for (final ms in [0, 80, 250]) {
      if (ms > 0) await Future<void>.delayed(Duration(milliseconds: ms));
      if ((await _localNotifications.getActiveNotifications()).any(
        (n) => n.id == notificationId,
      )) {
        return;
      }
    }
    throw StateError('booking notification was not posted');
  }

  Future<void> clearBookingNotifications() async {
    for (final n in await _localNotifications.getActiveNotifications()) {
      if (n.id != null &&
          (n.channelId == bookingPushChannelId ||
              n.channelId == _cancelChannel ||
              bookingEventIdFromLocalPayload(n.payload) != null)) {
        await cancelNotification(n.id!);
      }
    }
  }

  @override
  Future<void> cancelNotification(int notificationId) =>
      _localNotifications.cancel(id: notificationId);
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
  }) : _platform =
           platform ??
           _FirebaseAndroidBookingPushPlatform(
             localNotifications: localNotifications,
             messaging: messaging,
           ),
       _random = random ?? Random.secure();

  final FlutterSecureStorage _storage;
  final AndroidBookingPushPlatform _platform;
  final Random _random;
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
    try {
      if (!await _ensureReady() || !_isCurrent(session)) return false;
      session.subscriptions.add(
        _platform.foregroundMessages.listen(
          (message) => unawaited(_showForeground(session, message)),
          onError: _ignoreStreamError,
        ),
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
      session.subscriptions.add(
        transport.traySignals.listen((signal) {
          if (!_isCurrent(session) ||
              WidgetsBinding.instance.lifecycleState !=
                  AppLifecycleState.resumed) {
            return;
          }
          final event = bookingEventIdFromPushData(signal);
          final delivery = bookingEventIdFromPushData({
            'event_id': signal['delivery_id'],
          });
          if (event == null || delivery == null) return;
          unawaited(
            _showForeground(
              session,
              RemoteMessage(
                data: {
                  'schema': '9',
                  'event_id': event,
                  'delivery_id': delivery,
                },
              ),
            ),
          );
        }, onError: _ignoreStreamError),
      );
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
      if (token == null || token.trim().isEmpty) {
        _retryDevice(session, tokenVersion);
        return false;
      }
      final registered = await _registerToken(session, token, tokenVersion);
      return registered && _isCurrent(session);
    } catch (_) {
      if (session.notificationsAllowed) {
        _retryDevice(session, session.tokenVersion);
      }
      return false;
    }
  }

  void _retryDevice(_BookingPushSession session, int version) {
    if (!_isCurrent(session) ||
        version != session.tokenVersion ||
        _platform is! _FirebaseAndroidBookingPushPlatform) {
      return;
    }
    session.registrationTimer?.cancel();
    final seconds = [2, 5, 15, 30, 60][session.attempts.clamp(0, 4)];
    session.attempts++;
    session.registrationTimer = Timer(Duration(seconds: seconds), () async {
      if (!_isCurrent(session) || version != session.tokenVersion) return;
      try {
        final token = await _platform.getToken();
        if (token != null && token.trim().isNotEmpty) {
          await _registerToken(session, token, version);
          return;
        }
      } catch (_) {}
      _retryDevice(session, version);
    });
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
        if (_platform is _FirebaseAndroidBookingPushPlatform) {
          final oldScope = await _kv.read(_scopeKey);
          final old = oldScope == null ? null : jsonDecode(oldScope) as Map;
          final key =
              (old != null &&
                      old['uid'] == session.userId &&
                      old['url'] == session.transport.baseUrl
                  ? (old['noticeKey'] as String?)
                  : null) ??
              base64.encode(
                List<int>.generate(32, (_) => _random.nextInt(256)),
              );
          if (!_isCurrent(session)) return false;
          session.noticeKey = key;
          await _kv.write(
            _scopeKey,
            jsonEncode({
              'url': session.transport.baseUrl,
              'key': session.transport.anonKey,
              'uid': session.userId,
              'noticeKey': key,
            }),
          );
          if (!_isCurrent(session)) return false;
          unawaited(_replayReceipts(session));
          await session.transport.registerNoticeDevice(
            _serverId(installationId),
            token,
            key,
          );
        } else {
          await session.transport.registerInstallation(
            _serverId(installationId),
            token,
          );
        }
        return _isCurrent(session) && version == session.tokenVersion;
      });
      if (!registered ||
          !_isCurrent(session) ||
          version != session.tokenVersion) {
        return false;
      }
      session.registrationTimer?.cancel();
      session.attempts = 0;
      return true;
    } catch (_) {
      _retryDevice(session, version);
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

  String _serverId(String id) =>
      _platform is _FirebaseAndroidBookingPushPlatform ? 'v10_$id' : id;

  Future<void> _replayReceipts(_BookingPushSession session) async {
    final prefix = 'booking.receipt.${session.userId}.';
    try {
      final saved = await _kv.entriesWithPrefix(prefix);
      for (final entry in saved.entries) {
        if (!_isCurrent(session)) return;
        final delivery = entry.key.substring(prefix.length);
        // A failed or retired event must never block the other receipts.
        try {
          final ok = await session.transport.markReceived(
            entry.value,
            deliveryId: delivery,
          );
          if (!_isCurrent(session)) return;
          if (ok) {
            await _kv.delete(entry.key);
          } else {
            _acknowledgeReceipt(session, entry.value, delivery);
          }
        } on BookingAlertsException catch (e) {
          if (e.code == 'event_unavailable' || e.code == 'forbidden') {
            await _kv.delete(entry.key);
          } else {
            _acknowledgeReceipt(session, entry.value, delivery);
          }
        }
      }
    } catch (_) {}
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
    final eventId = bookingEventIdFromPushData(message.data);
    if (eventId == null) return;
    final deliveryId = bookingEventIdFromPushData({
      'event_id': message.data['delivery_id'],
    });
    // Realtime and FCM race for the same delivery. Manual resends get a new ID.
    if (!_isCurrent(session) || !session.notificationsAllowed) return;
    final displayKey = '$eventId:${deliveryId ?? eventId}';
    final sealed = message.data['sealed'];
    final embedded =
        sealed is String && deliveryId != null && session.noticeKey != null
        ? openBookingNotice(sealed, session.noticeKey!, eventId, deliveryId)
        : null;
    // A realtime wake can be waiting on a failing HTTP call when FCM arrives.
    // Let the verified payload win, even if the first request is still in flight.
    final first = session.displayedEvents.add(displayKey);
    if (!first &&
        (embedded == null || !session.loadingDetails.contains(displayKey))) {
      return;
    }
    if (embedded == null && message.data['schema'] == '9') {
      session.loadingDetails.add(displayKey);
    }
    if (embedded != null) session.loadingDetails.remove(displayKey);
    // Bound deduplication memory for a long-running clinic session.
    if (session.displayedEvents.length > 128) {
      session.displayedEvents.remove(session.displayedEvents.first);
    }
    // Native IDs identify this display attempt, so a late old show/cancel
    // cannot remove a new session's notification for the same booking event.
    final rich = message.data['schema'] == '9';
    var posting = false;
    final notificationId = rich
        ? bookingNotificationId(deliveryId ?? eventId)
        : _nextNotificationId++ & 0x7fffffff;
    try {
      if (rich &&
          deliveryId != null &&
          _platform is _FirebaseAndroidBookingPushPlatform &&
          await _kv.read(_postKey(deliveryId)) == deliveryId) {
        return;
      }
      final data = Map<String, Object?>.from(message.data);
      final notice =
          embedded ??
          (rich
              ? bookingNotificationCopy(
                  await session.transport.getEventDetails(eventId),
                )
              : (title: bookingPushTitle(data), body: bookingPushBody(data)));
      if (embedded == null &&
          rich &&
          !session.loadingDetails.remove(displayKey)) {
        return;
      }
      if (!_isCurrent(session) || notice == null) return;
      posting = true;
      await _platform.showForeground(
        eventId,
        notificationId,
        title: notice.title,
        body: notice.body,
      );
      if (!_isCurrent(session)) {
        await _platform.cancelNotification(notificationId);
      } else if (deliveryId != null) {
        if (rich && _platform is _FirebaseAndroidBookingPushPlatform) {
          unawaited(_rememberPost(deliveryId));
        }
        _acknowledgeReceipt(session, eventId, deliveryId);
      }
    } catch (_) {
      if (posting ||
          embedded != null ||
          !rich ||
          session.loadingDetails.remove(displayKey)) {
        session.displayedEvents.remove(displayKey);
      }
    } finally {
      if (embedded == null) session.loadingDetails.remove(displayKey);
    }
  }

  static const _receiptRetryDelays = [
    Duration(seconds: 1),
    Duration(seconds: 3),
    Duration(seconds: 10),
    Duration(seconds: 30),
    Duration(seconds: 60),
    Duration(seconds: 120),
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
    final pendingKey = 'booking.receipt.${session.userId}.$deliveryId';
    final persist = _platform is _FirebaseAndroidBookingPushPlatform;
    if (attempt == 0 && persist) {
      try {
        await _kv.write(pendingKey, eventId);
      } catch (_) {}
      if (!_isCurrent(session)) return;
    }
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
      if (persist) {
        try {
          await _kv.delete(pendingKey);
        } catch (_) {}
      }
      session.pendingReceipts.remove(key);
      session.receivedEvents.add(key);
      if (session.receivedEvents.length > 128) {
        session.receivedEvents.remove(session.receivedEvents.first);
      }
      return;
    }
    if (attempt >= (persist ? _receiptRetryDelays.length : 3)) {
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
    final previous = _session;
    _generation++;
    _session = null;
    if (previous != null) {
      for (final timer in previous.receiptTimers.values) {
        timer.cancel();
      }
      previous.receiptTimers.clear();
      previous.registrationTimer?.cancel();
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
          if (_platform is _FirebaseAndroidBookingPushPlatform) {
            await _kv.delete(_scopeKey);
            try {
              await _platform.clearBookingNotifications();
            } catch (_) {}
          }
          final installationId =
              _installationId ?? await _storage.read(key: _installationIdKey);
          if (installationId == null || installationId.trim().isEmpty) return;
          await previous.transport.unregisterInstallation(
            _serverId(installationId),
          );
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
  final loadingDetails = <String>{};
  String? noticeKey;
  bool notificationsAllowed = false;
  Timer? registrationTimer;
  int attempts = 0;
  int tokenVersion = 0;
  Future<bool>? latestRegistration;
}
