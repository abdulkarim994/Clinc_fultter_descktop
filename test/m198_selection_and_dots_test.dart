/// م198 — واجهةُ معرض الأشعة: تحديدٌ متعدد في **الوضعين**، تحديدٌ **بالمفاتيح**
/// لا بأرقام المواضع، ونقطةُ حالة الرفع في الشبكة.
///
///  ثلاثةُ مطالبَ وعطلٌ اكتشفتُه في الطريق:
///
///   ١) **التحديد المتعدد في وضع القائمة** (طلب المالك: «مو بس الشبكة»).
///      كان محصوراً في الشبكة لأن `onLongPress` لم يوجد إلا هناك — فمن
///      يعمل بوضع القائمة لا يملك حذفاً جماعياً بتّةً.
///
///   ٢) **نقطةُ حالة الرفع في الشبكة.** الشبكة كانت لا تقرأ `upload_status`
///      أصلاً، فصورةٌ قيد الرفع تبدو مثل المرفوعة حرفياً. الدلالة بقرار
///      المالك «نفس القائمة حرفياً»: برتقالية أثناء الرفع، ثم حمراء **مرةً
///      واحدة** بعد النجاح.
///
///   ٣) **عطلٌ لم يُبلَّغ عنه:** التحديد كان يخزّن **أرقام مواضع مرئية**. أي
///      إعادةِ بناءٍ بين الاختيار والنقر تُزيح المواضع (استرجاعُ مصغّرةٍ من
///      R2 يرفع `xrayVersionProvider`، ودورةُ مزامنةٍ تُدخل صورةً أو
///      تُخرجها)، فيصير الموضعُ 3 صورةً أخرى ⇒ **تُحذف صورةٌ لم تُختَر**.
///      الحدودُ كانت مفحوصةً فلا انهيار — والحذفُ الخطأ الصامت أسوأ.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show kCurrentStaff;
import 'package:dental_clinic_flutter/features/xrays/xray_section.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart'
    show addXrayKeyToConfig;
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

late Directory tmp;

Uint8List _png() {
  final im = img.Image(width: 8, height: 8);
  for (var y = 0; y < 8; y++) {
    for (var x = 0; x < 8; x++) {
      im.setPixelRgb(x, y, 20 + x * 5, 60, 90);
    }
  }
  return Uint8List.fromList(img.encodePng(im));
}

