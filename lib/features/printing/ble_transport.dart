/// ============================================================================
///  م425 — نقلُ BLE الفعليّ: تنفيذٌ حقيقيٌّ بحزمة flutter_blue_plus
/// ============================================================================
///
///  ## ما الذي تغيّر عن م386 (المعلَّق)
///
///  م386 نُزعت حزمتُه (`flutter_reactive_ble`) لأنّ وحدتَها الأندرويديةَ
///  توقّفت عند SDK 33 بينما يشترط المشروعُ 34+ ⇒ أسقطت بناءَ APK. والقاعدةُ
///  المستخلَصةُ محفورة: **حزمةٌ فيها كودٌ أصليٌّ لا تُقبل حتى يُبنى APK بها
///  فعلاً** — ولهذا يُبنى الآن APK حقيقيٌّ بهذه الحزمة قبل أيِّ إعلان.
///
///  `flutter_blue_plus` (2.3.12) متوافقةٌ مع SDK 34+ ومدعومةٌ بنشاط، وهي
///  استمرارُ FlutterBlue. **تنفّذ العقدَ نفسَه** [ThermalTransport] فلا يُلمس
///  أيُّ منطقٍ آخر: الترميزُ في `thermal_protocol.dart`، الترتيبُ والتقريرُ
///  في `thermal_transport.dart`، واختيارُ خاصيّةِ الكتابةِ في `ble_uuids.dart`
///  — وكلُّها مُختبَرةٌ سلفاً (60 اختباراً).
///
///  ## ⚠️ الترخيص
///
///  flutter_blue_plus مجّانيٌّ للاستعمالِ غيرِ الربحيّ. الاستعمالُ التجاريّ
///  يحتاج رخصةً — قرارُ المالك (2026-09-17): تُشترى بعد المرحلةِ التجريبية.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart' as fbp;

import 'ble_uuids.dart';
import 'thermal_transport.dart';

/// حجمُ قطعةِ BLE — يبقى هنا لأنّ [ThermalTransport] يحتاجه، ومنطقُ التقسيم
/// مُختبَرٌ سلفاً في `thermal_protocol.dart`.
typedef BleChunk = Uint8List;

/// نقلُ BLE الفعليّ عبر flutter_blue_plus.
class BleThermalTransport implements ThermalTransport {
  const BleThermalTransport();

  /// متاحٌ على منصّات BLE؛ يُفحص فعلياً على الجهاز في scan(). لا نعيد
  /// `false` مطلقاً (ذلك كان تعليق م386) ولا `true` أعمى — بل نترك الفحصَ
  /// الحقيقيَّ للجهاز (ويندوز قد يفقد BLE فتُعاد قائمةٌ فارغة بلا انفجار).
  @override
  bool get isSupported => true;

