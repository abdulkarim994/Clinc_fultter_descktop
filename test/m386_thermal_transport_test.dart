/// ============================================================================
///  اختبارات م386 — منظِّمُ الطباعة: **الصدقُ في التقرير**
/// ============================================================================
///
///  ⚠️ **حدٌّ صادقٌ أوّلاً**: البلوتوثُ نفسُه لا يُختبر هنا — لا عتادَ ولا
///  مكدَّس. المُختبَرُ هو **منطقُ الإرسال** بنقلٍ مزيَّفٍ يسجّل ما وصله:
///  ترتيبُ القطعِ · إغلاقُ الاتصال · وأخطرُ ما في البند: **ألّا يُعلَن
///  مطبوعٌ ناقصٌ نجاحاً**.
///
///  ولماذا هذا هو الأخطر: BLE يكتب قطعاً صغيرةً متتالية. فلو انقطع الاتصالُ
///  في القطعةِ العاشرةِ من ثلاثين وقيل «تمّت الطباعة»، بقيت في يد المالك
///  **بطاقةٌ نصفُ رمزٍ** — يقرؤها الماسحُ خطأً أو لا يقرؤها، ويكتشف ذلك بعد
///  أشهرٍ يومَ يحتاجها. وذاك أسوأُ من فشلٍ صريحٍ يُعاد بعده فوراً.
library;

import 'dart:typed_data';

import 'package:dental_clinic_flutter/features/patients/file_code_label.dart';
import 'package:dental_clinic_flutter/features/printing/thermal_protocol.dart';
import 'package:dental_clinic_flutter/features/printing/thermal_transport.dart';
import 'package:flutter_test/flutter_test.dart';

/// نقلٌ مزيَّفٌ يسجّل كلَّ ما وصله — ويقدر أن يفشل عند قطعةٍ بعينها.
class _FakeTransport implements ThermalTransport {
  _FakeTransport({
    this.supported = true,
    this.failConnect = false,
    this.failAtChunk,
  });

  final bool supported;
  final bool failConnect;

  /// يرمي عند كتابةِ القطعةِ ذاتِ هذا الفهرس (صفريّ).
  final int? failAtChunk;

  final List<Uint8List> written = [];
  int connects = 0;
  int closes = 0;

  @override
  bool get isSupported => supported;

  @override
  Future<List<ThermalDevice>> scan({Duration timeout = const Duration(seconds: 5)}) async =>
      const [ThermalDevice(id: 'x', name: 'GB02')];

  // م426 — العضو الجديد في العقد: المزيّف يعيد قائمة فارغة (لا مقترنة).
  @override
  Future<List<ThermalDevice>> bondedDevices() async => const [];

  @override
  Future<ThermalLink> connect(String deviceId,
      {Duration timeout = const Duration(seconds: 12)}) async {
    connects++;
    if (failConnect) throw StateError('no connect');
    return _FakeLink(this);
  }
}

class _FakeLink implements ThermalLink {
  _FakeLink(this.t);
  final _FakeTransport t;

  @override
  Future<void> write(Uint8List chunk) async {
    if (t.failAtChunk != null && t.written.length == t.failAtChunk) {
      throw StateError('link lost');
    }
    t.written.add(Uint8List.fromList(chunk));
  }

  @override
  Future<void> close() async => t.closes++;
}

ThermalRaster smallRaster() => renderFileCodeThermal('102AB');

const dev = ThermalDevice(id: 'x', name: 'GB02', rssi: -50);
const devUnknown = ThermalDevice(id: 'y', name: 'HC-05');
const devEsc = ThermalDevice(id: 'z', name: 'ZJ-58');

