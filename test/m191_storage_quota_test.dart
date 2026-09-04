/// م191/أ — بلاغ المالك: «رفع 4-5 صور دفعةً يقول لا مساحة كافية والحصة
/// شبه فارغة»، و«هل الحذف يحرّر المساحة فعلاً؟». ثلاثة أعطال منفصلة:
///
///  ١) **الحجز قبل الضغط** (العلة الأولى): كان الشرط يقارن حجم الملف
///     الخام، والتصغير داخل `ingest` يهبط به أضعافاً — والخطأ تراكمي عبر
///     الدفعة، فيُرفض ما تسعه الحصةُ بسهولة. لذلك ظهر في الدفعات وحدها.
///
///  ٢) **سقّاطة العدّاد**: `usedBytes = max(الخادمي، المحلي)` مع تبليغٍ
///     قد يضيع ⇒ رقمٌ يصعد ولا ينزل. (مُغطّاة وحدويّاً في
///     `m136_account_switch_storage_test.dart`؛ وهنا من طرف الودجت.)
///
///  ٣) **الحذف يُلغى صامتاً** عند مغادرة الشاشة داخل نافذة التراجع: لا
///     بايت يُحرَّر ولا رسالة — وهو جواب سؤال المالك الثاني.
///
/// الصور المبذورة PNG صغيرة، وضغطُ `ingest` يخرج JPEG أصغر منها بكثير —
/// فالفارق بين «الخام» و«المخزَّن» قابلٌ للقياس هنا كما في الإنتاج.
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show StorageTransport;
import 'package:dental_clinic_flutter/features/staff/staff_session.dart'
    show kCurrentStaff;
import 'package:dental_clinic_flutter/features/xrays/storage_meter.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_gallery_keys.dart'
    show galleryXrayKeys;
import 'package:dental_clinic_flutter/features/xrays/xray_pipeline.dart'
    show pendingDeletes;
import 'package:dental_clinic_flutter/features/xrays/xray_section.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// خادم تخزين مزيّف بحصةٍ مضبوطة.
class _Cloud implements StorageTransport {
  _Cloud({required this.quota});
  final int quota;
  int used = 0;
  final reports = <int>[];

  @override
  Future<Map<String, Object?>> getMyStorage({String? deviceId}) async =>
      {'used_bytes': used, 'file_count': 0, 'quota_bytes': quota};

  @override
  Future<Map<String, Object?>> reportMyStorage(
    int u,
    int f, {
    String? deviceId,
  }) async {
    reports.add(u);
    used = u;
    return {'used_bytes': u, 'file_count': f, 'quota_bytes': quota};
  }
}

/// صورةٌ بإحصاء صورةٍ فوتوغرافية حقيقية: ضجيجٌ عشوائي **ثم تمويه**.
///
/// لماذا هكذا: PNG بلا فقد، فالتدرّجات الصمّاء والأنماط الحسابية ينضغطان
/// فيها أفضل من JPEG — وحينها يُبقي `ingest` الأصلَ كما هو
/// (`if (fullBytes.length >= bytes.length)`) فلا يظهر أثرُ الضغط أصلاً.
/// أما العشوائيُّ المموَّه فكثيرُ القيم المتمايزة (PNG يعجز) وناعمُ
/// الانتقالات (JPEG يبرع) — تماماً كصورة الهاتف: ‏1.3م.ب ⇒ ‏205ك.ب.
Uint8List _photoPng({int w = 1200, int h = 900, int seed = 7}) {
  final rnd = Random(seed);
  var im = img.Image(width: w, height: h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      im.setPixelRgb(x, y, rnd.nextInt(256), rnd.nextInt(256), rnd.nextInt(256));
    }
  }
  im = img.gaussianBlur(im, radius: 4);
  return Uint8List.fromList(img.encodePng(im));
}