  @override
  Future<List<ThermalDevice>> scan({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    // هل الجهاز يدعم BLE أصلاً؟
    if (await fbp.FlutterBluePlus.isSupported == false) return const [];

    // انتظر حالةَ البلوتوث، واطلب تشغيله على أندرويد إن كان مطفأً.
    final state = await fbp.FlutterBluePlus.adapterState
        .where((s) => s != fbp.BluetoothAdapterState.unknown)
        .first
        .timeout(const Duration(seconds: 3),
            onTimeout: () => fbp.BluetoothAdapterState.off);
    if (state != fbp.BluetoothAdapterState.on) {
      try {
        await fbp.FlutterBluePlus.turnOn();
      } catch (_) {
        return const []; // رُفض الإذن أو تعذّر التشغيل — قائمةٌ فارغة.
      }
    }

    final found = <String, ThermalDevice>{};
    final sub = fbp.FlutterBluePlus.onScanResults.listen((results) {
      for (final r in results) {
        final name = r.advertisementData.advName.isNotEmpty
            ? r.advertisementData.advName
            : r.device.platformName;
        if (name.isEmpty) continue;
        final id = r.device.remoteId.str;
        final prev = found[id];
        if (prev == null || (r.rssi > (prev.rssi ?? -1000))) {
          found[id] = ThermalDevice(id: id, name: name, rssi: r.rssi);
        }
      }
    });
    try {
      await fbp.FlutterBluePlus.startScan(timeout: timeout);
      await fbp.FlutterBluePlus.isScanning.where((v) => v == false).first;
    } finally {
      await sub.cancel();
    }
    final list = found.values.toList()
      ..sort((a, b) => (b.rssi ?? -1000).compareTo(a.rssi ?? -1000));
    return list;
  }

  /// م426 — الأجهزة المقترنة فقط (بلوتوث كلاسيكي المقترن + BLE المتصل).
  /// تميّزها الإعدادات لاختيار الطابعة فلا تُعرض سماعاتٌ وأجهزةُ جوار.
  @override
  Future<List<ThermalDevice>> bondedDevices() async {
    if (await fbp.FlutterBluePlus.isSupported == false) return const [];
    try {
      final bonded = await fbp.FlutterBluePlus.bondedDevices;
      return [
        for (final d in bonded)
          if (d.platformName.isNotEmpty)
            ThermalDevice(id: d.remoteId.str, name: d.platformName),
      ];
    } catch (_) {
      return const []; // رُفض الإذن أو تعذّر — قائمةٌ فارغة.
    }
  }

  @override
  Future<ThermalLink> connect(
    String deviceId, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final device = fbp.BluetoothDevice.fromId(deviceId);
    // م425 — الترخيص: غير ربحي الآن (قرار المالك)؛ تُبدَّل بالرخصة التجارية
    // بعد المرحلة التجريبية (انظر توثيق الملف أعلاه).
    await device.connect(
      license: fbp.License.nonprofit,
      timeout: timeout,
      autoConnect: false,
    );
    try {
      final services = await device.discoverServices();
      // نحوّل خدمات الحزمة إلى وصفنا النقيّ، ثم نختار بمنطقنا المُختبَر.
      final described = [
        for (final s in services)
          BleService(
            s.serviceUuid.toString(),
            [
              for (final c in s.characteristics)
                BleCharacteristic(
                  c.characteristicUuid.toString(),
                  writable:
                      c.properties.write || c.properties.writeWithoutResponse,
                ),
            ],
          ),
      ];
      final target = pickWriteTarget(described);
      if (target == null) {
        await device.disconnect();
        throw StateError(
            'الجهاز لا يبدو طابعة — لا خاصية كتابة صالحة (جرّب طابعة أخرى)');
      }
      fbp.BluetoothCharacteristic? writeChar;
      for (final s in services) {
        if (normalizeUuid(s.serviceUuid.toString()) !=
            normalizeUuid(target.serviceUuid)) {
          continue;
        }
        for (final c in s.characteristics) {
          if (normalizeUuid(c.characteristicUuid.toString()) ==
              normalizeUuid(target.characteristicUuid)) {
            writeChar = c;
            break;
          }
        }
      }
      if (writeChar == null) {
        await device.disconnect();
        throw StateError('تعذّر فتح قناة الكتابة على الطابعة');
      }
      return _BleLink(device, writeChar);
    } catch (_) {
      await device.disconnect();
      rethrow;
    }
  }
}

/// اتصالٌ مفتوحٌ بطابعة — يكتب القطع ويقطع الاتصال في `finally`.
class _BleLink implements ThermalLink {
  _BleLink(this._device, this._char);

  final fbp.BluetoothDevice _device;
  final fbp.BluetoothCharacteristic _char;

  @override
  Future<void> write(Uint8List chunk) {
    // 🔴 لا صمتَ: أيُّ فشلِ كتابةٍ يرمي — فالمنظِّم يُعلن فشلاً صريحاً ولا
    // يدّعي نجاحاً بلاصقةٍ نصفِ مطبوعة (القاعدةُ الأخطر في thermal_transport).
    return _char.write(chunk, withoutResponse: false);
  }

  @override
  Future<void> close() => _device.disconnect();
}
