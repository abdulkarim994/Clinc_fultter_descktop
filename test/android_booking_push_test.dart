import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dental_clinic_flutter/data/push/android_booking_push.dart';
import 'package:dental_clinic_flutter/data/push/booking_push_ack.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';

const _eventId = '84e0e550-44ac-4e74-b351-e8e00b97376d';
const _otherEventId = 'a8ca4be0-76d1-4b9d-a85e-44133de79e99';
const _message = RemoteMessage(
  data: {
    'event_id': _eventId,
    'entity': 'appointments',
    'booking_kind': 'review',
    'booking_status': 'cancelled',
  },
);

void main() {
  group('booking push payload', () {
    test('accepts only a UUID event id for tap routing', () {
      expect(
        bookingEventIdFromPushData(const {
          'event_id': '84e0e550-44ac-4e74-b351-e8e00b97376d',
          'patient_name': 'must never be routed',
        }),
        '84e0e550-44ac-4e74-b351-e8e00b97376d',
      );
      expect(
        bookingEventIdFromPushData(const {'event_id': '../patients/1'}),
        isNull,
      );
      expect(
        bookingEventIdFromPushData(const {'patient_id': 'patient-1'}),
        isNull,
      );
      expect(bookingEventIdFromPushData(const {'event_id': 5}), isNull);
      expect(bookingPushTitle(_message.data), 'موعد متابعة');
      expect(bookingPushBody(_message.data), 'الحالة: ملغى');
      expect(
        bookingPushTitle(const {
          'entity': 'queue_patients',
          'booking_kind': 'new',
        }),
        'دور جديد',
      );
    });

    test('local-notification payload stores and extracts only event id', () {
      expect(
        bookingEventIdFromLocalPayload(
          '{"event_id":"84e0e550-44ac-4e74-b351-e8e00b97376d"}',
        ),
        '84e0e550-44ac-4e74-b351-e8e00b97376d',
      );
      expect(bookingEventIdFromLocalPayload('{broken'), isNull);
      expect(
        bookingEventIdFromLocalPayload(
          '"84e0e550-44ac-4e74-b351-e8e00b97376d"',
        ),
        isNull,
      );
      expect(
        bookingEventIdFromLocalPayload(
          '{"event_id":"84e0e550-44ac-4e74-b351-e8e00b97376d","patient_name":"سارة"}',
        ),
        '84e0e550-44ac-4e74-b351-e8e00b97376d',
      );
    });
  });

  group('Android booking push session lifecycle', () {
    late _FakePushPlatform platform;
    late _MemoryStorage storage;
    late _PushServer server;
    late AndroidBookingPushManager manager;
    late List<String> opened;

    setUp(() {
      platform = _FakePushPlatform();
      storage = _MemoryStorage();
      server = _PushServer();
      opened = [];
      manager = AndroidBookingPushManager(platform: platform, storage: storage);
    });

    tearDown(() async {
      await manager.dispose();
      await platform.close();
    });

    Future<bool> register([String userId = 'clinic-a']) =>
        manager.registerForClinicAccount(
          userId: userId,
          transport: _PushTransport(server, userId),
          onOpened: opened.add,
        );

    void registerInFakeTime(FakeAsync clock) {
      // The server-order future and native stream listeners must be created
      // inside the fake zone, so their continuations and retry timers are
      // controlled by the same clock.
      manager = AndroidBookingPushManager(platform: platform, storage: storage);
      var registered = false;
      unawaited(register().then((value) => registered = value));
      clock.flushMicrotasks();
      expect(registered, isTrue);
    }

    test(
      'data_ack_v1 foreground fetches private details without session receipt RPC',
      () async {
        await manager.dispose();
        final ack = _PublicAck();
        manager = AndroidBookingPushManager(
          platform: platform,
          storage: storage,
          acknowledger: ack,
        );
        expect(await register(), isTrue);
        platform.foreground.add(_dataMessage);
        platform.foreground.add(_dataMessage);
        await _until(() => ack.calls == 2);
        await _flush();
        expect(server.receipts, isEmpty);
        expect(platform.shown, [_eventId]);
        expect(platform.bodies.single, contains('Fixture private name'));
        expect(
          platform.visible.keys.single,
          bookingPushNotificationId(_eventId),
        );
      },
    );

    test(
      'data_ack_v1 logout during public fetch cannot display patient details',
      () async {
        await manager.dispose();
        final ack = _PublicAck()..gate = Completer<void>();
        manager = AndroidBookingPushManager(
          platform: platform,
          storage: storage,
          acknowledger: ack,
        );
        expect(await register(), isTrue);
        platform.foreground.add(_dataMessage);
        await _until(() => ack.calls == 1);
        await manager.unregisterForCurrentSession();
        ack.gate!.complete();
        await _flush();
        expect(platform.shown, isEmpty);
        expect(server.receipts, isEmpty);
      },
    );

    test(
      'data_ack_v1 rejected notification permission still acknowledges arrival',
      () async {
        await manager.dispose();
        final ack = _PublicAck();
        platform.permissionGate = Completer<bool>()..complete(false);
        manager = AndroidBookingPushManager(
          platform: platform,
          storage: storage,
          acknowledger: ack,
        );
        expect(await register(), isFalse);
        platform.foreground.add(_dataMessage);
        await _until(() => ack.calls == 1);
        await _flush();
        expect(platform.shown, isEmpty);
        expect(server.receipts, isEmpty);
      },
    );

    test('data_ack_v1 rejects OS-rendered notification payloads', () async {
      await manager.dispose();
      final ack = _PublicAck();
      manager = AndroidBookingPushManager(
        platform: platform,
        storage: storage,
        acknowledger: ack,
      );
      expect(await register(), isTrue);
      platform.foreground.add(
        RemoteMessage(
          data: _dataMessage.data,
          notification: const RemoteNotification(
            title: 'Forbidden sender text',
          ),
        ),
      );
      await _flush();
      expect(ack.calls, 0);
      expect(platform.shown, isEmpty);
    });

    test(
      'foreground cancellation uses independent fetch and cancelled presentation',
      () async {
        await manager.dispose();
        final ack = _PublicAck();
        manager = AndroidBookingPushManager(
          platform: platform,
          storage: storage,
          acknowledger: ack,
        );
        expect(await register(), isTrue);
        platform.foreground.add(
          RemoteMessage(
            data: {..._dataMessage.data, 'kind': 'booking_cancelled'},
          ),
        );
        await _until(() => platform.shown.isNotEmpty);
        expect(ack.calls, 1);
        expect(platform.titles, ['تم إلغاء الحجز']);
        expect(platform.bodies.single, contains('9:15 صباحًا'));
        expect(server.receipts, isEmpty);
      },
    );

    test('logout invalidates registration awaiting initialization', () async {
      platform.initializeGate = Completer<void>();
      final registration = register();
      await _until(() => platform.initializing);

      await manager.unregisterForCurrentSession();
      platform.initializeGate!.complete();

      expect(await registration, isFalse);
      expect(server.installations, isEmpty);
      expect(platform.permissionRequests, 0);
      platform.tap(_eventId);
      expect(opened, isEmpty);
    });

    test('logout invalidates registration awaiting permission', () async {
      platform.permissionGate = Completer<bool>();
      final registration = register();
      await _until(() => platform.permissionRequests == 1);

      await manager.unregisterForCurrentSession();
      platform.permissionGate!.complete(true);

      expect(await registration, isFalse);
      expect(platform.tokenRequests, 0);
      expect(server.installations, isEmpty);
    });

    test('logout invalidates registration awaiting secure storage', () async {
      storage.readGate = Completer<String?>();
      final registration = register();
      await _until(() => storage.reads == 1);

      final logout = manager.unregisterForCurrentSession();
      storage.readGate!.complete('installation');

      expect(await registration, isFalse);
      await logout;
      expect(server.installations, isEmpty);
    });

    test(
      'logout clears taps immediately and removes in-flight registration',
      () async {
        final registrationGate = Completer<void>();
        server.registerGate = registrationGate;
        final registration = register();
        await _until(() => server.registrationStarted);

        final logout = manager.unregisterForCurrentSession();
        platform.tap(_eventId);
        platform.opened.add(_message);
        platform.foreground.add(_message);
        expect(opened, isEmpty);

        registrationGate.complete();
        expect(await registration, isFalse);
        await logout;
        expect(server.installations, isEmpty);
        expect(platform.shown, isEmpty);
      },
    );

    test(
      'account switch cannot finish an old token request into new session',
      () async {
        platform.tokenGate = Completer<String?>();
        final oldRegistration = register();
        await _until(() => platform.tokenRequests == 1);
        final oldTokenGate = platform.tokenGate!;
        platform.tokenGate = null;

        expect(await register('clinic-b'), isTrue);
        oldTokenGate.complete('stale-token');
        expect(await oldRegistration, isFalse);
        expect(server.installations, {'installation': 'clinic-b:token'});

        platform.opened.add(_message);
        expect(opened, [_eventId]);
        expect(platform.foreground.hasListener, isTrue);
      },
    );

    test(
      'account switch orders server writes after old registration',
      () async {
        server.registerGate = Completer<void>();
        final first = register();
        await _until(() => server.registrationStarted);
        final second = register('clinic-b');

        server.registerGate!.complete();
        expect(await first, isFalse);
        expect(await second, isTrue);
        expect(server.installations, {'installation': 'clinic-b:token'});
      },
    );

    test(
      'logout with missing installation still clears callbacks and streams',
      () async {
        platform.token = null;
        storage.value = null;
        expect(await register(), isFalse);

        await manager.unregisterForCurrentSession();
        platform.tap(_eventId);
        platform.opened.add(_message);
        platform.foreground.add(_message);
        platform.tokens.add('late-token');
        await _flush();

        expect(opened, isEmpty);
        expect(platform.shown, isEmpty);
        expect(server.installations, isEmpty);
        expect(platform.tokens.hasListener, isFalse);
        expect(platform.foreground.hasListener, isFalse);
        expect(platform.opened.hasListener, isFalse);
      },
    );

    test(
      'only the current clinic session displays each foreground event once',
      () async {
        expect(await register(), isTrue);
        platform.foreground.add(_message);
        platform.foreground.add(_message);
        await _flush();
        expect(platform.shown, [_eventId]);

        await manager.unregisterForCurrentSession();
        platform.foreground.add(
          const RemoteMessage(data: {'event_id': _otherEventId}),
        );
        await _flush();
        expect(platform.shown, [_eventId]);
      },
    );

    test(
      'owner resend alerts again while retries of one delivery are deduplicated',
      () async {
        expect(await register(), isTrue);
        const first = RemoteMessage(
          data: {'event_id': _eventId, 'delivery_id': _eventId},
        );
        const resent = RemoteMessage(
          data: {'event_id': _eventId, 'delivery_id': _otherEventId},
        );
        platform.foreground.add(first);
        platform.foreground.add(first);
        await _until(() => platform.shown.length == 1);
        platform.foreground.add(resent);
        platform.foreground.add(resent);
        await _until(() => platform.shown.length == 2);
        expect(platform.shown, [_eventId, _eventId]);
      },
    );

    test(
      'foreground push acknowledges the exact delivery attempt once',
      () async {
        expect(await register(), isTrue);
        const message = RemoteMessage(
          data: {'event_id': _eventId, 'delivery_id': _otherEventId},
        );
        platform.foreground.add(message);
        platform.foreground.add(message);
        await _until(() => platform.shown.length == 1);
        expect(server.receipts, [
          (eventId: _eventId, deliveryId: _otherEventId),
        ]);
      },
    );

    test('foreground local notification uses event kind and status', () async {
      expect(await register(), isTrue);
      platform.foreground.add(_message);
      await _until(() => platform.shown.length == 1);
      expect(platform.titles, ['موعد متابعة']);
      expect(platform.bodies, ['الحالة: ملغى']);
    });

    test(
      'receipt RPC never delays displaying a foreground notification',
      () async {
        expect(await register(), isTrue);
        server.receiptGate = Completer<bool>();
        platform.foreground.add(
          const RemoteMessage(
            data: {'event_id': _eventId, 'delivery_id': _otherEventId},
          ),
        );
        await _flush();
        expect(server.receipts, hasLength(1));
        expect(platform.shown, [_eventId]);
        server.receiptGate!.complete(true);
        await _flush();
      },
    );

    test(
      'an early receipt retries the exact delivery after sender completion',
      () {
        fakeAsync((clock) {
          registerInFakeTime(clock);
          server.receiptResults.addAll([false, true]);
          const message = RemoteMessage(
            data: {'event_id': _eventId, 'delivery_id': _otherEventId},
          );
          platform.foreground.add(message);
          platform.foreground.add(message);
          clock.flushMicrotasks();
          expect(server.receipts, hasLength(1));
          expect(platform.shown, [_eventId]);

          clock.elapse(const Duration(seconds: 1));
          clock.flushMicrotasks();
          expect(server.receipts, [
            (eventId: _eventId, deliveryId: _otherEventId),
            (eventId: _eventId, deliveryId: _otherEventId),
          ]);
          platform.foreground.add(message);
          clock.elapse(const Duration(minutes: 1));
          clock.flushMicrotasks();
          expect(server.receipts, hasLength(2));
          expect(platform.shown, [_eventId]);
        });
      },
    );

    test(
      'receipt retries survive a temporary network failure and stay bounded',
      () {
        fakeAsync((clock) {
          registerInFakeTime(clock);
          server.receiptError = StateError('network unavailable');
          platform.foreground.add(
            const RemoteMessage(
              data: {'event_id': _eventId, 'delivery_id': _otherEventId},
            ),
          );
          clock.flushMicrotasks();
          expect(platform.shown, [_eventId]);
          clock.elapse(const Duration(minutes: 1));
          clock.flushMicrotasks();
          expect(server.receipts, hasLength(4));
          expect(clock.nonPeriodicTimerCount, 0);
        });
      },
    );

    test('logout cancels scheduled receipt retries', () {
      fakeAsync((clock) {
        registerInFakeTime(clock);
        server.receiptResults.add(false);
        platform.foreground.add(
          const RemoteMessage(
            data: {'event_id': _eventId, 'delivery_id': _otherEventId},
          ),
        );
        clock.flushMicrotasks();
        expect(clock.nonPeriodicTimerCount, 1);
        unawaited(manager.unregisterForCurrentSession());
        clock.flushMicrotasks();
        clock.elapse(const Duration(minutes: 1));
        expect(server.receipts, hasLength(1));
        expect(clock.nonPeriodicTimerCount, 0);
      });
    });

    test('disposal cancels scheduled receipt retries', () {
      fakeAsync((clock) {
        registerInFakeTime(clock);
        server.receiptResults.add(false);
        platform.foreground.add(
          const RemoteMessage(
            data: {'event_id': _eventId, 'delivery_id': _otherEventId},
          ),
        );
        clock.flushMicrotasks();
        unawaited(manager.dispose());
        clock.flushMicrotasks();
        clock.elapse(const Duration(minutes: 1));
        expect(server.receipts, hasLength(1));
        expect(clock.nonPeriodicTimerCount, 0);
      });
    });

    test(
      'an old in-flight receipt cannot schedule work for a new account',
      () async {
        expect(await register(), isTrue);
        final oldReceipt = Completer<bool>();
        server.receiptGate = oldReceipt;
        platform.foreground.add(
          const RemoteMessage(
            data: {'event_id': _eventId, 'delivery_id': _otherEventId},
          ),
        );
        await _until(() => server.receipts.isNotEmpty);
        expect(await register('clinic-b'), isTrue);
        server.receiptGate = null;
        oldReceipt.complete(false);
        await _flush();
        expect(server.receipts, hasLength(1));
        expect(platform.shown, [_eventId]);
      },
    );

    test(
      'legacy or invalid delivery ids cannot acknowledge a later resend',
      () async {
        expect(await register(), isTrue);
        platform.foreground.add(_message);
        platform.foreground.add(
          const RemoteMessage(
            data: {'event_id': _otherEventId, 'delivery_id': 'invalid'},
          ),
        );
        await _until(() => platform.shown.length == 2);
        expect(server.receipts, isEmpty);
      },
    );

    test('notification finishing after logout is cancelled', () async {
      expect(await register(), isTrue);
      platform.showGate = Completer<void>();
      platform.foreground.add(_message);
      await _until(() => platform.showStarted);

      await manager.unregisterForCurrentSession();
      platform.showGate!.complete();
      await _until(() => platform.cancelled.isNotEmpty);
      expect(platform.cancelled, [_eventId]);
      expect(platform.visible, isEmpty);
    });

    test(
      'late old show cannot cancel a replacement session notification',
      () async {
        expect(await register(), isTrue);
        final oldShow = Completer<void>();
        platform.showGate = oldShow;
        platform.foreground.add(_message);
        await _until(() => platform.showStarted);

        platform.showGate = null;
        expect(await register('clinic-b'), isTrue);
        platform.foreground.add(_message);
        await _until(() => platform.shown.length == 1);
        oldShow.complete();
        await _until(() => platform.cancelled.isNotEmpty);

        expect(platform.visible.values, [_eventId]);
        expect(platform.shown, [_eventId, _eventId]);
      },
    );

    test(
      'native local and FCM cold-start taps route to the active session',
      () async {
        platform.initialLocalPayload = '{"event_id":"$_eventId"}';
        platform.initialRemoteMessage = const RemoteMessage(
          data: {'event_id': _otherEventId},
        );
        expect(await register(), isTrue);
        await _until(() => opened.length == 2);
        expect(opened, containsAll([_eventId, _otherEventId]));

        expect(await register('clinic-b'), isTrue);
        await _flush();
        expect(opened, hasLength(2));
      },
    );

    test(
      'cold-start response cannot cross logout and account switch',
      () async {
        platform.initialLocalGate = Completer<String?>();
        expect(await register(), isTrue);
        await manager.unregisterForCurrentSession();
        expect(await register('clinic-b'), isTrue);

        platform.initialLocalGate!.complete('{"event_id":"$_eventId"}');
        await _flush();
        expect(opened, isEmpty);
      },
    );

    test(
      'same-user lease renewal retains a pending native launch tap',
      () async {
        platform.initialLocalGate = Completer<String?>();
        expect(await register(), isTrue);
        expect(await register(), isTrue);

        platform.initialLocalGate!.complete('{"event_id":"$_eventId"}');
        await _until(() => opened.isNotEmpty);
        expect(opened, [_eventId]);
      },
    );

    test('new token supersedes an older pending token lookup', () async {
      platform.tokenGate = Completer<String?>();
      final registration = register();
      await _until(() => platform.tokenRequests == 1);
      platform.tokens.add('new-token');
      await _until(() => server.installations.isNotEmpty);

      platform.tokenGate!.complete('old-token');
      expect(await registration, isTrue);
      expect(server.installations, {'installation': 'clinic-a:new-token'});
    });

    test(
      'disposal invalidates in-flight work and cannot recreate listeners',
      () async {
        platform.initializeGate = Completer<void>();
        final registration = register();
        await _until(() => platform.initializing);
        await manager.dispose();
        platform.initializeGate!.complete();

        expect(await registration, isFalse);
        expect(await register(), isFalse);
        platform.tap(_eventId);
        expect(opened, isEmpty);
        expect(platform.foreground.hasListener, isFalse);
        expect(platform.opened.hasListener, isFalse);
        expect(platform.tokens.hasListener, isFalse);
      },
    );

    test(
      'plugin, stream, storage and RPC failures never escape session cleanup',
      () async {
        platform.initializeError = StateError('missing native plugin');
        expect(await register(), isFalse);
        await manager.unregisterForCurrentSession();
        platform.initializeError = null;
        expect(await register(), isTrue);

        platform.showError = StateError('notification failure');
        platform.foreground.add(_message);
        platform.foreground.addError(StateError('foreground stream failure'));
        platform.opened.addError(StateError('opened stream failure'));
        platform.tokens.addError(StateError('token stream failure'));
        await _flush();
        platform.showError = null;
        platform.foreground.add(_message);
        await _until(() => platform.shown.isNotEmpty);
        expect(platform.shown, [_eventId]);

        server.unregisterError = StateError('network unavailable');
        await manager.unregisterForCurrentSession();
        platform.tap(_eventId);
        expect(opened, isEmpty);

        storage.readError = StateError('keystore unavailable');
        // Use another manager so its installation identity is not cached.
        final another = AndroidBookingPushManager(
          platform: platform,
          storage: storage,
        );
        expect(
          await another.registerForClinicAccount(
            userId: 'clinic-c',
            transport: _PushTransport(server, 'clinic-c'),
            onOpened: opened.add,
          ),
          isFalse,
        );
        await another.unregisterForCurrentSession();
        await another.dispose();
      },
    );
  });
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await _flush();
  }
  expect(
    condition(),
    isTrue,
    reason: 'Expected async boundary was not reached',
  );
}