void main() {
  // ══════════════════════════════════════════════════════════════════════
  group('م386/ز — المسارُ الناجحُ: كلُّ بايتٍ يصل بالترتيب', () {
    test('🔴 القطعُ تصل **كلُّها وبالترتيب** ومطابقةً للترميز', () {
      final t = _FakeTransport();
      final raster = smallRaster();

      return printRaster(
        transport: t,
        device: dev,
        raster: raster,
        betweenChunks: Duration.zero,
      ).then((r) {
        expect(r.ok, isTrue);
        expect(r.outcome, PrintOutcome.sent);
        expect(r.chunksSent, r.chunksTotal);

        // إعادةُ تركيبِ ما وصل ومقارنتُه بالترميز المتوقَّع.
        final joined = <int>[for (final c in t.written) ...c];
        expect(joined, encodeCatBle(raster),
            reason: '🔴 وصلت بايتاتٌ مختلفةٌ أو مبدَّلةُ الترتيب');
      });
    });

    test('والاتصالُ يُفتح مرّةً ويُغلق مرّةً', () async {
      final t = _FakeTransport();
      await printRaster(
          transport: t,
          device: dev,
          raster: smallRaster(),
          betweenChunks: Duration.zero);
      expect(t.connects, 1);
      expect(t.closes, 1, reason: '🔴 اتصالٌ معلَّقٌ يحجز الطابعةَ حتى تُطفأ');
    });

    test('عائلةُ ESC/POS تُرمَّز بأوامرها لا بأوامرِ «القطّة»', () async {
      final t = _FakeTransport();
      final raster = smallRaster();
      await printRaster(
          transport: t,
          device: devEsc,
          raster: raster,
          betweenChunks: Duration.zero);
      final joined = <int>[for (final c in t.written) ...c];
      expect(joined, encodeEscPos(raster));
      expect(joined.sublist(0, 2), [0x1B, 0x40], reason: 'لا تصفيرَ ESC/POS');
    });

    test('واختيارُ المستخدمِ الصريحُ يسبق الكشفَ الآليّ', () async {
      // هو يرى العلبةَ ونحن نرى اسماً فقط — فرأيُه أولى.
      final t = _FakeTransport();
      final raster = smallRaster();
      await printRaster(
        transport: t,
        device: devUnknown, // مجهولٌ آلياً
        raster: raster,
        overrideFamily: PrinterFamily.escPos,
        betweenChunks: Duration.zero,
      );
      final joined = <int>[for (final c in t.written) ...c];
      expect(joined, encodeEscPos(raster));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ح — 🔴 لا يُعلَن مطبوعٌ ناقصٌ نجاحاً', () {
    test('🔴 انقطاعٌ في المنتصفِ ⇒ partial لا sent، مع عددِ ما أُرسل', () {
      // **هذا أهمُّ اختبارٍ في البند.**
      final t = _FakeTransport(failAtChunk: 5);

      return printRaster(
        transport: t,
        device: dev,
        raster: smallRaster(),
        betweenChunks: Duration.zero,
      ).then((r) {
        expect(r.outcome, PrintOutcome.partial,
            reason: '🔴 أُعلن نجاحٌ لمطبوعٍ ناقص');
        expect(r.ok, isFalse);
        expect(r.chunksSent, 5);
        expect(r.chunksTotal, greaterThan(5));
      });
    });

    test('🔴 والرسالةُ تُحذّر صريحاً من استعمال اللاصقة الناقصة', () {
      final m = printReportMessage(const PrintReport(PrintOutcome.partial,
          chunksSent: 5, chunksTotal: 30, deviceName: 'GB02'));
      expect(m, contains('ناقصة'));
      expect(m, contains('فلا تستخدمها'),
          reason: '🔴 بلا نهيٍ صريحٍ تُلصق بطاقةٌ لا تُقرأ يومَ الحاجة');
      expect(m, contains('5'));
      expect(m, contains('30'), reason: 'العددُ يُخبر كم فُقد');
    });

    test('والاتصالُ يُغلق حتى عند الانقطاع', () async {
      final t = _FakeTransport(failAtChunk: 2);
      await printRaster(
          transport: t,
          device: dev,
          raster: smallRaster(),
          betweenChunks: Duration.zero);
      expect(t.closes, 1, reason: '🔴 لم يُغلق الاتصالُ في مسار الفشل');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ط — الامتناعُ عن التخمين، والمخرجُ في كلِّ فشل', () {
    test('🔴 عائلةٌ مجهولةٌ ⇒ **صفرُ بايتٍ يُرسل** وصفرُ اتصال', () {
      // إرسالُ بايتاتِ عائلةٍ إلى أخرى قد يُخرج رولَ ورقٍ أسودَ كاملاً أو
      // يُعلّق الطابعةَ. فالامتناعُ أرخصُ من التخمين.
      final t = _FakeTransport();

      return printRaster(
        transport: t,
        device: devUnknown,
        raster: smallRaster(),
        betweenChunks: Duration.zero,
      ).then((r) {
        expect(r.outcome, PrintOutcome.unknownFamily);
        expect(t.written, isEmpty, reason: '🔴 أُرسلت بايتاتٌ على الشكّ');
        expect(t.connects, 0, reason: 'فُتح اتصالٌ بلا داعٍ');
      });
    });

    test('نقلٌ غيرُ مدعومٍ ⇒ unsupported بلا اتصال', () async {
      final t = _FakeTransport(supported: false);
      final r = await printRaster(
          transport: t, device: dev, raster: smallRaster());
      expect(r.outcome, PrintOutcome.unsupported);
      expect(t.connects, 0);
    });

    test('فشلُ الاتصالِ ⇒ connectFailed ولا كتابة', () async {
      final t = _FakeTransport(failConnect: true);
      final r = await printRaster(
          transport: t,
          device: dev,
          raster: smallRaster(),
          betweenChunks: Duration.zero);
      expect(r.outcome, PrintOutcome.connectFailed);
      expect(t.written, isEmpty);
    });

    test('🔴 وكلُّ رسالةِ فشلٍ تذكر بديلاً يعمل مع أيِّ طابعة', () {
      // البدائلُ (المشاركةُ · طباعةُ النظام) تعمل دائماً ⇒ ذكرُها يمنع
      // الطريقَ المسدود.
      for (final o in const [
        PrintOutcome.unsupported,
        PrintOutcome.unknownFamily,
        PrintOutcome.connectFailed,
        PrintOutcome.partial,
      ]) {
        final m = printReportMessage(PrintReport(o, deviceName: 'X'));
        expect(m.contains('مشاركة') || m.contains('المشاركة'), isTrue,
            reason: '🔴 الحالة $o بلا بديلٍ ⇒ طريقٌ مسدود');
      }
    });

    test('ولا حالةَ تعيد رسالةً فارغة', () {
      for (final o in PrintOutcome.values) {
        expect(
            printReportMessage(PrintReport(o, deviceName: 'X')).trim(),
            isNotEmpty,
            reason: 'الحالة $o بلا رسالة');
      }
    });

    test('والنجاحُ يطلب تأكيدَ خروجِ الورق (لا يجزم بما لا نراه)', () {
      final m = printReportMessage(
          const PrintReport(PrintOutcome.sent, deviceName: 'GB02'));
      expect(m, contains('تأكّد'),
          reason: 'الإرسالُ ليس دليلَ طباعةٍ — الطابعةُ قد تكون بلا ورق');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ي — كشفُ العائلةِ على الجهاز المُعلَن', () {
    test('الجهازُ يستنتج عائلتَه من اسمِه المُعلَن', () {
      expect(dev.family, PrinterFamily.catBle);
      expect(devEsc.family, PrinterFamily.escPos);
      expect(devUnknown.family, PrinterFamily.unknown);
    });
  });
}
