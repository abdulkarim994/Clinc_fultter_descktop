/// ============================================================================
///  اختبارات م386 — ورقةُ اختيارِ الطابعة: مسلكُ التجربةِ بلا بلوتوث
/// ============================================================================
///
///  ⚠️ البلوتوثُ نفسُه لا يُختبر — لكنّ **مسلكَ التجربةَ كلَّه يُختبر** عبر
///  منفذِ `thermalTransportFactory`: القائمةُ · الرسائلُ · الحراسةُ ·
///  والمخارجُ. وهو ما تسكن فيه أعطابُ الاستعمال فعلاً.
///
///  والمحروسُ الأهمُّ: **أنّ الطباعةَ المباشرةَ تُضاف ولا تحلّ محلَّ شيء**،
///  وأنّ كلَّ فشلٍ يُخرج المستخدمَ إلى بديلٍ يعمل مع أيِّ طابعة.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/features/patients/file_code_label.dart';
import 'package:dental_clinic_flutter/features/printing/printer_picker.dart';
import 'package:dental_clinic_flutter/features/printing/thermal_protocol.dart';
import 'package:dental_clinic_flutter/features/printing/thermal_transport.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

class _Fake implements ThermalTransport {
  _Fake({
    this.supported = true,
    this.devices = const [],
    this.scanThrows = false,
    this.writeFailsAt,
  });

  final bool supported;
  final List<ThermalDevice> devices;
  final bool scanThrows;
  final int? writeFailsAt;

  final List<Uint8List> written = [];
  int connects = 0;

  @override
  bool get isSupported => supported;

  @override
  Future<List<ThermalDevice>> scan({Duration timeout = const Duration(seconds: 5)}) async {
    if (scanThrows) throw StateError('bt off');
    return devices;
  }

  // م426 — العضو الجديد في العقد: المزيّف يعيد قائمة فارغة (لا مقترنة).
  @override
  Future<List<ThermalDevice>> bondedDevices() async => const [];

  @override
  Future<ThermalLink> connect(String deviceId,
      {Duration timeout = const Duration(seconds: 12)}) async {
    connects++;
    return _Link(this);
  }
}

class _Link implements ThermalLink {
  _Link(this.t);
  final _Fake t;
  @override
  Future<void> write(Uint8List chunk) async {
    if (t.writeFailsAt != null && t.written.length == t.writeFailsAt) {
      throw StateError('lost');
    }
    t.written.add(chunk);
  }

  @override
  Future<void> close() async {}
}

