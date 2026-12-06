import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  late ProviderContainer container;
  late SyncEngine engine;
  var containerDisposed = false;

  setUp(() {
    containerDisposed = false;
    tmp = Directory.systemTemp.createTempSync('sync_activity_');
    container = ProviderContainer(overrides: [
      dbDirProvider.overrideWithValue(tmp.path),
    ]);
    engine = container.read(syncEngineProvider);
  });

  tearDown(() async {
    if (!containerDisposed) {
      await engine.stopEngine();
      container.dispose();
    }
    tmp.deleteSync(recursive: true);
  });

  void emit(String phase, {int? rows, int? merged}) {
    final status = EngineStatus(
      online: true,
      pending: 0,
      quarantined: 0,
      phase: phase,
      syncedTotal: rows,
      merged: merged,
    );
    for (final listener in engine.statusListeners.toList()) {
      listener(status);
    }
  }

  for (final phase in ['complete', 'error', 'revoked', 'stopped']) {
    test('$phase hides progress without losing the completed row count', () {
      container.read(syncActivityProvider.notifier).state =
          (rows: 5000, active: true, merged: 500);
      emit(phase, rows: 5500, merged: 500);
      expect(container.read(syncActivityProvider).active, isFalse);
      expect(container.read(syncActivityProvider).rows, 5500);
      expect(container.read(syncActivityProvider).merged, 500);
    });
  }

  test('stopping the engine clears an outstanding progress label', () async {
    container.read(syncActivityProvider.notifier).state =
        (rows: 5000, active: true, merged: 500);
    await engine.stopEngine();
    expect(container.read(syncActivityProvider).active, isFalse);
    expect(container.read(syncActivityProvider).rows, 5000);
  });

  test('provider disposal stops silently without reading disposed providers', () {
    var statuses = 0;
    engine.statusListeners.add((_) => statuses++);
    container.dispose();
    containerDisposed = true;
    expect(statuses, 0);
  });

  test('a retry shows work again and preserves its previous row count', () {
    container.read(syncActivityProvider.notifier).state =
        (rows: 5000, active: true, merged: 500);
    emit('error');
    expect(container.read(syncActivityProvider).active, isFalse);
    emit('start');
    expect(container.read(syncActivityProvider),
        (rows: 5000, active: true, merged: 500));
    emit('bootstrap', rows: 5600);
    expect(container.read(syncActivityProvider).active, isTrue);
    expect(container.read(syncActivityProvider).rows, 5600);
  });
}
