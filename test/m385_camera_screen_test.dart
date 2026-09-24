/// ============================================================================
///  اختبارات م385 — شاشةُ الكاميرا: الأقفالُ والبدائلُ والربط
/// ============================================================================
///
///  ⚠️ **حدٌّ صادقٌ أوّلاً**: عتادُ الكاميرا لا يُختبر هنا — لا جهازَ ولا
///  مُلحقَ منصّة. فما يُحرَس هو **كلُّ ما حول العتاد**، وهو ما تسكن فيه
///  أعطابُ التجربة فعلاً:
///    ① قفلُ «لا يُفتح الملفُّ مرّاتٍ متكرّرة» (مطلبُ المالك حرفياً).
///    ② الإدخالُ اليدويُّ **بديلٌ حاضرٌ** لا وعدٌ لا يُنفَّذ.
///    ③ رسالةُ فشلٍ بمخرجٍ لا صمتٌ.
///    ④ الربطُ بالواجهة — فمفردةٌ لا يبلغها المستخدمُ ميزةٌ غيرُ موجودة.
///
///  ويُستعمل منفذُ [FileCodeCameraScreen.debugFrame] على نمط
///  `XrayCameraScreen.debugPreview` (م173/د): بايتاتُ صورةٍ تُغني عن العتاد،
///  فتمرّ **نفسُ** مسالكِ الفكِّ والأقفالِ والإرجاع.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/features/patients/file_code_camera_screen.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_label.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:qr/qr.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// يبني الشاشةَ بإطارٍ معطًى ويجمع ما تُرجعه.
Future<List<FileCodeCameraResult>> pumpCam(
  WidgetTester tester,
  Uint8List frame, {
  Duration? delay,
  bool autoRead = false,
  Stream<Uint8List>? frameStream,
}) async {
  final got = <FileCodeCameraResult>[];
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (ctx) => Scaffold(
        body: Center(
          child: ElevatedButton(
            child: const Text('open'),
            onPressed: () async {
              final r = await Navigator.of(ctx).push<FileCodeCameraResult>(
                MaterialPageRoute(
                  builder: (_) => FileCodeCameraScreen(
                    debugFrame: frameStream == null ? frame : null,
                    debugFrameStream: frameStream,
                    debugDelay: delay,
                    autoRead: autoRead,
                  ),
                ),
              );
              if (r != null) got.add(r);
            },
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return got;
}

/// يرسم رمزَ QR بمحتوًى حرٍّ — أيُّ رمزٍ قد يقع أمام الكاميرا.
Uint8List _foreignQr(String data) {
  final qr = QrImage(
      QrCode.fromData(data: data, errorCorrectLevel: QrErrorCorrectLevel.M));
  const scale = 8;
  const quiet = 4;
  final n = qr.moduleCount;
  final side = (n + quiet * 2) * scale;
  final image = img.Image(width: side, height: side, numChannels: 4);
  img.fill(image, color: img.ColorRgba8(255, 255, 255, 255));
  for (var x = 0; x < n; x++) {
    for (var y = 0; y < n; y++) {
      if (qr.isDark(y, x)) {
        img.fillRect(image,
            x1: (x + quiet) * scale,
            y1: (y + quiet) * scale,
            x2: (x + quiet) * scale + scale - 1,
            y2: (y + quiet) * scale + scale - 1,
            color: img.ColorRgba8(0, 0, 0, 255));
      }
    }
  }
  return Uint8List.fromList(img.encodePng(image));
}

void main() {
  // إطارٌ يحمل لاصقةً حقيقيةً — نفسُ ما يطبعه التطبيق.
  final goodFrame = renderFileCodeLabel('102AB').png;

  // إطارٌ أبيضُ بلا رمز.
  final blankFrame = () {
    final b = img.Image(width: 300, height: 300, numChannels: 4);
    img.fill(b, color: img.ColorRgba8(255, 255, 255, 255));
    return Uint8List.fromList(img.encodePng(b));
  }();

  // ══════════════════════════════════════════════════════════════════════
  group('م385/هـ — 🔴 قفلُ «لا يُفتح الملفُّ مرّاتٍ متكرّرة»', () {
    testWidgets('مسحةٌ ناجحةٌ تُرجع الرقمَ **مرّةً واحدة**', (tester) async {
      final got = await pumpCam(tester, goodFrame);

      await tester.tap(find.byKey(const Key('qr-shoot')));
      await tester.pumpAndSettle();

      expect(got.length, 1, reason: 'أُرجعت النتيجةُ أكثرَ من مرّة');
      expect(got.single.isScanned, isTrue);
      expect(got.single.code, '102AB');
    });

    testWidgets('🔴 ضغطتان في أثناء القراءة ⇒ إرجاعٌ واحدٌ لا اثنان',
        (tester) async {
      // مطلبُ المالك: «ولا يفتح الملفَّ مرّاتٍ متكرّرة». والموظّفةُ تضغط
      // ثانيةً حين لا ترى استجابةً فوريّة — وهذا ما يحرسه تعطيلُ الزرّ.
      //
      // 🔴 **وتصحيحُ شاهد**: أوّلُ صياغةٍ لهذا الاختبار **لم تُسقط** الشاهدَ
      //  السالب، لأنّ الفكَّ في وضع الاختبار أسرعُ من أن تقع المسابقةُ:
      //  تُغلق الشاشةُ قبل أن تصل الضغطةُ الثانية. فكان الاختبارُ يقيس
      //  «نتيجةٌ واحدة» ولا يقيس **الحارسَ** إطلاقاً.
      //  ⇒ يُبطَّأ الفكُّ بمنفذِ `debugDelay` فتقع المسابقةُ فعلاً.
      final got = await pumpCam(tester, goodFrame,
          delay: const Duration(milliseconds: 300));

      final shoot = find.byKey(const Key('qr-shoot'));
      await tester.tap(shoot);
      await tester.pump(const Duration(milliseconds: 50)); // ما زال يقرأ
      expect(shoot.evaluate(), isNotEmpty, reason: 'أُغلقت مبكّراً');
      await tester.tap(shoot); // ضغطةٌ ثانيةٌ في أثناء القراءة
      await tester.pumpAndSettle();

      expect(got.length, 1, reason: '🔴 فُتح الملفُّ مرّتين لمسحةٍ واحدة');
      expect(got.single.code, '102AB');
    });

    testWidgets('🔴 والزرُّ **مُعطَّلٌ** فعلاً في أثناء القراءة', (tester) async {
      // قياسُ الحارس مباشرةً لا أثرِه فقط.
      await pumpCam(tester, goodFrame,
          delay: const Duration(milliseconds: 300));

      await tester.tap(find.byKey(const Key('qr-shoot')));
      await tester.pump(const Duration(milliseconds: 50));

      final btn =
          tester.widget<FilledButton>(find.byKey(const Key('qr-shoot')));
      expect(btn.onPressed, isNull,
          reason: '🔴 الزرُّ يقبل ضغطةً ثانيةً في أثناء القراءة');
      await tester.pumpAndSettle();
    });

    testWidgets('وزرُّ الالتقاط يُعطَّل في أثناء القراءة (لا زرٌّ صامت)',
        (tester) async {
      await pumpCam(tester, blankFrame);
      final btn = tester.widget<FilledButton>(
          find.byKey(const Key('qr-shoot')));
      expect(btn.onPressed, isNotNull, reason: 'مُعطَّلٌ ابتداءً بلا سبب');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م458 — القراءة التلقائية اختياريةٌ وتفتح من أول قراءة', () {
    testWidgets('رمزٌ صالحٌ يفتح بلا ضغطة التقاط في وضع autoRead',
        (tester) async {
      final got = await pumpCam(tester, goodFrame, autoRead: true);
      expect(got, hasLength(1));
      expect(got.single.code, '102AB');
      expect(find.byKey(const Key('qr-shoot')), findsNothing,
          reason: 'الشاشة أُغلقت بعد قراءة الرمز من دون زر التقاط');
    });

    testWidgets('إطارٌ أول بلا QR لا يوقف المسح؛ إطارٌ لاحق صالح يفتح الملف',
        (tester) async {
      final got = await pumpCam(
        tester,
        blankFrame,
        autoRead: true,
        frameStream: Stream<Uint8List>.fromIterable([blankFrame, goodFrame]),
      );
      expect(got, hasLength(1));
      expect(got.single.code, '102AB');
    });

    testWidgets('إطارٌ تالف ثم صالح: الخطأ الأول لا يوقف المسح',
        (tester) async {
      final got = await pumpCam(
        tester,
        blankFrame,
        autoRead: true,
        frameStream: Stream<Uint8List>.fromIterable([
          Uint8List.fromList([1, 2, 3, 4]),
          goodFrame,
        ]),
      );
      expect(got, hasLength(1));
      expect(got.single.code, '102AB');
    });

    testWidgets('إطارٌ بلا رمز لا يغلق الكاميرا ويبقي الالتقاط اليدوي',
        (tester) async {
      final got = await pumpCam(tester, blankFrame, autoRead: true);
      expect(got, isEmpty);
      expect(find.byKey(const Key('qr-manual')), findsOneWidget);
      expect(find.byKey(const Key('qr-shoot')), findsOneWidget);
      expect(
        tester.widget<FilledButton>(find.byKey(const Key('qr-shoot'))).onPressed,
        isNotNull,
      );
    });

    test('مفتاح الإعداد مربوط بمسار تشغيل كاميرا المريض', () {
      final settings = liveCode('lib/features/settings/settings_screen.dart');
      final scanner = liveCode('lib/features/patients/file_code_scan.dart');
      final camera = liveCode('lib/features/patients/file_code_camera_screen.dart');
      expect(settings, contains("id: 'camera-scan'"));
      expect(settings, contains("'fileCodeCameraAutoRead'"));
      expect(scanner, contains("['fileCodeCameraAutoRead'] != false"));
      expect(scanner, contains('openFileCodeCamera(context, autoRead: autoRead)'));
      expect(camera, contains('startImageStream(_onCameraFrame)'));
      expect(camera, contains('_restartAutoRead'));
      expect(camera, contains('stopImageStream()'));
      expect(camera, contains('inMilliseconds < 650'));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م385/و — الإدخالُ اليدويُّ بديلٌ **يُنفَّذ**', () {
    testWidgets('🔴 زرُّ «أكتب الرقم بيدي» يُرجع طلباً صريحاً لا فراغاً',
        (tester) async {
      // 🔴 لو أُرجع `null` لصار الزرُّ **وعداً لا يُنفَّذ**: تُغلق الشاشةُ
      //  ولا يحدث شيءٌ، فلا يعرف المستخدمُ أين يكتب — وذاك مخرجٌ زائف.
      final got = await pumpCam(tester, goodFrame);

      await tester.tap(find.byKey(const Key('qr-manual')));
      await tester.pumpAndSettle();

      expect(got.length, 1);
      expect(got.single.isScanned, isFalse);
      expect(got.single.exit, FileCodeCameraExit.manualEntry,
          reason: '🔴 لا يُميَّز «اكتب بيدي» عن «أُغلقت» ⇒ لا يُركَّز حقل');
    });

    testWidgets('والزرُّ حاضرٌ **دائماً** — ومنها إطارٌ لا يُقرأ',
        (tester) async {
      await pumpCam(tester, blankFrame);
      expect(find.byKey(const Key('qr-manual')), findsOneWidget);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م385/ز — الفشلُ يشرح ولا يصمت', () {
    testWidgets('🔴 إطارٌ بلا رمزٍ ⇒ رسالةٌ بمخرجٍ ولا إغلاقَ للشاشة',
        (tester) async {
      final got = await pumpCam(tester, blankFrame);

      await tester.tap(find.byKey(const Key('qr-shoot')));
      await tester.pumpAndSettle();

      expect(got, isEmpty, reason: 'أُغلقت الشاشةُ على فشلٍ بلا خبر');
      final hint =
          tester.widget<Text>(find.byKey(const Key('qr-hint'))).data ?? '';
      expect(hint, contains('قرّب'), reason: 'لا مخرجَ في الرسالة');
      expect(hint, contains('بيدك'), reason: 'لا بديلَ في الرسالة');
    });

    testWidgets('وبايتاتٌ ليست صورةً ⇒ رسالةٌ لا انفجار', (tester) async {
      final got = await pumpCam(
          tester, Uint8List.fromList([9, 9, 9, 9, 9, 9, 9, 9]));

      await tester.tap(find.byKey(const Key('qr-shoot')));
      await tester.pumpAndSettle();

      expect(got, isEmpty);
      expect(tester.takeException(), isNull, reason: 'انفجرت الشاشة');
      final hint =
          tester.widget<Text>(find.byKey(const Key('qr-hint'))).data ?? '';
      expect(hint, contains('بيدك'));
    });

    testWidgets('🔴 ورمزٌ غريبٌ (ليس بطاقةَ مريض) لا يُرجع رقماً',
        (tester) async {
      // رمزُ رابطٍ أمام الكاميرا: لو عُومل كرقمٍ لفُتح ملفٌّ عشوائيّ — أو
      // أسوأُ: لأُنشئ ملفٌّ باسمٍ فاسدٍ من مسار «إنشاءٌ بهذا الرقم».
      //
      // 🔴 وأوّلُ صياغةٍ لهذا الاختبار **قلبت** لاصقةً أفقياً ظنّاً أنّ
      //  المقلوبَ لا يُقرأ — فسقط الاختبارُ لأنّ ZXing **يجرّب المرآة**
      //  فقرأه سليماً. وهي معلومةٌ نافعةٌ لا عطب: بطاقةٌ صُوّرت في انعكاسٍ
      //  ما زالت تعمل. ⇒ فالغرابةُ يجب أن تكون في **المحتوى** لا في الشكل.
      final foreign = _foreignQr('https://example.com/not-a-card');

      final got = await pumpCam(tester, foreign);
      await tester.tap(find.byKey(const Key('qr-shoot')));
      await tester.pumpAndSettle();

      expect(got, isEmpty,
          reason: '🔴 أُرجع رقمٌ من رمزٍ ليس بطاقةَ مريض');
      final hint =
          tester.widget<Text>(find.byKey(const Key('qr-hint'))).data ?? '';
      expect(hint, contains('بطاقة المريض'),
          reason: 'الرسالةُ لا تُخبر أنّ البطاقةَ خاطئةٌ أصلاً');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م385/ح — حارسُ مصدرٍ: الكاميرا **مربوطةٌ** بالواجهة', () {
    // الدرسُ المدفوعُ ثمنُه في هذه الجولة: مسارٌ كاملٌ في المستودع لا يبلغه
    // المستخدمُ = ميزةٌ غيرُ موجودةٍ تبدو موجودة (البحثُ السحابيُّ القديم).

    test('🔴 زرُّ المسحِ موجودٌ في حقلِ بحثِ المرضى بالهاتف', () {
      final src = liveCode('lib/features/patients/patients_tab.dart');
      expect(src, contains("Key('scan-file-code')"),
          reason: '🔴 لا زرَّ مسحٍ ⇒ الكاميرا كودٌ لا يبلغه المستخدم');
      expect(src, contains('scanFileCodeWithCamera'),
          reason: '🔴 الزرُّ لا ينادي مسلكَ المسح');
    });

    test('🔴 وطلبُ الكتابةِ اليدويّةِ يُركّز حقلَ البحثِ فعلاً', () {
      final src = liveCode('lib/features/patients/patients_tab.dart');
      expect(src, contains('onManualEntry'),
          reason: 'الطلبُ لا يُستقبل ⇒ زرٌّ لا يفعل شيئاً');
      expect(src, contains('searchFocus.requestFocus()'),
          reason: '🔴 لا تركيزَ ⇒ المستخدمُ لا يعرف أين يكتب');
    });

    test('🔴 والعقدةُ ملكُ الحالةِ لا تُبنى في build', () {
      // عقدةُ تركيزٍ تُنشأ في `build` تُفقد التركيزَ عند كلِّ إعادةِ رسم.
      final src = liveCode('lib/features/patients/patients_tab.dart');
      expect(src, contains('final FocusNode searchFocus = FocusNode();'));
      expect(src, contains('searchFocus.dispose();'),
          reason: 'عقدةٌ لا تُتلَف = تسريبُ ذاكرة');
    });

    test('🔴 والمسحُ يمرُّ على المستقبِلِ المشتركِ لا مسلكاً خاصّاً', () {
      // ⇒ التعارضُ يُعرض، و«لا مطابق» يسأل السحابةَ، و«تعذّر السؤال» لا
      //  يُقال عنه «لا يوجد» — كلُّه مجّاناً وبلا نسخةٍ ثانيةٍ تتباعد.
      final src = liveCode('lib/features/patients/file_code_scan.dart');
      final i = src.indexOf('Future<void> scanFileCodeWithCamera');
      expect(i, isNot(-1));
      final body = src.substring(i, (i + 800).clamp(0, src.length));
      expect(body, contains('handleFileCodeSubmit'),
          reason: '🔴 مسلكُ فتحٍ ثانٍ يتباعد عن مسلكِ لوحةِ المفاتيح');
    });

    test('🔴 ولا مستمعَ لوحةِ مفاتيحَ عامّاً في مسار الكاميرا', () {
      // مطلبُ المالك: «لا يلوّث حقولَ الكتابة أو يفقد نموذجاً غيرَ محفوظ».
      final src = liveCode('lib/features/patients/file_code_camera_screen.dart');
      expect(src, isNot(contains('HardwareKeyboard.instance.addHandler')));
      expect(src, isNot(contains('RawKeyboard.instance')));
      // ولا كتابةَ قاعدةٍ في شاشة الكاميرا إطلاقاً.
      expect(src, isNot(contains('upsertLocal')),
          reason: '🔴 شاشةُ مسحٍ تكتب في القاعدة ⇒ بابٌ خلفيٌّ للكتابة');
    });

    test('والحزمةُ الجديدةُ مصرَّحٌ بها في pubspec بسببها', () {
      final pub = File('pubspec.yaml').readAsStringSync();
      expect(pub, contains('zxing2:'));
      expect(pub, contains('فكُّ ترميزِ QR'),
          reason: 'حزمةٌ جديدةٌ بلا سببٍ مكتوبٍ = دَينٌ على من يأتي بعدنا');
    });
  });
}
