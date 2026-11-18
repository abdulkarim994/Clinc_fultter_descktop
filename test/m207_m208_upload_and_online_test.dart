/// م207 + م208 — مدخلُ رفعٍ واحدٌ صريح، وحالةُ اتصالٍ صادقة.
///
/// ## م207 — أزرارُ رفع الأشعة
///
///  بلاغ المالك: زرٌّ متقطعٌ «إرفاق صور أشعة» مكرَّرٌ مع الزر العائم · وعلى
///  الكمبيوتر يجب أن يفتح مستعرضَ الملفات فوراً · وعلى الهاتف «من الملفات»
///  يجب أن يفتح مديرَ الملفات الحقيقي.
///
///  **المقيس:** الزرَّان يناديان `_upload` نفسَها حرفياً — مدخلان لعملٍ واحد
///  في شاشةٍ واحدة. وحوارُ المصدر على الكمبيوتر يسأل سؤالاً بجوابٍ واحد:
///  خيارُه الآخر «من المعرض» هو `image_picker` ولا وجودَ له على ويندوز. وعلى
///  أندرويد كانت اللواحقُ تُترجَم أنواعاً MIME وتُحقن في `EXTRA_MIME_TYPES`،
///  فيهبط منتقي SAF على جِذر **الصور** بدل مستعرض الملفات — منتقي صورٍ ثانٍ.
///
/// ## م208 — «متصل الآن»
///
///  بلاغ المالك: تُعرض والجهازُ منقطع، ولا شيء يُظهر أن التطبيق يحاول، وزرُّ
///  المزامنة يرفض الدورةَ وإن عاد الاتصال.
///
///  **الجذرُ المقيس (علّةٌ حقيقيةٌ لا مجرّد تفاؤلٍ في القيمة البدئية):**
///  `_emit` يصمت إذا لم تتغيّر القيمة، والحالةُ الداخلية تبدأ `false`. فجهازٌ
///  يقلع **منقطعاً** لا يُصدر شيئاً أبداً، والواجهةُ تبدأ متفائلةً بـ«متصل»
///  فتبقى كاذبةً إلى أن يتصل الجهازُ فعلاً — أي أن أسوأَ حالةٍ كانت الحالةَ
///  الوحيدةَ التي لا يُبلَّغ عنها.
library;

