/// اختبارات م276/هـ — إدخالُ صور الأشعة **ينجو من الخروج من الشاشة**.
///
/// ## البلاغ
///
/// «عند رفع صور ولحظة اختيار موافق يبدأ التطبيق برفعهم لو كنت بملف
/// المريض… لكن بمجرد الخروج يتوقف رفع الصور، برجع ما بلاقي ولا صورة
/// مرفوعة. لازم بمجرد اختيار الصور من الهاتف — حتى لو أغلقت التطبيق
/// ورجعت دخلت — يرجع يرفعهم».
///
/// ## الجذرُ: العملُ كان يعيش في عمر الشاشة
///
/// `_ingestBytes` كانت دالّةَ `State` وفيها ثلاثةُ حرّاسِ `mounted`.
/// أخطرُها **الأوّل**: بعد تحديث الحصّة من الخادم — فمن خرج أثناء نداءِ
/// الشبكة أُلغيت دفعتُه **قبل إدخال صورةٍ واحدة**، وهو تفسيرُ «ما بلاقي
/// ولا صورة» حرفياً. والثاني `setState` بعد `dispose` داخل `_writeConfig`:
/// يرمي فيقطع الدالّةَ **قبل** `drainUploads()`.
///
/// ## وما يُثبَت هنا
///
/// أقوى برهانٍ ممكن: تُنادى الدالّةُ **بلا شاشةٍ أصلاً** — لا `State` ولا
/// `BuildContext` ولا شجرةَ ودجات. فإن أتمّت عملَها في هذه البيئة، فخروجُ
/// المستخدم لا يعنيها بالتعريف. ثم يُحرَس أنّ الشاشةَ لا تُعيد الحرّاسَ.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_ingest.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_store.dart'
    show xrayGalleryKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