class _FakePushPlatform implements AndroidBookingPushPlatform {
  final foreground = StreamController<RemoteMessage>.broadcast(sync: true);
  final opened = StreamController<RemoteMessage>.broadcast(sync: true);
  final tokens = StreamController<String>.broadcast(sync: true);
  final shown = <String>[];
  final cancelled = <String>[];
  final visible = <int, String>{};
  final titles = <String>[];
  final bodies = <String>[];
  Completer<void>? initializeGate;
  Completer<bool>? permissionGate;
  Completer<String?>? tokenGate;
  Completer<String?>? initialLocalGate;
  Completer<void>? showGate;
  Object? initializeError;
  Object? showError;
  String? token = 'token';
  String? initialLocalPayload;
  RemoteMessage? initialRemoteMessage;
  void Function(String?)? onLocalOpened;
  var initializing = false;
  var showStarted = false;
  var permissionRequests = 0;
  var tokenRequests = 0;

  @override
  bool get isSupported => true;
  @override
  Stream<RemoteMessage> get foregroundMessages => foreground.stream;
  @override
  Stream<RemoteMessage> get openedMessages => opened.stream;
  @override
  Stream<String> get tokenChanges => tokens.stream;

  @override
  Future<void> initialize(void Function(String?) onOpened) async {
    initializing = true;
    onLocalOpened = onOpened;
    if (initializeError case final error?) throw error;
    await initializeGate?.future;
  }

