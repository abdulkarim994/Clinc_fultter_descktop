/// م352 — 🔴 **مستكشفُ صور الأشعة — وإخفاءُ الأشعة كلياً حين تُوقَف**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «في حال إطفاء صور الأشعة من لوحة التحكم حتى هي لازم تختفي تماماً من التطبيق
/// … أضف وظيفةً للدخول على كامل صور الأشعة: مجلداتٌ أنيقة (المجلد باسم ملف
/// المريض) شبيهةٌ بويندوز 11 … قائمةٌ أو مصغّرات + تفاصيل … الحذفُ الحقيقيُّ
/// مع شريط المساحة … حذفُ المجلد كاملاً أو مشاركتُه zip … الكمبيوتر والهاتف».
///
/// ## القياسُ قبل التغيير
///
/// * بطاقةُ «حصة تخزين صور الأشعة» وشارتا «صور بانتظار الرفع» بقيت ظاهرةً بعد
///   م348 حين تُوقَف الأشعة (لقطة المالك).
/// * لا عرضَ لكل صور الحساب؛ ومنطقُ الحذف الكامل يعيش في `xray_section.dart`
///   وحدَه.
///
/// ## ما يحرسه هذا الملف
///
/// §أ النموذجُ النقيّ: مجلدٌ لكل سطل، الأعدادُ والأحجامُ والترتيبُ والبحث.
/// §ب zip حقيقيٌّ يُفكّ ويحوي الصورَ بأسمائها.
/// §ج الهاتف: مجلداتٌ ← تبديلُ العرض ← فتحُ مجلد ← حذفُ صورةٍ يصل الإعداداتَ
///    والخزنةَ والحصة (والإلغاءُ لا يحذف) ← حذفُ المجلد كاملاً.
/// §د المكتب: نافذةٌ واسعة، قائمةُ تفاصيلٍ افتراضياً، وقائمةُ زرٍّ أيمن.
/// §هـ حرّاسُ مصدر: بطاقةُ الحصة وشارتا الرفع تتبع `xrayAllowedProvider`،
///    والقسمُ والمستكشفُ يحذفان بالدالة المشتركة نفسِها.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZipDecoder;
import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/repositories/patients_repository.dart'
    show patientKeyFor;
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_explorer_model.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_explorer_screen.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'staff_test_session.dart' show staffAdminSession;

const kA = 'xray/u/سالم/1000_a.jpg';
const kB = 'xray/u/سالم/2000_b.jpg';
const kC = 'xray/u/هند/3000_c.jpg';

Map<String, Object?> _cfg() => {
  'centerName': 'مركز الاختبار',
  'clinics': ['ع1'],
  'services': ['حشو'],
  'payments': ['كاش'],
  'patientXrays': {
    'سالم|0911': [kA, kB],
    'هند': [kC],
    'فارغ': <String>[],
  },
  'xrayMeta': {
    kA: {'name': 'بانوراما', 'createdAt': 1_700_000_000_000, 'clinic': 'ع1'},
    kB: {'name': 'ذروية', 'createdAt': 1_700_100_000_000, 'clinic': 'ع1'},
    kC: {'name': '', 'createdAt': 1_600_000_000_000, 'clinic': 'ع1'},
  },
};

// م354 — مجلداتُ المرضى تُفتح داخل مجلد العيادة، ومفتاحُها معرّفُ المريض.
final fSalem = Key('xe-folder-${patientKeyFor(name: 'سالم', phone: '0911')}');
final fHind = Key('xe-folder-${patientKeyFor(name: 'هند', phone: '')}');

