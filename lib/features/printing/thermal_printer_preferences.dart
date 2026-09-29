/// تفضيل الطابعة الحرارية محليٌّ على الجهاز، لا يُزامَن بين حسابات العيادات.
library;

import 'dart:convert' show jsonDecode, jsonEncode;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_blue_plus/flutter_blue_plus.dart' as fbp;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/db/local_db.dart' show LocalDb;
import '../../data/sync/db_sync.dart' show getMetaValue, setMetaValue;

const _printerPrefsPrefix = 'printer.thermal.local.v1.';

typedef ThermalPrinterPermissionRequest = Future<bool> Function();

/// Android's first Bluetooth-adapter query requests BLUETOOTH_CONNECT at runtime
/// through flutter_blue_plus; Android labels the system prompt "Nearby devices".
/// Other platforms do not use this Android runtime permission.
final thermalPrinterPermissionRequestProvider =
    Provider<ThermalPrinterPermissionRequest>((ref) {
      return () async {
        if (defaultTargetPlatform != TargetPlatform.android) return true;
        try {
          await fbp.FlutterBluePlus.adapterName;
          return true;
        } on PlatformException {
          return false;
        } catch (_) {
          return false;
        }
      };
    });

class ThermalPrinterPreferences {
  const ThermalPrinterPreferences({this.enabled = false, this.device});

  final bool enabled;
  final Map<String, Object?>? device;
}

String _printerPrefsKey(LocalDb db) =>
    '$_printerPrefsPrefix${db.getOwnerUid() ?? 'local'}';

ThermalPrinterPreferences readThermalPrinterPreferences(LocalDb db) {
  final raw = getMetaValue(db, _printerPrefsKey(db));
  if (raw is! String || raw.isEmpty) return const ThermalPrinterPreferences();
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return const ThermalPrinterPreferences();
    final device = decoded['device'];
    return ThermalPrinterPreferences(
      enabled: decoded['enabled'] == true && device is Map,
      device: device is Map ? Map<String, Object?>.from(device) : null,
    );
  } catch (_) {
    return const ThermalPrinterPreferences();
  }
}

void saveThermalPrinterPreferences(
  LocalDb db, {
  required bool enabled,
  Map<String, Object?>? device,
}) {
  final uid = db.getOwnerUid() ?? '';
  setMetaValue(
    db,
    _printerPrefsKey(db),
    jsonEncode({
      'enabled': enabled && device != null,
      if (enabled && device != null) 'device': device,
    }),
    uid,
  );
}