  @override
  Future<bool> requestPermission() async {
    permissionRequests++;
    return permissionGate == null ? true : await permissionGate!.future;
  }

  @override
  Future<String?> getToken() async {
    tokenRequests++;
    return tokenGate == null ? token : await tokenGate!.future;
  }

  @override
  Future<RemoteMessage?> getInitialMessage() async => initialRemoteMessage;
  @override
  Future<String?> getInitialLocalPayload() async => initialLocalGate == null
      ? initialLocalPayload
      : await initialLocalGate!.future;

  @override
  Future<void> showForeground(
    String eventId,
    int notificationId, {
    required String title,
    required String body,
  }) async {
    showStarted = true;
    titles.add(title);
    bodies.add(body);
    if (showError case final error?) throw error;
    await showGate?.future;
    shown.add(eventId);
    visible[notificationId] = eventId;
  }

  @override
  Future<void> cancelNotification(int notificationId) async {
    final eventId = visible.remove(notificationId);
    if (eventId != null) cancelled.add(eventId);
  }

  void tap(String eventId) => onLocalOpened?.call('{"event_id":"$eventId"}');

  Future<void> close() async {
    await foreground.close();
    await opened.close();
    await tokens.close();
  }
}

class _MemoryStorage extends FlutterSecureStorage {
  String? value = 'installation';
  Completer<String?>? readGate;
  Object? readError;
  var reads = 0;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    reads++;
    if (readError case final error?) throw error;
    return readGate == null ? value : await readGate!.future;
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    this.value = value;
  }
}