void main() {
  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m191a_');
    kCurrentStaff = null; // بلا جلسة ⇒ البوابة تسمح.
  });
  tearDown(() {
    kCurrentStaff = null;
    tmp.deleteSync(recursive: true);
  });

  // ═══════════════════════════════════════════════════════════════════
  group('م191/أ-١ — الحجم المخزَّن هو المعتمد لا الخام', () {
    test('ingest يعيد storedBytes ويطابق ما كُتب في الخزنة فعلاً', () {
      final c = ProviderContainer(
          overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
      addTearDown(c.dispose);
      final store = c.read(xrayStoreProvider);
      final raw = _photoPng();

      final r = store.ingest('هدى', 'a.png', raw);

      expect(r.storedBytes, store.fileBytes(r.key)!.length,
          reason: 'الرقم المُعلَن = البايتات المكتوبة، لا تقديراً');
      expect(r.storedBytes, lessThan(raw.length),
          reason: 'الضغط يصغّرها — وهذا الفارق هو أصل البلاغ');
    });
  });

  // ═══════════════════════════════════════════════════════════════════
  group('م191/أ-٢ — الحذف يحرّر المساحة ولا يرتدّ', () {
    test('العدّاد ينزل بالحذف ثم لا يعيده تحديثٌ من خادمٍ متأخّر', () async {
      final db = LocalDb.open(':memory:');
      addTearDown(db.close);
      final cloud = _Cloud(quota: 1000);
      final m = StorageMeter(db, cloud: cloud);

      m.addUpload('a', 300);
      m.addUpload('b', 300);
      await m.reportUp();
      expect(m.usedBytes, 600);

      m.removeKey('a');
      expect(m.usedBytes, 300, reason: 'نقصٌ فوري لا ينتظر الخادم');

      // خادمٌ يحمل رقماً قديماً أعلى (تبليغُ الحذف لم يصل بعد).
      cloud.used = 600;
      await m.refreshFromServer();
      expect(m.usedBytes, 300,
          reason: 'كان max يرتدّ إلى 600 ويثبت — السقّاطة');
    });
  });

  // ═══════════════════════════════════════════════════════════════════
  group('م191/أ-٣ — القسم: الدفعة والحذف عند المغادرة', () {
    /// يركّب [XraySection] على حاويةٍ حقيقية، بحصةٍ مضبوطة عبر البيانات
    /// الوصفية (لا شبكة) وبمنتقي صورٍ مزيّف يعيد [batch].
    Future<ProviderContainer> mount(
      WidgetTester tester, {
      required List<(String, Uint8List)> batch,
      XraySectionController? controller,
      int? quotaBytes,
      int seedImages = 0,
    }) async {
      final seed = ProviderContainer(
          overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
      final repos = seed.read(reposProvider);
      final store = seed.read(xrayStoreProvider);
      var cfg = <String, Object?>{'centerName': 'م'};
      for (var i = 0; i < seedImages; i++) {
        final r = store.ingest('هدى', 's$i.png', _photoPng(w: 400, h: 300, seed: 99));
        cfg = addXrayKeyToConfig(cfg, 'هدى', r.key, 's$i.png');
        seed.read(storageMeterProvider).addUpload(r.key, r.storedBytes);
      }
      repos.settings.set('app.config', cfg);
      if (quotaBytes != null) {
        seed.read(localDbProvider).execute(
            "INSERT OR REPLACE INTO metadata(key,value,updated_at) "
            "VALUES ('xray.storage.quota_bytes',?,datetime('now'))",
            ['$quotaBytes']);
      }
      seed.dispose();

      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final c = ProviderContainer(overrides: [
        dbDirProvider.overrideWithValue(tmp.path),
        xrayFilePickProvider.overrideWithValue(() async => batch),
        xrayGalleryPickProvider.overrideWithValue(() async => batch),
      ]);
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            home: Scaffold(
              body: Align(
                alignment: Alignment.topCenter,
                child: XraySection(
                    patientName: 'هدى', clinic: '', controller: controller),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      return c;
    }

    Future<void> settle(WidgetTester tester) async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    // م355/ج — المعرضُ في جدول xrays (الإعداداتُ تقاعدت): نفسُ مصدرِ القسم.
    List<String> keysOf(ProviderContainer c) => galleryXrayKeys(
          xrays: c.read(reposProvider).xrays,
          db: c.read(localDbProvider),
          cfg: const {},
          patient: 'هدى',
        );

    testWidgets('خمسُ صورٍ تدخل كلها والحصة تسعها بعد الضغط لا قبله',
        (tester) async {
      // صورةٌ واحدة تُعاد بأسماءَ مختلفة: المفاتيح تتمايز بالطابع الزمني
      // والاسم، وتوليدُ خمسٍ مموَّهة يبطئ الاختبار بلا فائدة.
      final one = _photoPng();
      final raws = [for (var i = 0; i < 5; i++) ('p$i.png', one)];
      final rawTotal = raws.fold<int>(0, (s, e) => s + e.$2.length);

      // حصةٌ **أصغر من مجموع الخام** وأكبر بكثير من مجموع المضغوط: تحت
      // الحساب القديم تُرفض صورٌ، وتحت الجديد تدخل الخمس.
      // القيادة عبر المتحكم: زرُّ الرفع يفتح ورقة اختيار المصدر أولاً،
      // والمقصود هنا مسارُ الإدخال المشترك نفسه (`_ingestBytes`) الذي
      // تسلكه الورقةُ والكاميرا الداخلية معاً.
      final controller = XraySectionController();
      final c = await mount(tester,
          batch: raws, controller: controller, quotaBytes: rawTotal ~/ 2);
      await controller.addCaptured(raws);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await settle(tester);

      expect(keysOf(c), hasLength(5),
          reason: 'الخمس دخلت — الحصة تسعها بعد الضغط');
      expect(find.byKey(const Key('storage-full-dialog')), findsNothing,
          reason: 'لا حوار امتلاءٍ كاذب');

      final meter = c.read(storageMeterProvider);
      expect(meter.usedBytes, lessThan(rawTotal ~/ 2),
          reason: 'المحسوب هو المخزَّن لا الخام');
    });

    testWidgets('حصةٌ ضيقة فعلاً: ما لا يسعه يُرفض ولا يترك أثراً',
        (tester) async {
      final src = _photoPng();
      final raws = [for (var i = 0; i < 3; i++) ('q$i.png', src)];

      // نقيس حجم الصورة المضغوطة من **الحاوية الحيّة نفسها** (لا حاويةَ
      // مسبارٍ ثانية على القاعدة ذاتها — تتنازعان عليها فتعلّق)، ثم
      // نضيّق الحصة بمقدارٍ لا يسع صورةً ثانية.
      final controller = XraySectionController();
      final c = await mount(tester, batch: raws, controller: controller);
      await controller.addCaptured([raws.first]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await settle(tester);

      // المقياس يحصي **المرفوع** لا المُدخَل، ولا خط أنابيب هنا — فنقرأ
      // الحجم من الخزنة ونسجّله كما يسجّله خط الأنابيب بعد رفعٍ ناجح.
      final meter = c.read(storageMeterProvider);
      final store = c.read(xrayStoreProvider);
      expect(keysOf(c), hasLength(1));
      final firstKey = keysOf(c).single;
      final one = store.fileBytes(firstKey)!.length;
      expect(one, greaterThan(0));
      meter.addUpload(firstKey, one);
      expect(meter.usedBytes, one);

      c.read(localDbProvider).execute(
          "INSERT OR REPLACE INTO metadata(key,value,updated_at) "
          "VALUES ('xray.storage.quota_bytes',?,datetime('now'))",
          ['${one + (one ~/ 2)}']);

      // صورتان أخريان: لا تسعهما النصفُ الباقي ⇒ تُرفضان معاً.
      // **لا ننتظر النداء**: الرفضُ يفتح حوار «التخزين ممتلئ» والمسار
      // ينتظر إغلاقه — فانتظارُه هنا تعليقٌ أبدي.
      final pending = controller.addCaptured(raws.sublist(1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byKey(const Key('storage-full-dialog')), findsOneWidget,
          reason: 'يُصارح بأن بعض الدفعة رُفض — لا رفضٌ صامت');
      expect(find.textContaining('تعذّر قبول 2'), findsOneWidget,
          reason: 'العدد المرفوض معلَنٌ بدقة');
      await tester.tap(find.text('حسناً'));
      await tester.pumpAndSettle();
      await pending;
      await settle(tester);

      expect(keysOf(c), hasLength(1), reason: 'لم يدخل ما لا تسعه الحصة');
      expect(meter.usedBytes, one,
          reason: 'التراجع كامل — لا بايت من المرفوضتين');
      expect(meter.usedBytes, lessThanOrEqualTo(meter.quotaBytes));
      // ولا ملفَّ يتيماً في الخزنة: الملف الوحيد الباقي هو المقبول.
      expect(store.fileBytes(firstKey), isNotNull);
      expect(meter.fileCount, 1,
          reason: 'المرفوضتان حُذفتا من الخزنة لا تُركتا يتيمتين');
    });

    testWidgets('حذفٌ ثم مغادرة الشاشة داخل نافذة التراجع: يُنفَّذ لا يُلغى',
        (tester) async {
      final c = await mount(tester, batch: const [], seedImages: 1);
      final before = c.read(storageMeterProvider).usedBytes;
      expect(before, greaterThan(0));
      expect(keysOf(c), hasLength(1));

      await tester.tap(find.byKey(const Key('xray-seg-details')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('xray-more-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('xray-del-btn-0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('سيُحذف بعد 3 ثوانٍ'), findsOneWidget);
      expect(keysOf(c), hasLength(1), reason: 'مؤجَّل بعد');

      // المستخدم يغادر البطاقة قبل انقضاء الثواني الثلاث ⇒ نزعُ الودجت.
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: const MaterialApp(home: Scaffold(body: SizedBox.shrink())),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(keysOf(c), isEmpty,
          reason: 'الخروج ليس تراجعاً — الحذف نُفِّذ');
      expect(c.read(storageMeterProvider).usedBytes, 0,
          reason: 'المساحة تحرّرت فعلاً (جواب سؤال المالك)');
      expect(pendingDeletes(c.read(localDbProvider)), hasLength(1),
          reason: 'كائن R2 مصفوفٌ للحذف لا منسيّ');
    });

    testWidgets('زر «تراجع» يبقى تراجعاً: لا حذف ولا نقص مساحة',
        (tester) async {
      final c = await mount(tester, batch: const [], seedImages: 1);
      final before = c.read(storageMeterProvider).usedBytes;

      await tester.tap(find.byKey(const Key('xray-seg-details')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('xray-more-0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('xray-del-btn-0')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 200));

      await tester.tap(find.text('تراجع'));
      await tester.pump(const Duration(seconds: 4));

      expect(keysOf(c), hasLength(1), reason: 'التراجع أُلغي الحذف');
      expect(c.read(storageMeterProvider).usedBytes, before);
      expect(pendingDeletes(c.read(localDbProvider)), isEmpty);
    });
  });
}