Uint8List _png() => Uint8List.fromList(
  img.encodePng(img.Image(width: 8, height: 8)..clear(img.ColorRgb8(200, 30, 30))),
);

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('م352/أ — النموذجُ النقيّ', () {
    final sizes = {kA: 1000, kB: 3000, kC: 0};
    test('🔴 مجلدٌ لكلِّ سطلٍ غيرِ فارغ، بالاسم والهاتف والعدد والحجم', () {
      final f = buildXrayFolders(_cfg(), (k) => sizes[k] ?? 0);
      expect(f.map((x) => x.bucket), containsAll(['سالم|0911', 'هند']));
      expect(f.any((x) => x.bucket == 'فارغ'), isFalse, reason: 'لا مجلداتَ فارغة');
      final salem = f.firstWhere((x) => x.bucket == 'سالم|0911');
      expect(salem.name, 'سالم');
      expect(salem.phone, '0911');
      expect(salem.count, 2);
      expect(salem.bytes, 4000);
      expect(salem.items.first.key, kB, reason: 'الأحدثُ أولاً داخل المجلد');
      final hind = f.firstWhere((x) => x.bucket == 'هند');
      expect(hind.phone, '');
      expect(hind.subtitle, 'بلا هاتف');
      expect(hind.items.single.displayName, 'أشعة', reason: 'اسمٌ فارغ ⇒ «أشعة»');
      expect(hind.unsized, 1);
    });

    test('الترتيبُ والبحث', () {
      final f = buildXrayFolders(_cfg(), (k) => sizes[k] ?? 0);
      expect(sortFolders(f, XraySort.newest).first.name, 'سالم');
      expect(sortFolders(f, XraySort.name).first.name, 'سالم');
      expect(sortFolders(f, XraySort.size).first.name, 'سالم');
      expect(sortFolders(f, XraySort.count).last.name, 'هند');
      expect(searchFolders(f, '0911').single.name, 'سالم', reason: 'بحثٌ بالهاتف');
      expect(searchFolders(f, 'هن').single.name, 'هند');
      expect(searchFolders(f, ''), hasLength(2));
    });

    test('أسماءُ الملفات آمنةٌ وفريدة', () {
      final it = XrayItem(key: kA, name: 'a/b:c*?', createdAt: 0, clinic: '', bytes: 1);
      expect(xrayZipEntryName(it, 0), '01_a-b-c--.jpg');
      expect(splitBucket('اسم|123'), ('اسم', '123'));
      expect(splitBucket('اسم'), ('اسم', ''));
      expect(xrayDateLabel(0), '');
    });
  });

  group('م352/ب — zip حقيقيّ', () {
    test('🔴 يُفكّ ويحوي المدخلات بأسمائها وبايتاتها', () {
      final png = _png();
      final zip = buildXrayZip([('01_بانوراما.jpg', png), ('02_ذروية.jpg', png)]);
      final dec = ZipDecoder().decodeBytes(zip);
      expect(dec.files.map((f) => f.name), ['01_بانوراما.jpg', '02_ذروية.jpg']);
      expect(dec.files.first.size, png.length);
    });
  });

  group('م352/ج — الهاتف', () {
    late Directory tmp;
    late ProviderContainer probe;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m352_'));
    tearDown(() {
      debugForceDesktopUi = null;
      probe.dispose();
      tmp.deleteSync(recursive: true);
    });

    List<Override> ov() => [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ];

    Future<void> seed() async {
      final s = ProviderContainer(overrides: ov());
      final auth = s.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      s.read(reposProvider).settings.set('app.config', _cfg());
      // م354 — الشجرةُ تُقرأ من جدول xrays: صفٌّ لكل صورة داخل عيادة ع1.
      final repos = s.read(reposProvider);
      repos.xrays.addXray('سالم', kA, clinic: 'ع1', phone: '0911', bytes: 1000);
      repos.xrays.addXray('سالم', kB, clinic: 'ع1', phone: '0911', bytes: 3000);
      repos.xrays.addXray('هند', kC, clinic: 'ع1', bytes: 500);
      s.read(localDbProvider).execute(
        'INSERT OR REPLACE INTO patients (id, name, phone, patient_id, _deleted) VALUES (?,?,?,?,0)',
        ['p-salem', 'سالم', '0911', patientKeyFor(name: 'سالم', phone: '0911')],
      );
      final store = s.read(xrayStoreProvider);
      final meter = s.read(storageMeterProvider);
      final png = _png();
      for (final (k, size) in [(kA, 1000), (kB, 3000), (kC, 500)]) {
        store.writeFileBytes(k, png);
        store.writeThumbBytes(k, png);
        meter.addUpload(k, size);
      }
      s.dispose();
      probe = ProviderContainer(overrides: ov());
    }

    /// م354 — الجذرُ مجلداتُ العيادات؛ مجلداتُ المرضى داخل «ع1».
    Future<void> enterClinic(WidgetTester t) async {
      expect(find.byKey(const Key('xe-clinic-ع1')), findsOneWidget);
      await t.tap(find.byKey(const Key('xe-clinic-ع1')));
      await t.pumpAndSettle();
    }

    Future<void> pumpExplorer(WidgetTester t, {bool desktop = false}) async {
      debugForceDesktopUi = desktop;
      t.view.physicalSize = desktop ? const Size(1500, 950) : const Size(420, 1200);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        ProviderScope(
          overrides: ov(),
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: XrayExplorerScreen(),
            ),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
    }

    // 🔴 حاويةٌ جديدةٌ لكلِّ قراءة (درسُ م345): مخبأُ الإعدادات في اتصالٍ ثانٍ
    //    مطبوعٌ بـtotal_changes() لاتصاله هو، فلا يرى كتابةَ اتصال التطبيق بعد
    //    أوّل قراءة. شأنُ الفحص لا التطبيق.
    T fresh<T>(T Function(ProviderContainer c) read) {
      final c = ProviderContainer(overrides: ov());
      try {
        return read(c);
      } finally {
        c.dispose();
      }
    }

    // م355/ج — المعرضُ في جدول xrays: الحذفُ شاهدةٌ على الصف (لا إعدادات).
    Object? rowOf(String key) =>
        fresh((c) => c.read(reposProvider).xrays.getById(key));

    testWidgets('🔴 المجلداتُ بأسماء المرضى، وشريطُ المساحة، وتبديلُ العرض والبحث',
        (t) async {
      await seed();
      await pumpExplorer(t);
      expect(find.byKey(const Key('xe-storage-bar')), findsOneWidget);
      expect(find.byKey(const Key('xe-clinic-grid')), findsOneWidget, reason: 'الهاتفُ يبدأ بالمصغّرات');
      await enterClinic(t);
      expect(find.byKey(const Key('xe-grid')), findsOneWidget);
      expect(find.byKey(fSalem), findsOneWidget, reason: '🔴 لا مجلدَ لملف المريض');
      expect(find.byKey(fHind), findsOneWidget);
      expect(find.byKey(const Key('xe-folder-فارغ')), findsNothing);
      expect(find.textContaining('2 صورة'), findsWidgets);

      await t.tap(find.byKey(const Key('xe-view-toggle')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-list')), findsOneWidget);
      expect(find.byKey(const Key('xe-list-header')), findsOneWidget,
          reason: 'قائمةُ التفاصيل برؤوس أعمدةٍ كما في ويندوز');

      await t.tap(find.byKey(const Key('xe-search-toggle')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('xe-search')), 'هند');
      await t.pumpAndSettle();
      expect(find.byKey(fHind), findsOneWidget);
      expect(find.byKey(fSalem), findsNothing);
    });

    testWidgets('🔴 حذفُ صورةٍ من المجلد يصل الإعداداتَ والخزنةَ والحصة — والإلغاءُ لا يحذف',
        (t) async {
      await seed();
      await pumpExplorer(t);
      await enterClinic(t);
      await t.tap(find.byKey(fSalem));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-title')), findsOneWidget);
      expect(find.text('سالم'), findsWidgets);
      // مصغّراتٌ داخل المجلد ⇒ قائمة (لزرّ الحذف الصفّي).
      await t.tap(find.byKey(const Key('xe-view-toggle')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-item-$kA')), findsOneWidget);
      expect(find.byKey(const Key('xe-item-$kB')), findsOneWidget);

      // إلغاء ⇒ لا حذف.
      await t.tap(find.byKey(const Key('xe-item-delete-$kA')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-confirm-delete')), findsOneWidget);
      await t.tap(find.byKey(const Key('xe-confirm-cancel')));
      await t.pumpAndSettle();
      expect(rowOf(kA), isNotNull, reason: 'الإلغاءُ لا يحذف شيئاً');

      // تأكيد ⇒ حذفٌ حقيقيٌّ في المواضع الثلاثة.
      await t.tap(find.byKey(const Key('xe-item-delete-$kA')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('xe-confirm-ok')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-item-$kA')), findsNothing,
          reason: '🔴 الصورةُ باقيةٌ في العرض بعد الحذف');
      expect(rowOf(kA), isNull, reason: 'شاهدةٌ على صف الجدول (م355/ج)');
      expect(rowOf(kB), isNotNull);
      expect(fresh((c) => c.read(xrayStoreProvider).fileBytes)(kA), isNull, reason: 'الخزنة');
      expect(fresh((c) => c.read(storageMeterProvider).sizeOf(kA)), 0, reason: 'الحصة');
      expect(fresh((c) => c.read(xrayStoreProvider).fileBytes)(kB), isNotNull,
          reason: 'الصورةُ الأخرى لم تُمسّ');
    });

    testWidgets('🔴 حذفُ المجلد كاملاً يعود إلى الجذر ويُفرغ السطل', (t) async {
      await seed();
      await pumpExplorer(t);
      await enterClinic(t);
      await t.tap(find.byKey(fHind));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('xe-delete-folder')));
      await t.pumpAndSettle();
      expect(find.textContaining('حذف مجلد'), findsOneWidget);
      await t.tap(find.byKey(const Key('xe-confirm-ok')));
      await t.pumpAndSettle();
      expect(find.byKey(fHind), findsNothing, reason: '🔴 المجلدُ باقٍ بعد حذفه');
      expect(find.byKey(fSalem), findsOneWidget);
      expect(rowOf(kC), isNull, reason: 'شاهدةٌ على الصف');
      expect(fresh((c) => c.read(xrayStoreProvider).fileBytes)(kC), isNull);
      expect(t.takeException(), isNull);
    });

    testWidgets('§د المكتب: قائمةُ تفاصيلٍ افتراضياً وقائمةُ زرٍّ أيمن', (t) async {
      await seed();
      await pumpExplorer(t, desktop: true);
      expect(find.byKey(const Key('xe-clinic-list')), findsOneWidget,
          reason: 'المكتبُ يبدأ بقائمة التفاصيل (كما في ويندوز)');
      await enterClinic(t);
      expect(find.byKey(const Key('xe-list')), findsOneWidget);
      expect(find.text('آخر تعديل'), findsOneWidget, reason: 'عمودٌ مكتبيٌّ إضافي');
      final folder = find.byKey(fHind);
      final c = t.getCenter(folder);
      final g = await t.startGesture(c, buttons: kSecondaryButton);
      await g.up();
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-ctx-open')), findsOneWidget,
          reason: '🔴 لا قائمةَ زرٍّ أيمن على المكتب');
      expect(find.byKey(const Key('xe-ctx-share')), findsOneWidget);
      expect(find.byKey(const Key('xe-ctx-delete')), findsOneWidget);
      await t.tap(find.byKey(const Key('xe-ctx-open')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-items-list')), findsOneWidget);
      expect(find.text('العيادة'), findsOneWidget, reason: 'عمودُ العيادة على المكتب');
    });

    testWidgets('§د المكتب: المدخلُ يفتح نافذةً واسعةً لا شاشةً كاملة', (t) async {
      await seed();
      debugForceDesktopUi = true;
      t.view.physicalSize = const Size(1500, 950);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        ProviderScope(
          overrides: ov(),
          child: MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: FilledButton(
                      key: const Key('open'),
                      onPressed: () => openXrayExplorer(ctx),
                      child: const Text('افتح'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.byKey(const Key('open')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-desktop')), findsOneWidget);
      expect(find.byType(Dialog), findsOneWidget);
      expect(find.byKey(const Key('xe-clinic-ع1')), findsOneWidget);
    });
  });

  group('م352/هـ — حرّاسُ مصدر: الإخفاءُ الكامل والحذفُ المشترك', () {
    test('🔴 بطاقةُ الحصة وشارتا الرفع المعلّق تتبع xrayAllowedProvider', () {
      final settings = _live('lib/features/settings/settings_screen.dart');
      final i = settings.indexOf('_StorageQuotaCard(),');
      expect(i, greaterThan(0));
      expect(settings.substring((i - 200).clamp(0, i), i),
          contains('ref.watch(xrayAllowedProvider)'),
          reason: '🔴 بطاقةُ «حصة تخزين صور الأشعة» تُعرض رغم إيقاف الأشعة');
      for (final f in ['lib/features/shell/app_shell.dart', 'lib/features/desktop/desktop_shell.dart']) {
        final normalized = _live(f).replaceAll(RegExp(r'\s+'), ' ');
        expect(
          normalized,
          contains('ref.watch(xrayAllowedProvider) ? ref.watch(pendingXrayUploadsProvider) : 0'),
          reason: '🔴 شارةُ الرفع المعلّق في $f لا تتبع إيقافَ الأشعة',
        );
      }
      final card = settings.substring(settings.indexOf('class _StorageQuotaCard'));
      expect(card, contains("Key('storage-open-explorer')"), reason: 'مدخلُ المستكشف في البطاقة');
      expect(card, contains('openXrayExplorer(context)'));
    });

    test('القسمُ والمستكشفُ يحذفان بالدالة المشتركة — لا نسخةَ ثانية للدلالة', () {
      final section = _live('lib/features/xrays/xray_section.dart');
      final explorer = _live('lib/features/xrays/xray_explorer_screen.dart');
      expect(section, contains('applyXrayDeletes('));
      expect(explorer, contains('applyXrayDeletes('));
      expect(section.contains('enqueuePendingDelete('), isFalse,
          reason: 'الدلالةُ خرجت من القسم إلى xray_delete.dart');
      expect(explorer.contains('enqueuePendingDelete('), isFalse);
      final shared = _live('lib/features/xrays/xray_delete.dart');
      // م355/ج — لا كتابةَ إعداداتٍ في الحذف (المعرضُ في الجدول).
      expect(shared.contains('removeXrayKeyFromConfig('), isFalse);
      for (final s in ['batch.captureImage(', 'batch.afterCommit(', 'store.deleteFile(', 'store.deleteThumbFile(', 'meter.removeKey(', 'markXrayDeleted(', 'enqueuePendingDelete(', 'meter.reportUp()', 'drainNow()']) {
        expect(shared, contains(s), reason: 'خطوةُ الحذف «$s» غائبةٌ من الدالة المشتركة');
      }
    });
  });
}