class _PushServer {
  final installations = <String, String>{};
  final receipts = <({String eventId, String? deliveryId})>[];
  Completer<void>? registerGate;
  Completer<bool>? receiptGate;
  final receiptResults = <bool>[];
  Object? receiptError;
  Object? unregisterError;
  var registrationStarted = false;
}

class _PushTransport extends SupabaseBookingAlertsTransport {
  _PushTransport(this.server, this.userId)
    : super(baseUrl: '', anonKey: '', accessToken: () async => userId);

  final _PushServer server;
  final String userId;

  @override
  Future<void> registerInstallation(
    String installationId,
    String token, {
    String platform = 'android',
  }) async {
    server.registrationStarted = true;
    await server.registerGate?.future;
    server.installations[installationId] = '$userId:$token';
  }

  @override
  Future<void> unregisterInstallation(String installationId) async {
    if (server.unregisterError case final error?) throw error;
    server.installations.remove(installationId);
  }

  @override
  Future<bool> markReceived(String eventId, {String? deliveryId}) async {
    server.receipts.add((eventId: eventId, deliveryId: deliveryId));
    if (server.receiptError case final error?) throw error;
    if (server.receiptGate case final gate?) return gate.future;
    if (server.receiptResults.isNotEmpty) {
      return server.receiptResults.removeAt(0);
    }
    return true;
  }

  @override
  Future<Set<String>> markReceivedMany(List<String> eventIds) async =>
      eventIds.toSet();
}

const _dataMessage = RemoteMessage(
  data: {
    'type': 'booking_alert',
    'kind': 'booking_added',
    'event_id': _eventId,
    'delivery_id': _otherEventId,
    'ack_secret': 'opaque-fixture-value',
    'entity': 'appointments',
    'booking_kind': 'review',
  },
);

class _PublicAck implements BookingPushAcknowledger {
  var calls = 0;
  Completer<void>? gate;
  @override
  Future<BookingPushDetails?> acknowledge(BookingPushEnvelope envelope) async {
    calls++;
    await gate?.future;
    return BookingPushDetails(
      eventId: envelope.eventId,
      entity: envelope.entity,
      kind: envelope.kind,
      patientName: 'Fixture private name',
      treatment: 'Fixture treatment',
      date: '2026-12-31',
      time: '09:15',
    );
  }
}
