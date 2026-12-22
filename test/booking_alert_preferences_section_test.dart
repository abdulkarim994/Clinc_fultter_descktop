import 'dart:async';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/booking_alerts_transport.dart';
import 'package:dental_clinic_flutter/features/settings/booking_alert_preferences_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeBookingAlertsRepository implements BookingAlertsRepository {
  _FakeBookingAlertsRepository({required this.enabled});

  bool enabled;
  Completer<bool>? loadCompleter;
  Object? loadError;
  Object? saveError;
  final updates = <bool>[];

  @override
  Stream<void> clinicInboxChanges() => const Stream<void>.empty();

  @override
  Future<bool> getAutoSendEnabled() {
    final error = loadError;
    if (error != null) return Future<bool>.error(error);
    return loadCompleter?.future ?? Future<bool>.value(enabled);
  }

  @override
  Future<void> setAutoSendEnabled(bool value) async {
    updates.add(value);
    final error = saveError;
    if (error != null) throw error;
    enabled = value;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _harness(_FakeBookingAlertsRepository repository) => ProviderScope(
  overrides: [bookingAlertsRepositoryProvider.overrideWithValue(repository)],
  child: const MaterialApp(
    home: Scaffold(body: BookingAlertPreferencesSection()),
  ),
);

void main() {
  testWidgets('shows loading until the owner preference has loaded', (
    tester,
  ) async {
    final repository = _FakeBookingAlertsRepository(enabled: false)
      ..loadCompleter = Completer<bool>();
    await tester.pumpWidget(_harness(repository));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      find.byKey(const Key('booking-alert-auto-send-switch')),
      findsNothing,
    );

    repository.loadCompleter!.complete(true);
    await tester.pump();

    final toggle = tester.widget<Switch>(
      find.byKey(const Key('booking-alert-auto-send-switch')),
    );
    expect(toggle.value, isTrue);
    expect(repository.updates, isEmpty);
  });

  testWidgets('persists an automatic-send toggle after save succeeds', (
    tester,
  ) async {
    final repository = _FakeBookingAlertsRepository(enabled: false);
    await tester.pumpWidget(_harness(repository));
    await tester.pump();

    await tester.tap(find.byKey(const Key('booking-alert-auto-send-switch')));
    await tester.pump();
    await tester.pump();

    final toggle = tester.widget<Switch>(
      find.byKey(const Key('booking-alert-auto-send-switch')),
    );
    expect(repository.updates, [true]);
    expect(repository.enabled, isTrue);
    expect(toggle.value, isTrue);
    expect(find.text('تعذّر حفظ الإعداد. لم يتغير وضع التنبيه.'), findsNothing);
  });

  testWidgets('keeps the previous setting and reports an error if save fails', (
    tester,
  ) async {
    final repository = _FakeBookingAlertsRepository(enabled: true)
      ..saveError = StateError('offline');
    await tester.pumpWidget(_harness(repository));
    await tester.pump();

    await tester.tap(find.byKey(const Key('booking-alert-auto-send-switch')));
    await tester.pump();
    await tester.pump();

    final toggle = tester.widget<Switch>(
      find.byKey(const Key('booking-alert-auto-send-switch')),
    );
    expect(repository.updates, [false]);
    expect(repository.enabled, isTrue);
    expect(toggle.value, isTrue);
    expect(
      find.text('تعذّر حفظ الإعداد. لم يتغير وضع التنبيه.'),
      findsOneWidget,
    );
  });
}