Future<void> openSheet(WidgetTester tester, ThermalTransport fake) async {
  thermalTransportFactory = () => fake;
  // 🔴 تصفيرُ المهلةِ بين القطع: لاصقةٌ كاملةٌ مئاتُ قطعٍ × 8 مث = ثوانٍ
  //  من انتظارٍ حقيقيٍّ لا يتجاوزها `pumpAndSettle` ⇒ تُقاس القطعُ ناقصةً
  //  فيسقط اختبارٌ صحيح (وهو ما وقع لي حرفياً عند أوّل تشغيل).
  thermalChunkGap = Duration.zero;
  final raster = renderFileCodeThermal('102AB');
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (ctx) => Scaffold(
        body: Center(
          child: ElevatedButton(
            child: const Text('open'),
            onPressed: () => showDirectPrintSheet(ctx, raster),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

const catDev = ThermalDevice(id: 'd1', name: 'GB02', rssi: -40);
const escDev = ThermalDevice(id: 'd2', name: 'ZJ-58', rssi: -60);
const unkDev = ThermalDevice(id: 'd3', name: 'HC-05', rssi: -70);

void main() {
  tearDown(() {
    // إعادةُ المنفذَين لحالتهما — وإلا تسرّب المزيَّفُ إلى اختبارٍ آخر.
    thermalTransportFactory = () => throw StateError('unset');
    thermalChunkGap = const Duration(milliseconds: 8);
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/س — الحراسةُ قبل أيِّ شيء: منصّةٌ غيرُ مدعومة', () {
    testWidgets('🔴 نقلٌ غيرُ مدعومٍ ⇒ رسالةٌ تسمّي البديلَ ولا ورقةَ اختيار',
        (tester) async {
      // على الكمبيوتر لا بلوتوثَ منخفضَ الطاقةِ عبر هذه الحزمة. والمطلوبُ
      // **شرحٌ وبديلٌ** لا زرٌّ يُضغط فلا يحدث شيء.
      await openSheet(tester, _Fake(supported: false));

      expect(find.byKey(const Key('print-msg')), findsOneWidget);
      final txt = tester
          .widgetList<Text>(find.descendant(
              of: find.byKey(const Key('print-msg')), matching: find.byType(Text)))
          .map((t) => t.data ?? '')
          .join();
      // 🔴 **تصحيحُ ادّعاءٍ (م387)**: كان هذا الفحصُ يثبّت نصَّ «متاحةٌ على
      //  الهاتف فقط» — وكان صحيحاً وقتَ كُتب (السببُ الوحيدُ للمنعِ كان
      //  «أنت على المكتب»). ثمّ نُزعت حزمةُ البلوتوث في م386/ب فصار المنعُ
      //  دائماً، **فصار النصُّ يكذب**: أرسل المالكُ صورةً وهو على الهاتف
      //  والرسالةُ تقول له استعملها على الهاتف.
      //  ⇒ فالاختبارُ كان **يحرس الكذبة**. والشرطُ الجوهريُّ باقٍ ومُشدَّد:
      //  رسالةٌ تقول السببَ الحقيقيَّ وتسمّي بديلَين يعملان دائماً.
      expect(txt, isNot(contains('الهاتف فقط')),
          reason: '🔴 عادت الرسالةُ الكاذبة');
      expect(txt, contains('معلَّقة'), reason: 'لا يُقال السببُ الحقيقيّ');
      expect(txt, contains('مشاركة'), reason: '🔴 بلا بديلٍ مسمّى');
      expect(txt, contains('طباعة النظام'), reason: '🔴 بلا بديلٍ مسمّى');
      expect(find.byKey(const Key('print-rescan')), findsNothing,
          reason: 'فُتحت ورقةُ اختيارٍ على منصّةٍ لا تدعم');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ع — القائمةُ والطباعةُ الناجحة', () {
    testWidgets('الأجهزةُ تُعرض، والنقرُ يطبع البايتاتَ الصحيحة',
        (tester) async {
      final f = _Fake(devices: const [catDev, escDev]);
      await openSheet(tester, f);

      expect(find.byKey(const Key('printer-d1')), findsOneWidget);
      expect(find.byKey(const Key('printer-d2')), findsOneWidget);

      await tester.tap(find.byKey(const Key('printer-d1')));
      await tester.pumpAndSettle();

      expect(f.connects, 1);
      final joined = <int>[for (final c in f.written) ...c];
      expect(joined, encodeCatBle(renderFileCodeThermal('102AB')),
          reason: '🔴 أُرسلت بايتاتُ عائلةٍ أخرى');
    });

    testWidgets('و ESC/POS تُطبع بأوامرها', (tester) async {
      final f = _Fake(devices: const [escDev]);
      await openSheet(tester, f);
      await tester.tap(find.byKey(const Key('printer-d2')));
      await tester.pumpAndSettle();
      expect(f.written.first.sublist(0, 2), [0x1B, 0x40]);
    });

    testWidgets('🔴 والنوعُ يُعرض **قبل** الطباعة لا بعدها', (tester) async {
      // فالمالكُ يعرف أنّ الجهازَ مجهولٌ فيتوقّع سؤالَ التحديد، ولا يُفاجأ.
      await openSheet(tester, _Fake(devices: const [unkDev]));
      expect(find.textContaining('لم أتعرّف على نوع الطابعة'), findsOneWidget);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ف — 🔴 المجهولُ: مخرجُ التوافقِ لا طريقٌ مسدود', () {
    testWidgets('🔴 جهازٌ مجهولٌ ⇒ يُسأل عن النوعِ ولا يُرسل شيءٌ تلقائياً',
        (tester) async {
      final f = _Fake(devices: const [unkDev]);
      await openSheet(tester, f);

      await tester.tap(find.byKey(const Key('printer-d3')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('pick-family')), findsOneWidget,
          reason: '🔴 لم يُسأل ⇒ إمّا تخمينٌ أو طريقٌ مسدود');
      expect(f.written, isEmpty, reason: '🔴 أُرسلت بايتاتٌ على الشكّ');
    });

    testWidgets('🔴 واختيارُ النوعِ يدوياً **يطبع فعلاً** (وعدٌ يُنفَّذ)',
        (tester) async {
      // وهذا ما يجعل «متوافقٌ مع أنواعٍ كثيرة» صحيحاً: موديلٌ جديدٌ باسمٍ
      // غريبٍ يبقى قابلاً للاستعمال.
      final f = _Fake(devices: const [unkDev]);
      await openSheet(tester, f);

      await tester.tap(find.byKey(const Key('printer-d3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pick-escpos')));
      await tester.pumpAndSettle();

      expect(f.written, isNotEmpty, reason: '🔴 اختيارٌ يدويٌّ لا يطبع');
      expect(f.written.first.sublist(0, 2), [0x1B, 0x40],
          reason: 'لم تُستعمل أوامرُ النوعِ المختار');
    });

    testWidgets('وإلغاءُ سؤالِ النوعِ لا يطبع ولا ينفجر', (tester) async {
      final f = _Fake(devices: const [unkDev]);
      await openSheet(tester, f);
      await tester.tap(find.byKey(const Key('printer-d3')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إلغاء'));
      await tester.pumpAndSettle();
      expect(f.written, isEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ص — الفشلُ يشرح، ويُبقي البابَ مفتوحاً', () {
    testWidgets('🔴 فشلُ البحثِ ⇒ يسمّي البلوتوثَ والإذنَ والبديل',
        (tester) async {
      await openSheet(tester, _Fake(scanThrows: true));

      final t = tester
          .widget<Text>(find.byKey(const Key('print-scan-error')))
          .data!;
      expect(t, contains('البلوتوث'));
      expect(t, contains('الأجهزة القريبة'), reason: 'لا ذكرَ للإذن');
      expect(t, contains('مشاركة'), reason: '🔴 بلا بديلٍ ⇒ طريقٌ مسدود');
      // والبابُ يبقى مفتوحاً لإعادة البحث.
      expect(find.byKey(const Key('print-rescan')), findsOneWidget);
    });

    testWidgets('لا طابعاتٍ قريبةً ⇒ رسالةٌ بمخرجَين', (tester) async {
      await openSheet(tester, _Fake(devices: const []));
      final t = tester.widget<Text>(find.byKey(const Key('print-none'))).data!;
      expect(t, contains('أعد البحث'));
      expect(t, contains('مشاركة'));
      expect(t, contains('طباعة النظام'));
    });

    testWidgets('🔴 انقطاعٌ في منتصفِ الإرسالِ ⇒ تحذيرٌ من اللاصقة الناقصة',
        (tester) async {
      final f = _Fake(devices: const [catDev], writeFailsAt: 4);
      await openSheet(tester, f);

      await tester.tap(find.byKey(const Key('printer-d1')));
      await tester.pumpAndSettle();

      final txt = tester
          .widgetList<Text>(find.descendant(
              of: find.byKey(const Key('print-msg')), matching: find.byType(Text)))
          .map((t) => t.data ?? '')
          .join();
      expect(txt, contains('ناقصة'));
      expect(txt, contains('فلا تستخدمها'),
          reason: '🔴 بلا نهيٍ صريحٍ تُلصق بطاقةٌ لا تُقرأ يومَ الحاجة');
      // والورقةُ تبقى مفتوحةً ليُعيد المحاولة.
      expect(find.byKey(const Key('print-rescan')), findsOneWidget,
          reason: '🔴 أُغلقت الورقةُ على فشلٍ ⇒ يبدأ من جديد');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ق — حارسُ مصدرٍ: مربوطٌ، والبدائلُ **لم تُزَح**', () {
    test('🔴 بطاقةُ اللاصقةِ تفتح الطباعةَ المباشرة', () {
      final src = liveCode('lib/features/patients/file_code_card_sheet.dart');
      expect(src, contains("Key('fc-direct')"),
          reason: '🔴 لا زرَّ طباعةٍ مباشرةٍ ⇒ الطبقةُ كلُّها لا يبلغها المستخدم');
      expect(src, contains('showDirectPrintSheet'));
    });

    test('🔴 والبدائلُ الثلاثةُ القديمةُ **باقيةٌ كلُّها**', () {
      // قاعدةُ هذا البند: الطباعةُ المباشرةُ **تُضاف ولا تحلّ محلَّ شيء**.
      // فالمشاركةُ وطباعةُ النظام تعملان مع أيِّ طابعةٍ دائماً، وإزاحتُهما
      // لأجل مسارٍ لم يُجرَّب على عتادٍ **خسارةٌ صافية**.
      final src = liveCode('lib/features/patients/file_code_card_sheet.dart');
      for (final k in const ['fc-save', 'fc-share', 'fc-print']) {
        expect(src, contains("Key('$k')"),
            reason: '🔴 أُزيح البديلُ $k — وهو يعمل دائماً');
      }
    });

    test('🔴 والصورةُ الحراريّةُ الخامّةُ هي المُرسَلةُ لا png العرض', () {
      // `label.png` مقاسُ عرضٍ لا مقاسُ رأسٍ حراريّ. وإرسالُها يُخرج
      // مطبوعاً مشوَّهَ الأبعاد.
      final src = liveCode('lib/features/patients/file_code_card_sheet.dart');
      expect(src, contains('renderFileCodeThermal'),
          reason: 'لم تُبنَ الصورةُ الحراريّةُ بمقاس الرأس');
      expect(src, contains('widget.thermal'));
    });

    test('والنقلُ يُنشأ من مصنعٍ قابلٍ للاستبدال (وإلا لما اختُبر شيء)', () {
      final src = liveCode('lib/features/printing/printer_picker.dart');
      expect(src, contains('thermalTransportFactory'));
    });
  });
}
