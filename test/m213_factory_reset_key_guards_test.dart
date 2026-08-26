/// م213 — الشاشةُ الخضراء نجت من علاج م211: البعثُ أثناء المسح لا بعده.
///
///  **البلاغ (بصورة):** المالكُ على نسخة م211 (التطبيقُ يُغلق عند الخروج
///  كما صُمّم) — والإقلاعُ التالي أظهر «تعذّر فتح قاعدة البيانات» مجدداً.
///
///  **الجذرُ الأعمق:** علاجُ م211 (logout قبل المسح ثم exit فوري) عالج
///  نقطةَ بعثٍ واحدة وترك الفئة: بين إبطال `localDbProvider` (خطوة ٢ من
///  المسح) وحذفِ المفتاح (الخطوة الأخيرة) تجري awaits تُضخّ خلالها
///  إطاراتُ واجهةٍ انقلبت حالتُها بالخروج — وأيُّ ودجةٍ تراقب المزوّدَ
///  تعيد إنشاءه فتُخلق قاعدةٌ مشفرةٌ **جديدة** بمفتاحٍ يُحذف بعد لحظات.
///  (اختبارُ «يُبقي الإعدادات العامة» القديم نفسُه كان يعيد فتح القاعدة
///  بعد المسح — البعثُ موثَّقٌ حتى في اختباراتنا.)
///
///  **الحراسُ الثلاثة:**
///   ١) مفتاحُ إطفاء: أثناء المسح أي بعثٍ يفتح قاعدةً في الذاكرة — صفرُ
///      ملفاتٍ على القرص.
///   ٢) ثابتُ المفتاح: لا يُحذف المفتاحُ ما دام على القرص أثرٌ مشفر —
///      الشاشةُ مستحيلةٌ منطقياً أياً كان مصدرُ الملف.
///   ٣) بصمةُ مسحٍ مكتمل: تُكتب قبل حذف المفتاح وتُستهلك في أول إقلاع؛
///      ملفٌ مشفر + مفتاحٌ مفقود + بصمة = خردةُ بعثٍ تُنظَّف بصمتاً
///      ويُقلع نظيفاً. وبلا بصمةٍ لا يُحذف ملفٌ أبداً (قاعدة المالك).
library;

import 'dart:io';
import 'dart:math';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/db_boot.dart';
import 'package:dental_clinic_flutter/data/db/db_key.dart';
import 'package:dental_clinic_flutter/features/desktop/security/factory_reset.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'staff_test_session.dart' show staffAdminSession;