import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart' show NetPhase;
import 'package:dental_clinic_flutter/data/net/network_status.dart';
import 'package:dental_clinic_flutter/features/shell/net_chip.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_section.dart'
    show isAcceptedXrayName, kXrayExtensions;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('م207/١ — مدخلُ الرفع واحد: الزرُّ المتقطع حُذف', () {
    test('لا أثرَ للزر ولا لرسّام حدّه المتقطع', () {
      final src = File('lib/features/xrays/xray_section.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      expect(src.contains("Key('xray-upload')"), isFalse,
          reason: 'مدخلان لعملٍ واحد في شاشةٍ واحدة');
      expect(src.contains('إرفاق صور أشعة'), isFalse);
      // ورسّامُ الحد المتقطع لم يبقَ له مستخدم — فلا يُترك ميتاً.
      expect(src.contains('_DashedRRectPainter'), isFalse);
    });

    test('شارةُ «جاري التحميل» باقية — إشارةُ تقدّمٍ لا مدخلُ أمر', () {
      final src = File('lib/features/xrays/xray_section.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      expect(src.contains('جاري التحميل...'), isTrue);
    });

    test('الزرُّ العائم هو المدخلُ الباقي، وكاميرا الهاتف معه', () {
      final src = File('lib/features/patients/patient_profile_screen.dart')
          .readAsStringSync();
      expect(src.contains("Key('pp-fab-upload')"), isTrue);
      // «تصوير مباشر» يبقى للهاتف وحده كما كان — لا تغييرَ هنا.
      expect(src.contains("Key('pp-fab-camera')"), isTrue);
      expect(src.contains('if (!isDesktopUi(context))'), isTrue);
    });
  });

  group('م207/٢ — الكمبيوتر يفتح المستعرضَ فوراً، والهاتفُ يُخيَّر', () {
    test('لا حوارَ مصدرٍ على الكمبيوتر: منتقي الملفات مباشرةً', () {
      final src = File('lib/features/xrays/xray_section.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      expect(
        src.contains(
            'if (isDesktopUi(context)) {\n      return Future.value(ref.read(xrayFilePickProvider));'),
        isTrue,
        reason: 'نقرةٌ زائدة قبل كل رفع، وجوابُ السؤال واحد',
      );
      // ولا استيرادَ ميتاً لحوار الكمبيوتر بعد إسقاطه.
      expect(src.contains('desktop_dialogs.dart'), isFalse);
    });

    test('الهاتف يحفظ الخيارين: المعرضُ والملفات', () {
      final src = File('lib/features/xrays/xray_section.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      expect(src.contains("Key('xr-src-gallery')"), isTrue);
      expect(src.contains("Key('xr-src-files')"), isTrue);
      expect(src.contains('showModalBottomSheet<XrayPick>'), isTrue);
    });
  });

  group('م207/٣ — «من الملفات» يفتح مديرَ الملفات لا منتقيَ صورٍ ثانياً', () {
    test('أندرويد بلا قيد نوعٍ (فالمستعرضُ يظهر)، والكمبيوتر بقيده', () {
      final src = File('lib/features/xrays/xray_section.dart')
          .readAsStringSync()
          .replaceAll('\r\n', '\n');
      expect(
        src.contains(
            'acceptedTypeGroups: onAndroid ? const <XTypeGroup>[] : const [group]'),
        isTrue,
        reason: 'EXTRA_MIME_TYPES يهبط بمنتقي SAF على جِذر الصور',
      );
    });

    test('والترشيحُ صار عندنا: لا يتسرّب غيرُ الصور', () {
      for (final ok in [
        'a.jpg', 'B.JPEG', 'scan.png', 'x.WEBP', 'y.bmp',
        'ملف عربي.Png', 'a.b.c.jpg',
      ]) {
        expect(isAcceptedXrayName(ok), isTrue, reason: ok);
      }
      for (final bad in [
        'doc.pdf', 'v.mp4', 'z.exe', 'noext', '', 'trailing.', '.jpg.pdf',
      ]) {
        expect(isAcceptedXrayName(bad), isFalse, reason: bad);
      }
    });

    test('واللواحقُ المقبولةُ هي نفسُها التي كان النظام يرشّح بها', () {
      expect(kXrayExtensions,
          containsAll(['jpg', 'jpeg', 'png', 'webp', 'bmp']),
          reason: 'إسقاطُ القيد نقلٌ للترشيح لا توسيعٌ للمقبول');
    });
  });

  group('م208/١ — الجذر: أولُ حسمٍ يُصدر دائماً', () {
    test('إقلاعٌ منقطعٌ يُبلِّغ «غير متصل» (كان يصمت للأبد)', () async {
      final seen = <bool>[];
      final svc = NetworkStatus(
        linkStream: const Stream<bool>.empty(),
        probe: () async => false,
      )..listeners.add(seen.add);
      svc.start();
      await Future<void>.delayed(Duration.zero);
      expect(seen, [false],
          reason: 'أسوأُ حالةٍ كانت الوحيدةَ التي لا يُبلَّغ عنها');
      expect(svc.settled, isTrue);
      expect(svc.online, isFalse);
      svc.dispose();
    });

    test('ولا تكرارَ بعد الحسم: الصمتُ عند عدم التغيّر باقٍ', () async {
      final seen = <bool>[];
      final svc = NetworkStatus(
        linkStream: const Stream<bool>.empty(),
        probe: () async => false,
      )..listeners.add(seen.add);
      svc.start();
      await Future<void>.delayed(Duration.zero);
      await svc.refresh();
      await svc.refresh();
      expect(seen, [false], reason: 'بلاغٌ واحدٌ لحالةٍ واحدة');
      svc.dispose();
    });

    test('إقلاعٌ متصلٌ يبقى كما كان تماماً', () async {
      final seen = <bool>[];
      final svc = NetworkStatus(
        linkStream: const Stream<bool>.empty(),
        probe: () async => true,
      )..listeners.add(seen.add);
      svc.start();
      await Future<void>.delayed(Duration.zero);
      expect(seen, [true]);
      svc.dispose();
    });
  });

  group('م208/٢ — معاودةٌ أسرع أثناء الانقطاع وحده', () {
    testWidgets('المنقطعُ يُفحص كل ٥ ثوانٍ، والمتصلُ كل ١٥', (tester) async {
      var probes = 0;
      var reachable = false;
      final svc = NetworkStatus(
        linkStream: const Stream<bool>.empty(),
        probe: () async {
          probes++;
          return reachable;
        },
        pingInterval: const Duration(seconds: 15),
        offlinePingInterval: const Duration(seconds: 5),
      );
      await tester.runAsync(() async {
        svc.start();
        await Future<void>.delayed(Duration.zero);
      });
      expect(probes, 1, reason: 'فحصٌ فوريٌّ عند الإقلاع');

      // منقطع: ١٢ ثانية ⇒ نبضتان على الأقل بالفاصل القصير.
      await tester.runAsync(() async {
        for (var i = 0; i < 12; i++) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      });
      expect(probes, greaterThanOrEqualTo(3),
          reason: 'المنقطعُ ينتظر العودة — فالمعاودةُ أسرع');

      // عاد الاتصال ⇒ الفاصلُ يرتد إلى الأصلي فلا نُثقل الشبكة.
      reachable = true;
      final afterOnline = await tester.runAsync(() async {
        await svc.refresh();
        final base = probes;
        for (var i = 0; i < 12; i++) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        return probes - base;
      });
      expect(svc.online, isTrue);
      expect(afterOnline, lessThanOrEqualTo(1),
          reason: 'المتصلُ لا يستفيد من فحصٍ أكثر');
      svc.dispose();
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('م208/٣ — فحصٌ بالطلب: زرُّ المزامنة يسأل الشبكةَ الآن', () {
    test('refresh يعيد النتيجةَ الحقيقيةَ بعد انقلاب الشبكة', () async {
      var reachable = false;
      final svc = NetworkStatus(
        linkStream: const Stream<bool>.empty(),
        probe: () async => reachable,
      );
      svc.start();
      await Future<void>.delayed(Duration.zero);
      expect(await svc.refresh(), isFalse);
      reachable = true;
      expect(await svc.refresh(), isTrue,
          reason: 'العلمُ المخبَّأ كان يرفض الدورةَ وإن عاد الاتصال');
      svc.dispose();
    });

    test('عقدُ الزر: يستدعي refresh قبل الحكم، ولا يقرأ العلمَ المخبَّأ', () {
      final src =
          File('lib/features/shell/net_chip.dart').readAsStringSync();
      expect(src.contains('ref.read(networkStatusProvider).refresh()'), isTrue);
      expect(src.contains('ref.read(onlineProvider)'), isFalse,
          reason: 'الحكمُ على فحصٍ حقيقي لا على ظنّ');
      // ورسالةُ الأصل نفسُها تبقى عند الانقطاع المؤكد.
      expect(src.contains('الوضع غير متصل — العمل محلياً'), isTrue);
      // والشريطان يقرآن المفردةَ الواحدة (لا يفترقان كما في م205).
      for (final p in [
        'lib/features/shell/app_shell.dart',
        'lib/features/desktop/desktop_shell.dart',
      ]) {
        final s = File(p).readAsStringSync();
        expect(s.contains('syncNowWithProbe(context, ref)'), isTrue,
            reason: p);
        expect(s.contains('NetChip(phase: phase'), isTrue, reason: p);
      }
    });
  });

  group('م208/٤ — الرقاقة: ثلاثةُ أطوارٍ صادقة', () {
    Future<void> pumpChip(WidgetTester t, NetPhase phase) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: NetChip(phase: phase))),
      ),
    );

    testWidgets('يتحقّق ⇒ دوّارٌ ونصُّ «يحاول الاتصال» (لا ادّعاءَ اتصال)',
        (t) async {
      await pumpChip(t, NetPhase.checking);
      expect(find.byKey(const Key('net-chip-spinner')), findsOneWidget);
      expect(find.byKey(const Key('net-chip-dot')), findsNothing);
      expect(find.text('يحاول الاتصال'), findsOneWidget);
      expect(find.text('متصل الآن'), findsNothing);
    });

    testWidgets('متصل ⇒ نقطةٌ خضراء بنصِّها الأصلي', (t) async {
      await pumpChip(t, NetPhase.online);
      expect(find.byKey(const Key('net-chip-dot')), findsOneWidget);
      expect(find.byKey(const Key('net-chip-spinner')), findsNothing);
      expect(find.text('متصل الآن'), findsOneWidget);
      final dot = t.widget<Container>(find.byKey(const Key('net-chip-dot')));
      final dec = dot.decoration! as BoxDecoration;
      expect(dec.color, const Color(0xFF4ADE80));
    });

    testWidgets('غير متصل ⇒ نقطةٌ حمراء بنصِّها الأصلي', (t) async {
      await pumpChip(t, NetPhase.offline);
      expect(find.text('غير متصل'), findsOneWidget);
      final dot = t.widget<Container>(find.byKey(const Key('net-chip-dot')));
      expect((dot.decoration! as BoxDecoration).color,
          const Color(0xFFF87171));
    });

    test('والطورُ يبدأ «يتحقّق» لا «متصل»', () {
      final src = File('lib/app/providers.dart').readAsStringSync();
      expect(
        src.contains(
            'final netPhaseProvider = StateProvider<NetPhase>((ref) => NetPhase.checking);'),
        isTrue,
      );
      // وبوابةُ المحرك بعقدها الثنائي كما هي — لا يُمسّ منطقُ المزامنة.
      expect(
        src.contains('final onlineProvider = StateProvider<bool>((ref) => true);'),
        isTrue,
        reason: 'عقدُ isOnline ثنائيٌّ في عشرات المواضع',
      );
    });
  });
}
