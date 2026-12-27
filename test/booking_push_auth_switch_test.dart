import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/push/android_booking_push.dart';
import 'package:dental_clinic_flutter/features/auth/auth_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _TracingAuthService extends LocalAuthService {
  _TracingAuthService(super.db, this.order);

  final List<String> order;
  bool failLogin = false;

  @override
  Future<AuthUser> login(
    String email,
    String password, {
    bool remember = true,
  }) {
    order.add('login');
    if (failLogin) throw StateError('login failed');
    return super.login(email, password, remember: remember);
  }
}

class _PushManager extends AndroidBookingPushManager {
  _PushManager(this.order);

  final List<String> order;
  String? registeredUser = 'clinic-a';
  Completer<void>? waiting;

  @override
  bool get isSupported => true;

  @override
  Future<void> unregisterForCurrentSession() async {
    order.add('unregister');
    registeredUser = null;
    await waiting?.future;
  }

  @override
  Future<bool> registerForClinicAccount({
    required String userId,
    required SupabaseBookingAlertsTransport transport,
    required void Function(String eventId) onOpened,
  }) async {
    registeredUser = userId;
    return true;
  }
}

void main() {
  late Directory directory;
  late LocalDb db;

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('push_auth_switch_');
    db = LocalDb.open('${directory.path}${Platform.pathSeparator}clinic.db');
  });

  tearDown(() {
    db.close();
    directory.deleteSync(recursive: true);
  });

  Future<({ProviderContainer container, _TracingAuthService auth})> makeApp(
    List<String> order,
  ) async {
    final auth = _TracingAuthService(db, order);
    await auth.register('a@example.test', 'secret12');
    await auth.register('b@example.test', 'secret12');
    await auth.login('a@example.test', 'secret12');
    order.clear();
    final container = ProviderContainer(
      overrides: [
        dbDirProvider.overrideWithValue(directory.path),
        localDbProvider.overrideWithValue(db),
        authServiceProvider.overrideWithValue(auth),
        androidBookingPushManagerProvider.overrideWithValue(
          _PushManager(order),
        ),
      ],
    );
    return (container: container, auth: auth);
  }

  test('a local change during push cleanup blocks the final wipe', () async {
    final app = await makeApp([]);
    final c = app.container;
    addTearDown(c.dispose);
    final manager = c.read(androidBookingPushManagerProvider) as _PushManager;
    manager.waiting = Completer<void>();
    final auth = c.read(authProvider.notifier);
    final exit = auth.logoutAndWipe();
    expect(manager.registeredUser, isNull);
    db.execute("INSERT INTO appointments(id,clinic,data,_dirty) "
        "VALUES('late-booking','A','{}',1)");
    manager.waiting!.complete();
    expect((await exit).dirty, 1);
    expect(c.read(authProvider), isA<SignedIn>());
    expect(c.read(bookingPushAuthRevisionProvider), 1);
    expect(db.queryFirst("SELECT _dirty FROM appointments "
        "WHERE id='late-booking'")?['_dirty'], 1);
  });

  test(
    'direct account switch removes old push registration before login',
    () async {
      final order = <String>[];
      final app = await makeApp(order);
      addTearDown(app.container.dispose);
      final manager =
          app.container.read(androidBookingPushManagerProvider) as _PushManager;

      expect(
        (app.container.read(authProvider) as SignedIn).user.uid,
        'local:a@example.test',
      );
      expect(manager.registeredUser, 'clinic-a');
      await app.container
          .read(authProvider.notifier)
          .login('b@example.test', 'secret12', true);

      expect(order.take(2), ['unregister', 'login']);
      expect(manager.registeredUser, isNull);
      expect(
        (app.container.read(authProvider) as SignedIn).user.uid,
        'local:b@example.test',
      );
      expect(app.container.read(bookingPushAuthRevisionProvider), 1);
    },
  );

  test(
    'failed account change requests push registration for current account',
    () async {
      final order = <String>[];
      final app = await makeApp(order);
      addTearDown(app.container.dispose);
      final manager =
          app.container.read(androidBookingPushManagerProvider) as _PushManager;
      app.auth.failLogin = true;

      await expectLater(
        app.container
            .read(authProvider.notifier)
            .login('b@example.test', 'secret12', true),
        throwsA(isA<StateError>()),
      );

      expect(order.take(2), ['unregister', 'login']);
      expect(manager.registeredUser, isNull);
      expect(
        (app.container.read(authProvider) as SignedIn).user.uid,
        'local:a@example.test',
      );
      expect(app.container.read(bookingPushAuthRevisionProvider), 1);
    },
  );
}
