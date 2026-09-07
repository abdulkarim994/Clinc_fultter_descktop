/// ============================================================================
///  م386 — تنفيذُ النقلِ على BLE: الطبقةُ **الرقيقةُ غيرُ المُختبَرة**
/// ============================================================================
///
///  ⚠️ **إقرارٌ صريحٌ أوّلاً**: كلُّ ما في هذا الملفِّ **لم يُجرَّب على عتاد**
///  — لا بلوتوثَ في بيئة التطوير. والمتحقَّقُ منه هنا **صحّةُ الأنواع** فقط
///  (يمسكها `flutter analyze`)، لا السلوك.
///
///  ولذلك أُخرِج منه **كلُّ** ما يمكن اختبارُه:
///   • ترميزُ البايتات       ← `thermal_protocol.dart`   (28 اختباراً)
///   • ترتيبُ الإرسالِ والتقرير ← `thermal_transport.dart` (14 اختباراً)
///   • اختيارُ خاصيّةِ الكتابة  ← `ble_uuids.dart`         (18 اختباراً)
///
///  فما بقي هنا **أرقُّ ما يمكن**: بحثٌ · اتصالٌ · كتابةُ قطعة. وهذا مقصودٌ:
///  الكودُ غيرُ القابلِ للاختبار يجب أن يكون أصغرَ ما يُستطاع، لأنّ كلَّ سطرٍ
///  فيه دَينٌ يُسدَّد على جهاز المالك لا في الحاوية.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import 'ble_uuids.dart' as u;
import 'thermal_transport.dart';

/// نقلٌ حقيقيٌّ على BLE.
class BleThermalTransport implements ThermalTransport {
  BleThermalTransport({FlutterReactiveBle? ble})
      : _ble = ble ?? FlutterReactiveBle();

  final FlutterReactiveBle _ble;

  /// 🔴 المنصّاتُ المدعومةُ **يقرؤها من الحزمة لا من الرجاء**: الحزمةُ تُعلن
  /// أندرويد وiOS فقط، فنداءُ البحث على ويندوز يرمي `MissingPluginException`.
  /// وفحصُ المنصّةِ **قبل** النداء يجعل الزرَّ يشرح بدل أن ينفجر — وقاعدةُ
  /// المشروع تمنع «زرّاً يُضغط فلا يحدث شيء».
  @override
  bool get isSupported =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  @override
  Future<List<ThermalDevice>> scan({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    if (!isSupported) return const [];
    final found = <String, ThermalDevice>{};
    late StreamSubscription<DiscoveredDevice> sub;
    final done = Completer<void>();

    sub = _ble
        .scanForDevices(withServices: const [], scanMode: ScanMode.lowLatency)
        .listen(
      (d) {
        final name = d.name.trim();
        // 🔴 الأجهزةُ بلا اسمٍ تُهمَل: الاسمُ هو **المصدرُ الوحيدُ** لكشف
        //  عائلةِ البروتوكول، وجهازٌ بلا اسمٍ لا يمكن أن يُعرَض على المستخدم
        //  ليختار (سيرى صفّاً فارغاً). والقائمةُ ستمتلئ بعشرات الأجهزة
        //  المجهولةِ في محيط العيادة فيصعب العثورُ على الطابعة.
        if (name.isEmpty) return;
        // آخرُ قراءةٍ للإشارة تُحدّث الترتيبَ (الأقربُ أوّلاً).
        found[d.id] = ThermalDevice(id: d.id, name: name, rssi: d.rssi);
      },
      onError: (_) {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );

    await Future.any([
      done.future,
      Future<void>.delayed(timeout),
    ]);
    await sub.cancel();

    final list = found.values.toList()
      ..sort((a, b) => (b.rssi ?? -999).compareTo(a.rssi ?? -999));
    return list;
  }

  @override
  Future<ThermalLink> connect(
    String deviceId, {
    Duration timeout = const Duration(seconds: 12),
  }) async {
    final ready = Completer<void>();
    late StreamSubscription<ConnectionStateUpdate> conn;

    conn = _ble
        .connectToDevice(id: deviceId, connectionTimeout: timeout)
        .listen(
      (s) {
        if (s.connectionState == DeviceConnectionState.connected &&
            !ready.isCompleted) {
          ready.complete();
        }
        if (s.connectionState == DeviceConnectionState.disconnected &&
            !ready.isCompleted) {
          ready.completeError(StateError('disconnected'));
        }
      },
      onError: (Object e) {
        if (!ready.isCompleted) ready.completeError(e);
      },
    );

    try {
      await ready.future.timeout(timeout);
    } catch (e) {
      await conn.cancel();
      rethrow;
    }

    // اكتشافُ الخدماتِ ثمّ **اختيارُ الهدفِ بالمنطق المُختبَر**.
    final List<Service> services;
    try {
      services = await _ble.getDiscoveredServices(deviceId);
    } catch (e) {
      await conn.cancel();
      rethrow;
    }

    final described = [
      for (final s in services)
        u.BleService(
          s.id.toString(),
          [
            for (final c in s.characteristics)
              u.BleCharacteristic(
                c.id.toString(),
                writable: c.isWritableWithResponse ||
                    c.isWritableWithoutResponse,
              ),
          ],
        ),
    ];

    final target = u.pickWriteTarget(described);
    if (target == null) {
      await conn.cancel();
      // 🔴 رسالةٌ تقول **ما الجهازُ** لا «فشلت الطباعة»: المستخدمُ قد اختار
      //  سمّاعةً أو ساعةً من القائمة.
      throw StateError('no-writable-characteristic');
    }

    // هل الخاصيّةُ تقبل الكتابةَ بلا استجابة؟ ⇒ أسرعُ بكثيرٍ لصورةٍ من
    // مئاتِ القطع. وإلا فبالاستجابة (أبطأُ وأوثق).
    var withoutResponse = false;
    for (final s in services) {
      if (s.id.toString() != target.serviceUuid) continue;
      for (final c in s.characteristics) {
        if (c.id.toString() == target.characteristicUuid) {
          withoutResponse = c.isWritableWithoutResponse;
        }
      }
    }

    return _BleLink(
      ble: _ble,
      conn: conn,
      qc: QualifiedCharacteristic(
        serviceId: Uuid.parse(target.serviceUuid),
        characteristicId: Uuid.parse(target.characteristicUuid),
        deviceId: deviceId,
      ),
      withoutResponse: withoutResponse,
    );
  }
}

class _BleLink implements ThermalLink {
  _BleLink({
    required this.ble,
    required this.conn,
    required this.qc,
    required this.withoutResponse,
  });

  final FlutterReactiveBle ble;
  final StreamSubscription<ConnectionStateUpdate> conn;
  final QualifiedCharacteristic qc;
  final bool withoutResponse;

  @override
  Future<void> write(Uint8List chunk) async {
    // 🔴 **لا `catch` هنا**: فشلُ كتابةِ قطعةٍ يجب أن يصعد إلى `printRaster`
    //  فيُعلَن `partial` مع عددِ ما أُرسل. و`catch` صامتٌ هنا يُحوّل مطبوعاً
    //  ناقصاً إلى «نجاحٍ» — وهو أخطرُ عطبٍ في هذا البند كلِّه.
    if (withoutResponse) {
      await ble.writeCharacteristicWithoutResponse(qc, value: chunk);
    } else {
      await ble.writeCharacteristicWithResponse(qc, value: chunk);
    }
  }

  @override
  Future<void> close() => conn.cancel();
}