/// يكتب ملفاً «مشفَّراً» (بايتات لا تبدأ برأس SQLite السادة —
/// `classifyDb` يصنّفه encrypted كما يصنّف خردةَ البعث الحقيقية).
void writeEncryptedGarbage(String path) {
  final rng = Random(7);
  File(path).writeAsBytesSync(
      List<int>.generate(4096, (_) => rng.nextInt(256)));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m213_');
    dbFactoryResetInProgress = false;
  });
  tearDown(() {
    dbFactoryResetInProgress = false;
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String dbPath() => p.join(tmp.path, kDbFileName);
  File marker() => File(p.join(tmp.path, kFactoryResetMarkerFile));

  group('م213/١ — الشفاء الذاتي في الإقلاع (prepareDatabase)', () {
    test('خردةُ بعث (ملف مشفر + مفتاح مفقود + بصمة) تُنظَّف ويُقلع نظيفاً',
        () async {
      writeEncryptedGarbage(dbPath());
      marker().writeAsStringSync('{"at":"t","v":1}');
      final store = MemoryDbKeyStore(); // فارغ = المفتاح حُذف في المسح

      final r = await prepareDatabase(
          supportDir: tmp.path, keyStore: store, isWindows: false);

      expect(r.status, DbBootStatus.ready,
          reason: 'لا شاشةَ قفلٍ — تنصيبٌ أولُ نظيف');
      expect(r.canOpen, isTrue);
      expect(File(dbPath()).existsSync(), isFalse,
          reason: 'الخردةُ حُذفت (وُلدت بعد مسحٍ مكتمل — لا بيانات فيها)');
      expect(marker().existsSync(), isFalse, reason: 'البصمةُ استُهلكت');
      expect(await store.read(), isNotNull,
          reason: 'مفتاحٌ جديد وُلّد لبدايةٍ نظيفة');
    });

    test('بلا بصمة: السلوكُ الحامي كما هو — لا حذفَ ولا مفتاحَ بديلاً',
        () async {
      writeEncryptedGarbage(dbPath());
      final store = MemoryDbKeyStore();

      final r = await prepareDatabase(
          supportDir: tmp.path, keyStore: store, isWindows: false);

      expect(r.status, DbBootStatus.keyMissing,
          reason: 'ملفٌ مشفر بلا بصمةٍ قد يحمل بيانات — يُحمى لا يُحذف');
      expect(File(dbPath()).existsSync(), isTrue,
          reason: 'قاعدةُ المالك: لا حذفَ بياناتٍ مهما بدا الملفُ مشبوهاً');
      expect(await store.read(), isNull,
          reason: 'ولا يُولَّد مفتاحٌ يدهس فرصةَ الاسترداد');
    });

    test('بصمةٌ مع مفتاحٍ سليم: تُستهلك بصمتاً والبياناتُ لا تُمَس',
        () async {
      // مسحٌ اكتمل ثم أُلغي الإقلاعُ التالي قبل أن يستهلك البصمة، ثم
      // سجّل المستخدمُ دخولاً وعاد لبياناته — البصمةُ البائتة يجب ألا
      // تحذف شيئاً ما دام المفتاحُ موجوداً.
      writeEncryptedGarbage(dbPath());
      marker().writeAsStringSync('{"at":"t","v":1}');
      final store = MemoryDbKeyStore();
      await store.write(generateDbKey());

      final r = await prepareDatabase(
          supportDir: tmp.path, keyStore: store, isWindows: false);

      expect(r.status, DbBootStatus.ready);
      expect(File(dbPath()).existsSync(), isTrue,
          reason: 'المفتاحُ موجود ⇒ الملفُ يُفتح لا يُحذف');
      expect(marker().existsSync(), isFalse,
          reason: 'البصمةُ تُستهلك دائماً فلا تعيش لإقلاعٍ قد يكون فقدُ '
              'المفتاح فيه حقيقياً فوق بياناتٍ حقيقية');
    });

    test('بصمةٌ بلا أي ملفٍ مشفر: تُستهلك ويُقلع عادياً', () async {
      marker().writeAsStringSync('{"at":"t","v":1}');
      final store = MemoryDbKeyStore();

      final r = await prepareDatabase(
          supportDir: tmp.path, keyStore: store, isWindows: false);

      expect(r.status, DbBootStatus.ready);
      expect(marker().existsSync(), isFalse);
    });
  });

  group('م213/٢ — المسحُ المصنعي: الإطفاءُ والثابتُ والبصمة', () {
    Future<(MemoryDbKeyStore, ProviderContainer, List<FactoryResetReport>)>
        pumpHarness(WidgetTester tester) async {
      final keyStore = MemoryDbKeyStore();
      await keyStore.write(generateDbKey());
      final sink = <FactoryResetReport>[];
      await tester.pumpWidget(ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
          dbKeyStoreProvider.overrideWithValue(keyStore),
        ],
        child: MaterialApp(
          home: Consumer(builder: (context, ref, _) {
            return Scaffold(
              body: ElevatedButton(
                key: const Key('do-reset'),
                onPressed: () async =>
                    sink.add(await runFactoryReset(ref)),
                child: const Text('reset'),
              ),
            );
          }),
        ),
      ));
      await tester.pump();
      final ctx = tester.element(find.byKey(const Key('do-reset')));
      return (keyStore, ProviderScope.containerOf(ctx), sink);
    }

    testWidgets('البعثُ بعد المسح يفتح في الذاكرة — لا ملفَ خردةٍ على القرص',
        (tester) async {
      final (_, container, sink) = await pumpHarness(tester);
      // أنشئ القاعدةَ الحقيقية أولاً (كما في جهازٍ مستعمَل).
      container.read(localDbProvider);
      expect(File(dbPath()).existsSync(), isTrue);

      await tester.tap(find.byKey(const Key('do-reset')));
      await tester.pumpAndSettle();
      expect(sink.single.keyDeleted, isTrue);

      // هذا هو سيناريو الشاشة الخضراء حرفياً: قراءةُ المزوّد بعد الإبطال
      // (كانت تُنشئ ملفاً مشفراً بمفتاحٍ محذوف — قِيس على جهاز المالك).
      final resurrected = container.read(localDbProvider);
      resurrected.query('SELECT COUNT(*) c FROM patients');
      expect(File(dbPath()).existsSync(), isFalse,
          reason: 'مفتاحُ الإطفاء مرفوع ⇒ البعثُ في الذاكرة، القرصُ نظيف');
      expect(dbFactoryResetInProgress, isTrue);
    });

    testWidgets('مسحٌ نظيف: البصمةُ تُكتب قبل حذف المفتاح والمفتاحُ يُحذف',
        (tester) async {
      final (keyStore, container, sink) = await pumpHarness(tester);
      container.read(localDbProvider);

      await tester.tap(find.byKey(const Key('do-reset')));
      await tester.pumpAndSettle();

      expect(sink.single.keyDeleted, isTrue);
      expect(await keyStore.read(), isNull);
      expect(marker().existsSync(), isTrue,
          reason: 'بصمةُ الاكتمال على القرص — عدّةُ الشفاء الذاتي');
    });

    testWidgets('الثابت: بقايا بموضع القاعدة ⇒ المفتاحُ يُحتفظ به ولا بصمة',
        (tester) async {
      final (keyStore, container, sink) = await pumpHarness(tester);
      container.read(localDbProvider);
      expect(File(dbPath()).existsSync(), isTrue);

      // نظيرُ «ملفٌ عاند الحذف» الحتميُّ عبر المنصات: كيانٌ بموضعٍ من
      // مواضع القاعدة (‎-journal‎) لا يمسّه حذفُ الملفات (ليس recursive
      // عمداً)، فيبلغ فحصُ الثوابت وعلى القرص أثرٌ بالاسم. (منعُ unlink
      // بالأذونات غيرُ موثوقٍ هنا: الحاوية تملك DAC_OVERRIDE — قِيس أن
      // chmod 555 لا يمنع الحذف.)
      final squatter = Directory('${dbPath()}-journal')..createSync();
      File(p.join(squatter.path, 'x')).writeAsStringSync('x');

      await tester.tap(find.byKey(const Key('do-reset')));
      await tester.pumpAndSettle();

      final r = sink.single;
      expect(
          FileSystemEntity.typeSync('${dbPath()}-journal') !=
              FileSystemEntityType.notFound,
          isTrue,
          reason: 'نظيرٌ صادق: الأثرُ باقٍ بموضعٍ من مواضع القاعدة فعلاً');
      expect(r.keyDeleted, isFalse,
          reason: 'أثرٌ باقٍ على القرص ⇒ لا حذفَ للمفتاح — الإقلاعُ '
              'التالي يفتح البيانات بدل شاشة القفل');
      expect(await keyStore.read(), isNotNull);
      expect(marker().existsSync(), isFalse,
          reason: 'لا بصمةَ اكتمالٍ لمسحٍ لم يكتمل');
      expect(r.clean, isFalse, reason: 'العطلُ مُبلَّغٌ لا مبلوع');
    });
  });
}