void main() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m198_ui_');
    kCurrentStaff = null; // مالكٌ كامل الصلاحية
  });
  tearDown(() {
    kCurrentStaff = null;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  /// يبذر مريضاً بصورٍ ثم يبني القسم. [details] يبدّل وضع العرض.
  Future<ProviderContainer> mount(
    WidgetTester tester, {
    required int imageCount,
    bool details = false,
    int pendingFrom = -1, // من هذا الفهرس فصاعداً: «بانتظار الرفع»
  }) async {
    final seed = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
    );
    final repos = seed.read(reposProvider);
    final store = seed.read(xrayStoreProvider);
    var cfg = <String, Object?>{
      'centerName': 'م',
      if (details) 'xrayViewMode': 'details',
    };
    final keys = <String>[];
    for (var i = 0; i < imageCount; i++) {
      final r = store.ingest('هدى', 'x$i.png', _png());
      keys.add(r.key);
      cfg = addXrayKeyToConfig(cfg, 'هدى', r.key, 'x$i.png');
      // الحالة الافتراضية بعد الالتقاط هي pending؛ نرفع ما قبل الحدّ.
      final uploaded = pendingFrom < 0 || i < pendingFrom;
      if (uploaded) repos.xrays.markUploaded(r.key, checksum: 'c$i');
    }
    repos.settings.set('app.config', cfg);
    seed.dispose();

    tester.view.physicalSize = const Size(800, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final c = ProviderContainer(
      overrides: [dbDirProvider.overrideWithValue(tmp.path)],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: XraySection(patientName: 'هدى', clinic: ''),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    return c;
  }

  group('م198/١ — تحديدٌ متعدد في وضع القائمة', () {
    testWidgets('ضغطةٌ مطوّلة على صفٍّ تدخل الوضع وتُظهر الشريط',
        (tester) async {
      await mount(tester, imageCount: 3, details: true);
      // لا شريط قبل الضغط.
      expect(find.byKey(const Key('xray-ms-del')), findsNothing);

      await tester.longPress(find.byKey(const Key('xray-det-cell-0')));
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.byKey(const Key('xray-ms-del')), findsOneWidget,
          reason: 'الحذف الجماعي كان محصوراً في الشبكة');
      expect(find.byKey(const Key('xray-ms-cancel')), findsOneWidget);
      expect(find.text('1 محددة'), findsOneWidget);
      expect(find.byKey(const Key('xray-det-check-0')), findsOneWidget);
    });

    testWidgets('النقرُ يضيف ويطرح، والعدّاد يتبع', (tester) async {
      await mount(tester, imageCount: 3, details: true);
      await tester.longPress(find.byKey(const Key('xray-det-cell-0')));
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.byKey(const Key('xray-det-cell-1')));
      await tester.pump();
      expect(find.text('2 محددة'), findsOneWidget);

      await tester.tap(find.byKey(const Key('xray-det-cell-2')));
      await tester.pump();
      expect(find.text('3 محددة'), findsOneWidget);

      await tester.tap(find.byKey(const Key('xray-det-cell-1')));
      await tester.pump();
      expect(find.text('2 محددة'), findsOneWidget);
    });

    testWidgets('إلغاءُ آخر اختيارٍ يخرج من الوضع', (tester) async {
      await mount(tester, imageCount: 2, details: true);
      await tester.longPress(find.byKey(const Key('xray-det-cell-0')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('xray-det-cell-0')));
      await tester.pump();
      expect(find.byKey(const Key('xray-ms-del')), findsNothing);
    });

    testWidgets('أزرارُ الصف تُخفى أثناء التحديد فلا تلتبس النيّة',
        (tester) async {
      await mount(tester, imageCount: 2, details: true);
      expect(find.byKey(const Key('xray-more-0')), findsOneWidget);
      await tester.longPress(find.byKey(const Key('xray-det-cell-0')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('xray-more-0')), findsNothing);
    });
  });

  group('م198/٢ — نقطةُ حالة الرفع في الشبكة', () {
    testWidgets('المعلَّقة برتقالية والمرفوعة حديثاً حمراء', (tester) async {
      // ثلاثٌ: الأولى مرفوعة، والثانية والثالثة معلَّقتان.
      await mount(tester, imageCount: 3, pendingFrom: 1);
      expect(find.byKey(const Key('xray-gdot-done-0')), findsOneWidget,
          reason: 'رُفعت ولم تُشاهَد ⇒ حمراء مرةً واحدة');
      expect(find.byKey(const Key('xray-gdot-pending-1')), findsOneWidget,
          reason: 'ما تزال ترفع ⇒ برتقالية');
      expect(find.byKey(const Key('xray-gdot-pending-2')), findsOneWidget);
      // ولا خلط: المعلَّقة ليست حمراء والمرفوعة ليست برتقالية.
      expect(find.byKey(const Key('xray-gdot-done-1')), findsNothing);
      expect(find.byKey(const Key('xray-gdot-pending-0')), findsNothing);
    });

    testWidgets('الشبكة كانت عمياء: الآن كل صورةٍ لها نقطةُ حالة',
        (tester) async {
      await mount(tester, imageCount: 2, pendingFrom: 0); // الاثنتان معلَّقتان
      expect(find.byKey(const Key('xray-gdot-pending-0')), findsOneWidget);
      expect(find.byKey(const Key('xray-gdot-pending-1')), findsOneWidget);
    });

    testWidgets('النقطةُ تُخفى أثناء التحديد المتعدد (مكانُها للعلامة)',
        (tester) async {
      await mount(tester, imageCount: 2, pendingFrom: 0);
      await tester.longPress(find.byKey(const Key('xray-thumb-0')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('xray-gdot-pending-0')), findsNothing);
      expect(find.byKey(const Key('xray-check-0')), findsOneWidget);
    });
  });

  group('م198/٣ — التحديد بالمفاتيح لا بأرقام المواضع', () {
    testWidgets('الاختيارُ يلتصق بالصورة نفسها بعد إعادة بناء تُزيح المواضع',
        (tester) async {
      final c = await mount(tester, imageCount: 3);

      // نختار الصورة في الموضع 2 (الأخيرة).
      await tester.longPress(find.byKey(const Key('xray-thumb-2')));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('1 محددة'), findsOneWidget);

      // إعادةُ بناءٍ كما يفعلها استرجاعُ مصغّرةٍ من R2 أو دورةُ مزامنة.
      c.read(xrayVersionProvider.notifier).state++;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // العلامةُ ما تزال على الموضع 2 نفسه — لأنها معلّقةٌ بمفتاحه.
      expect(find.text('1 محددة'), findsOneWidget);
      final checked = tester.widget<Container>(
        find.byKey(const Key('xray-check-2')),
      );
      final deco = checked.decoration! as BoxDecoration;
      expect(deco.color, const Color.fromRGBO(27, 94, 71, .9),
          reason: 'الموضع 2 ما زال هو المختار');
      // ولا علامةَ زائفة على الموضعين الآخرين.
      for (final i in [0, 1]) {
        final other = tester.widget<Container>(
          find.byKey(Key('xray-check-$i')),
        );
        expect((other.decoration! as BoxDecoration).color,
            isNot(const Color.fromRGBO(27, 94, 71, .9)));
      }
    });

    testWidgets('التحديدُ يُلغى بزر إلغاء ويعود العرض طبيعياً',
        (tester) async {
      await mount(tester, imageCount: 2);
      await tester.longPress(find.byKey(const Key('xray-thumb-0')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.tap(find.byKey(const Key('xray-ms-cancel')));
      await tester.pump();
      expect(find.byKey(const Key('xray-ms-del')), findsNothing);
      expect(find.byKey(const Key('xray-check-0')), findsNothing);
    });
  });
}