/// صورةُ PNG صالحةٌ صغيرةٌ (1×1) — بايتاتٌ حقيقيةٌ يقبلها فاكُّ الترميز.
final Uint8List _png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m276x_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  ProviderContainer container() => ProviderContainer(overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ]);

  group('م276/هـ — 🔴 العملُ يتمّ بلا شاشةٍ إطلاقاً', () {
    test('🔴 دفعةٌ كاملةٌ تُدخَل وتُسجَّل بلا `State` ولا `BuildContext`', () async {
      final c = container();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      var pulses = 0;

      final out = await ingestXrayBatch(
        store: c.read(xrayStoreProvider),
        repos: repos,
        meter: c.read(storageMeterProvider),
        sync: c.read(syncContextProvider),
        pipeline: c.read(xrayPipelineProvider), // null محلياً — لا سحابة
        config: Map<String, Object?>.from(c.read(appConfigProvider)),
        patientName: 'سعاد',
        phone: '0911',
        picked: [('a.png', _png), ('b.png', _png)],
        onConfigChanged: () => pulses++,
      );

      expect(out.ingested, 2,
          reason: 'الدفعةُ لم تكتمل في بيئةٍ لا شاشةَ فيها ⇒ العملُ ما زال '
              'معلّقاً بعمر الشاشة');
      expect(out.failed, 0);
      expect(out.quotaBlocked, isFalse);
      expect(pulses, 1, reason: 'نبضةُ الواجهة تُطلق مرةً بعد الكتابة');

      // ولا يكفي أن تعود الأرقامُ صحيحةً: الأثرُ يجب أن يكون **في القاعدة**.
      expect(repos.xrays.getAll(), hasLength(2),
          reason: 'صفوفٌ لم تُكتب ⇒ لا شيءَ يُرفع لاحقاً');
    });

    test('🔴 وكلُّ صفٍّ مختومٌ `pending` — وهذا ما ينجو من إغلاق التطبيق', () async {
      final c = container();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      await ingestXrayBatch(
        store: c.read(xrayStoreProvider),
        repos: repos,
        meter: c.read(storageMeterProvider),
        sync: c.read(syncContextProvider),
        pipeline: c.read(xrayPipelineProvider),
        config: Map<String, Object?>.from(c.read(appConfigProvider)),
        patientName: 'سعاد',
        picked: [('a.png', _png)],
      );
      // العلامةُ الدائمةُ في القاعدة هي عقدُ «حتى لو أغلقت التطبيق»:
      // محفّزاتُ الطابور الأربعةُ تلتقطها بعد الإقلاع.
      expect(repos.xrays.getPendingUploads(), hasLength(1),
          reason: 'بلا علامةٍ دائمةٍ لا يعرف الطابورُ بعد الإقلاع ما يرفعه');
    });

    test('والمعرضُ يعرفها عند العودة (سطلُ الهوية كُتب)', () async {
      final c = container();
      addTearDown(c.dispose);
      final repos = c.read(reposProvider);
      await ingestXrayBatch(
        store: c.read(xrayStoreProvider),
        repos: repos,
        meter: c.read(storageMeterProvider),
        sync: c.read(syncContextProvider),
        pipeline: c.read(xrayPipelineProvider),
        config: Map<String, Object?>.from(c.read(appConfigProvider)),
        patientName: 'سعاد',
        phone: '0911',
        picked: [('a.png', _png)],
      );
      // 🔴 الإدخالُ بلا كتابةِ المعرض = صورةٌ في القاعدة لا يراها أحد،
      // وهو بالضبط شعورُ المالك «برجع ما بلاقي ولا صورة».
      final cfg = repos.settings.assembledConfig();
      final px = cfg['patientXrays'];
      expect(px, isA<Map>());
      final bucket = xrayGalleryKey('سعاد', phone: '0911');
      expect((px! as Map)[bucket], hasLength(1),
          reason: 'سطلُ المريض فارغٌ ⇒ الصورةُ مكتوبةٌ وغيرُ مرئية');
    });

    test('🔴 ودفعةٌ فارغةٌ لا تكتب ولا تنبض', () async {
      final c = container();
      addTearDown(c.dispose);
      var pulses = 0;
      final out = await ingestXrayBatch(
        store: c.read(xrayStoreProvider),
        repos: c.read(reposProvider),
        meter: c.read(storageMeterProvider),
        sync: c.read(syncContextProvider),
        pipeline: c.read(xrayPipelineProvider),
        config: Map<String, Object?>.from(c.read(appConfigProvider)),
        patientName: 'سعاد',
        picked: const [],
        onConfigChanged: () => pulses++,
      );
      expect(out.ingested, 0);
      expect(pulses, 0, reason: 'كتابةُ إعداداتٍ بلا سببٍ تُحدث تزامناً فارغاً');
      expect(c.read(reposProvider).xrays.getAll(), isEmpty);
    });

    test('🔴 ونبضةٌ رامية لا تُسقط دفعةً مكتملة', () async {
      // من خرج من الشاشة قد يجعل المُشعِرَ يرمي. والعملُ تمّ قبلها —
      // فإسقاطُه بسببها هو **العطلُ الأصليُّ نفسُه** بلبوسٍ جديد.
      final c = container();
      addTearDown(c.dispose);
      final out = await ingestXrayBatch(
        store: c.read(xrayStoreProvider),
        repos: c.read(reposProvider),
        meter: c.read(storageMeterProvider),
        sync: c.read(syncContextProvider),
        pipeline: c.read(xrayPipelineProvider),
        config: Map<String, Object?>.from(c.read(appConfigProvider)),
        patientName: 'سعاد',
        picked: [('a.png', _png)],
        onConfigChanged: () => throw StateError('شاشةٌ ميتة'),
      );
      expect(out.ingested, 1);
      expect(c.read(reposProvider).xrays.getPendingUploads(), hasLength(1));
    });
  });

  group('م276/هـ — 🔴 حرّاسٌ: لا تعود الحياةُ إلى عمر الشاشة', () {
    const sec = 'lib/features/xrays/xray_section.dart';
    const ing = 'lib/features/xrays/xray_ingest.dart';

    test('🔴 دالّةُ العمل لا تعرف الشاشةَ أصلاً', () {
      final live = liveCode(ing);
      for (final t in ['mounted', 'BuildContext', 'setState', 'ref.read']) {
        expect(live.contains(t), isFalse,
            reason: 'تسرّب «$t» إلى مسار العمل ⇒ عاد الخروجُ يُلغي الرفع');
      }
    });

    test('🔴 والشاشةُ تلتقط أدواتِها قبل أوّل `await`', () {
      final live = liveCode(sec);
      final i = live.indexOf('Future<void> _ingestBytes');
      final body = live.substring(i, live.indexOf('Future<void> _showStorage'));
      final iRead = body.lastIndexOf('ref.read(');
      final iAwait = body.indexOf('await ');
      expect(iRead >= 0 && iAwait >= 0, isTrue);
      expect(iRead, lessThan(iAwait),
          reason: 'قراءةُ مزوّدٍ **بعد** انتظارٍ تعني قراءةً من `ref` قد '
              'تكون ماتت — وهي طريقٌ أخرى لنفس العطل');
    });

    test('🔴 ولا حارسَ `mounted` بين البدءِ ونداءِ العمل', () {
      final live = liveCode(sec);
      final i = live.indexOf('Future<void> _ingestBytes');
      final j = live.indexOf('await ingestXrayBatch(', i);
      expect(j > i, isTrue, reason: 'الشاشةُ لا تنادي مسارَ العمل الجديد');
      final head = live.substring(i, j);
      // حارسٌ واحدٌ مسموحٌ عند المدخل (قبل أيِّ عمل) — لا أكثر.
      expect('!mounted'.allMatches(head).length, 1,
          reason: 'حارسٌ إضافيٌّ قبل العمل = دفعةٌ تُلغى بالخروج');
      expect(head.contains('refreshQuota'), isFalse,
          reason: 'نداءُ الحصّة عاد إلى الشاشة ⇒ عاد الخروجُ أثناءه قاتلاً');
    });

    test('و`mounted` بعد العمل مسموحةٌ — فالسؤالُ عن العرض لا العمل', () {
      final live = liveCode(sec);
      final j = live.indexOf('await ingestXrayBatch(');
      final tail = live.substring(j, live.indexOf('Future<void> _showStorage'));
      expect(tail.contains('if (!mounted) return;'), isTrue,
          reason: 'بلا حارسٍ بعد العمل تُرمى أخطاءُ `setState` على شاشةٍ ميتة');
    });

    test('🔴 ومسارُ الإدخال واحدٌ للمنصّتين (§17-٣)', () {
      var callers = 0;
      for (final f in Directory('lib')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))) {
        if (f.path.endsWith('xray_ingest.dart')) continue;
        if (f.readAsStringSync().contains('ingestXrayBatch(')) callers++;
      }
      expect(callers, 1,
          reason: 'نسختان من مسار الإدخال تتباعدان — وقد أُصلحت واحدةٌ '
              'وبقيت الأخرى مراراً في هذا المشروع');
    });
  });
}
