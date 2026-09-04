/// م354 — 🔴 **مستكشفُ الأشعة: عيادةٌ ← مريضٌ ← صور، من جدول `xrays`، بتحميلٍ كسول**
///
/// بلاغُ المالك (2026-09-04): «اجعل الفرزَ أوّل شيءٍ حسب العيادة على شكل مجلدٍ
/// شكلُه مختلف وداخله مجلداتُ المرضى … لا تحمّل كلَّ صور الأشعة مرةً واحدة من
/// السحابة، حمّل فقط المجلدَ الذي أفتحه … وطريقةُ عرض المجلدات ما لازم يحمّل
/// كلَّ المجلدات مرةً وحدة — نفس سلوك سجل المرضى … يتحمّل 10 سنوات».
///
/// ## القياسُ قبل التغيير (2295)
/// * الجذرُ مجلداتُ مرضى مباشرةً من الإعدادات (كلُّ الأرشيف يُبنى في الذاكرة).
/// * فتحُ مجلدٍ يطلب **كلَّ** مصغّراته الغائبة من R2 دفعةً واحدة.
/// * أيقونةُ كلِّ مجلدٍ ظاهرٍ تطلب معاينةً من R2 (شبكةٌ في مستوى المجلدات).
///
/// ## ما يحرسه هذا الملف
/// §أ المصدرُ (SQL على قاعدةٍ حقيقية): عياداتٌ مجمَّعة و«بلا عيادة»، مرضى
///    داخل عيادة (المريضُ في عيادتَين يظهر في كلٍّ منهما)، بحثٌ وترتيبٌ في SQL،
///    ترقيمٌ بنموّ الحدّ للمرضى وللصور، الأحدثُ أوّلاً والأحجامُ من الصف.
/// §ب الهاتف: الجذرُ عياداتٌ (لا مرضى) ← مرضى ← صور، والمسارُ والرجوعُ
///    مستوىً واحداً؛ 🔴 شاهدُ الكسل: 120 صورةً ⇒ طلباتُ R2 أقلُّ من الصفحة، وصفرٌ
///    في مستويَي المجلدات؛ الحذفُ داخل عيادةٍ يصل الصفَّ والإعدادات.
/// §ج المكتب: قائمةُ عياداتٍ برؤوس ← قائمةُ مرضى ← زرٌّ أيمن ← الصور.
/// §د حارسُ التوافق: مفتاحٌ في الإعدادات بلا صفٍّ ⇒ تنبيهٌ يُبلغ ولا يحجب.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart'
    show R2HeadResult, XrayRemote;
import 'package:dental_clinic_flutter/data/repositories/patients_repository.dart'
    show patientKeyFor;
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_explorer_model.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_explorer_screen.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_tree_source.dart';
import 'package:flutter/gestures.dart' show kSecondaryButton;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'staff_test_session.dart' show staffAdminSession;

// ── العيّنة: عيادتان + صفٌّ قديمٌ بلا عيادة ─────────────────────────────────
const kS1 = 'xray/u/سالم/1000_s1.jpg'; // ع1 · سالم 0911
const kS2 = 'xray/u/سالم/2000_s2.jpg'; // ع1 · سالم 0911 (الأحدث)
const kH1 = 'xray/u/هند/3000_h1.jpg'; // ع1 · هند بلا هاتف
const kS3 = 'xray/u/سالم/4000_s3.jpg'; // ع2 · سالم 0911 — نفسُ المريض في عيادةٍ ثانية
const kOld = 'xray/u/قديم/0500_old.jpg'; // بلا عيادة (صفٌّ قديم)

final pkSalem = patientKeyFor(name: 'سالم', phone: '0911')!;
final pkHind = patientKeyFor(name: 'هند', phone: '')!;

Uint8List _png() => Uint8List.fromList(
  img.encodePng(img.Image(width: 8, height: 8)..clear(img.ColorRgb8(30, 110, 80))),
);

String _iso(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toIso8601String();

/// R2 مزوّر يخدم المصغّراتَ ويعدّ الطلبات.
class _Remote implements XrayRemote {
  final store = <String, Uint8List>{};
  int fetches = 0;
  @override
  Future<String> upload(Uint8List bytes, String key,
      {String patientName = '', String fileName = '', String contentType = 'image/jpeg'}) async {
    store[key] = bytes;
    return key;
  }

  @override
  Future<R2HeadResult> headObject(String key) async =>
      R2HeadResult(ok: store.containsKey(key), size: store[key]?.length);

  @override
  Future<Uint8List?> fetchBytes(String key, {bool thumb = false}) async {
    fetches++;
    return store[key];
  }

  @override
  Future<void> delete(String key) async => store.remove(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late _Remote remote;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m354_');
    remote = _Remote();
  });
  tearDown(() {
    debugForceDesktopUi = null;
    tmp.deleteSync(recursive: true);
  });

  List<Override> ov() => [
    staffAdminSession(),
    dbDirProvider.overrideWithValue(tmp.path),
    r2ClientProvider.overrideWithValue(remote),
  ];

  /// يزرع الصفوفَ (المصدرُ الحقيقيُّ للشجرة) والإعداداتَ (الأسماءُ والسُّطل).
  /// [extraConfigKey] مفتاحٌ في الإعدادات بلا صفٍّ — لحارس التوافق.
  /// [manyPatients] عيادةٌ ثالثة بـ65 مريضاً · [manyItems] مريضٌ بـ120 صورةً
  /// في السحابة وحدَها.
  Future<void> seed({
    String? extraConfigKey,
    bool manyPatients = false,
    bool manyItems = false,
    bool localThumbs = true,
  }) async {
    final s = ProviderContainer(overrides: ov());
    final auth = s.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    final repos = s.read(reposProvider);
    final db = s.read(localDbProvider);
    final px = <String, List<String>>{
      'سالم|0911': [kS1, kS2, kS3],
      'هند': [kH1],
      'قديم': [kOld],
    };
    final meta = <String, Object?>{
      kS1: {'name': 'بانوراما', 'createdAt': 1_700_000_000_000, 'clinic': 'ع1'},
      kS2: {'name': 'ذروية', 'createdAt': 1_700_100_000_000, 'clinic': 'ع1'},
      kH1: {'name': 'هند-1', 'createdAt': 1_700_050_000_000, 'clinic': 'ع1'},
      kS3: {'name': 'ع2-سالم', 'createdAt': 1_700_200_000_000, 'clinic': 'ع2'},
      kOld: {'name': '', 'createdAt': 1_600_000_000_000, 'clinic': ''},
    };
    // م355/ج — الاسمُ في الصف (الإعداداتُ تقاعدت من المعرض).
    void row(String name, String key, String clinic, String phone, int ts, int bytes,
        {String title = ''}) {
      repos.xrays.addXray(name, key, clinic: clinic, phone: phone, bytes: bytes, name: title);
      db.execute('UPDATE xrays SET created_at = ? WHERE id = ?', [_iso(ts), key]);
    }
    row('سالم', kS1, 'ع1', '0911', 1_700_000_000_000, 1000, title: 'بانوراما');
    row('سالم', kS2, 'ع1', '0911', 1_700_100_000_000, 3000, title: 'ذروية');
    row('هند', kH1, 'ع1', '', 1_700_050_000_000, 500, title: 'هند-1');
    row('سالم', kS3, 'ع2', '0911', 1_700_200_000_000, 700, title: 'ع2-سالم');
    row('قديم', kOld, '', '', 1_600_000_000_000, 0);
    // صفُّ المريض يحمل الهاتفَ كما كُتب (0911) — للعرض وللسطل.
    db.execute(
      'INSERT OR REPLACE INTO patients (id, name, phone, patient_id, _deleted) VALUES (?,?,?,?,0)',
      ['p-salem', 'سالم', '0911', pkSalem],
    );
    if (manyPatients) {
      for (var i = 0; i < 65; i++) {
        final k = 'xray/u/م$i/9${i.toString().padLeft(3, '0')}_x.jpg';
        row('مريض $i', k, 'ع3', '', 1_690_000_000_000 + i * 1000, 100, title: 'م$i');
        px['مريض $i'] = [k];
        meta[k] = {'name': 'م$i', 'createdAt': 1_690_000_000_000 + i * 1000, 'clinic': 'ع3'};
      }
    }
    if (manyItems) {
      final keys = <String>[];
      for (var i = 0; i < 120; i++) {
        final k = 'xray/u/كثير/8${i.toString().padLeft(3, '0')}_x.jpg';
        row('كثير', k, 'ع1', '0922', 1_695_000_000_000 + i * 1000, 100, title: 'ك$i');
        keys.add(k);
        meta[k] = {'name': 'ك$i', 'createdAt': 1_695_000_000_000 + i * 1000, 'clinic': 'ع1'};
        remote.store[k] = _png(); // في السحابة وحدَها — لا نسخةَ محلية
      }
      px['كثير|0922'] = keys;
    }
    if (extraConfigKey != null) {
      px['شبح'] = [extraConfigKey];
      meta[extraConfigKey] = {'name': 'شبح', 'createdAt': 1, 'clinic': ''};
    }
    repos.settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1', 'ع2', 'ع3'],
      'services': ['حشو'],
      'payments': ['كاش'],
      'patientXrays': px,
      'xrayMeta': meta,
    });
    if (localThumbs) {
      final store = s.read(xrayStoreProvider);
      final png = _png();
      for (final k in [kS1, kS2, kH1, kS3, kOld]) {
        store.writeFileBytes(k, png);
        store.writeThumbBytes(k, png);
      }
    }
    s.dispose();
  }

  T fresh<T>(T Function(ProviderContainer c) read) {
    final c = ProviderContainer(overrides: ov());
    try {
      return read(c);
    } finally {
      c.dispose();
    }
  }

  XrayTreeSource srcOf(ProviderContainer c) {
    final cfg = c.read(appConfigProvider);
    // م355/ج — الإعداداتُ المركَّبة لم تعد تحمل xrayMeta؛ الاسمُ من الصف.
    final meta = cfg['xrayMeta'];
    return XrayTreeSource(
      c.read(localDbProvider),
      nameOf: (k) => meta is Map ? '${(meta[k] as Map?)?['name'] ?? ''}' : '',
      metaTsOf: (k) {
        final m = meta is Map ? meta[k] : null;
        final ts = m is Map ? m['createdAt'] : null;
        return ts is num ? ts.toInt() : 0;
      },
      sizeOf: (_) => 0,
    );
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

  group('م354/أ — المصدرُ من جدول xrays', () {
    test('🔴 الجذرُ عياداتٌ مجمَّعة، والصفُّ القديمُ بلا عيادة في مجلدٍ واحد', () async {
      await seed();
      final c = ProviderContainer(overrides: ov());
      addTearDown(c.dispose);
      final src = srcOf(c);
      final clinics = src.clinics();
      expect(clinics.map((x) => x.title), ['ع2', 'ع1', kXrayNoClinicTitle],
          reason: 'الأحدثُ أوّلاً؛ الصفُّ بلا عيادة مجلدٌ مستقل');
      final c1 = clinics.firstWhere((x) => x.clinicId == 'ع1');
      expect(c1.patients, 2);
      expect(c1.images, 3);
      expect(c1.countLabel, '2 مريض · 3 صورة');
      final none = clinics.firstWhere((x) => x.untagged);
      expect(none.images, 1);
      expect(none.widgetKey, '_none');
      expect(src.countAll(), 5);
    });

    test('🔴 مرضى العيادة: المريضُ في عيادتَين يظهر في كلٍّ منهما بصورها وحدَها', () async {
      await seed();
      final c = ProviderContainer(overrides: ov());
      addTearDown(c.dispose);
      final src = srcOf(c);
      final p1 = src.patients('ع1');
      expect(p1.hasMore, isFalse);
      expect(p1.items.map((x) => x.name), ['سالم', 'هند'], reason: 'الأحدثُ أوّلاً');
      final salem = p1.items.first;
      expect(salem.pk, pkSalem);
      expect(salem.images, 2, reason: 'صورُ ع1 وحدَها (لا صورةَ ع2)');
      expect(salem.bytes, 4000, reason: 'الأحجامُ من data.bytes بـSQL');
      expect(salem.phone, '0911', reason: 'الهاتفُ كما كُتب في صفِّ المريض (لا المطبَّع 911)');
      expect(salem.bucket, 'سالم|0911', reason: 'سطلُ الإعدادات نفسُه');
      expect(salem.latestKey, kS2, reason: 'أحدثُ صورةٍ لمعاينة الأيقونة');
      final hind = p1.items.last;
      expect(hind.subtitle, 'بلا هاتف');
      expect(hind.images, 1);
      final p2 = src.patients('ع2');
      expect(p2.items.single.name, 'سالم');
      expect(p2.items.single.images, 1);
      final none = src.patients('');
      expect(none.items.single.name, 'قديم');
    });

    test('البحثُ والترتيبُ في SQL نفسِه', () async {
      await seed();
      final c = ProviderContainer(overrides: ov());
      addTearDown(c.dispose);
      final src = srcOf(c);
      expect(src.patients('ع1', query: 'هن').items.single.name, 'هند');
      expect(src.patients('ع1', query: '0911').items.single.name, 'سالم', reason: 'بحثٌ بالهاتف');
      expect(src.patients('ع1', query: 'لا أحد').items, isEmpty);
      expect(src.patients('ع1', sort: XraySort.name).items.first.name, 'سالم');
      expect(src.patients('ع1', sort: XraySort.count).items.first.name, 'سالم');
      expect(src.patients('ع1', sort: XraySort.size).items.last.name, 'هند');
    });

    test('🔴 الترقيمُ بنموّ الحدّ: 65 مريضاً ⇒ 60 ثم الكلّ؛ 120 صورةً ⇒ 60 ثم الكلّ', () async {
      await seed(manyPatients: true, manyItems: true, localThumbs: false);
      final c = ProviderContainer(overrides: ov());
      addTearDown(c.dispose);
      final src = srcOf(c);
      final first = src.patients('ع3');
      expect(first.items, hasLength(kXrayPageSize));
      expect(first.hasMore, isTrue, reason: '🔴 الصفُّ الزائدُ يكشف البقيةَ بلا COUNT');
      final all = src.patients('ع3', limit: kXrayPageSize * 2);
      expect(all.items, hasLength(65));
      expect(all.hasMore, isFalse);

      final pk = patientKeyFor(name: 'كثير', phone: '0922')!;
      final page = src.items('ع1', pk);
      expect(page.items, hasLength(kXrayPageSize));
      expect(page.hasMore, isTrue);
      expect(page.items.first.name, 'ك119', reason: 'الأحدثُ أوّلاً');
      expect(page.items.first.bytes, 100);
      expect(src.allItems('ع1', pk), hasLength(120));
      final second = src.items('ع1', pk, limit: kXrayPageSize * 2);
      expect(second.items, hasLength(120));
      expect(second.hasMore, isFalse);
    });
  });

  group('م354/ب — الهاتف', () {
    testWidgets('🔴 الجذرُ مجلداتُ عيادات (لا مرضى) ← مرضى ← صور، والمسارُ والرجوعُ مستوىً واحداً',
        (t) async {
      await seed();
      await pumpExplorer(t);
      expect(find.byKey(const Key('xe-clinic-grid')), findsOneWidget);
      expect(find.byKey(const Key('xe-clinic-ع1')), findsOneWidget, reason: '🔴 لا مجلدَ عيادة');
      expect(find.byKey(const Key('xe-clinic-ع2')), findsOneWidget);
      expect(find.byKey(const Key('xe-clinic-_none')), findsOneWidget);
      expect(find.text(kXrayNoClinicTitle), findsOneWidget);
      expect(find.byKey(Key('xe-folder-$pkSalem')), findsNothing,
          reason: '🔴 مجلداتُ المرضى لا تظهر في الجذر');
      expect(find.text('2 مريض · 3 صورة'), findsOneWidget);
      expect(find.byKey(const Key('xe-gap-note')), findsNothing, reason: 'الإعداداتُ والجدولُ متوافقان');

      await t.tap(find.byKey(const Key('xe-clinic-ع1')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-grid')), findsOneWidget);
      expect(find.byKey(Key('xe-folder-$pkSalem')), findsOneWidget);
      expect(find.byKey(Key('xe-folder-$pkHind')), findsOneWidget);
      expect(find.byKey(const Key('xe-clinic-ع2')), findsNothing);
      expect(t.widget<Text>(find.byKey(const Key('xe-title'))).data, 'ع1');
      expect(t.widget<Text>(find.byKey(const Key('xe-crumb'))).data, 'صور الأشعة');
      expect(t.widget<Text>(find.byKey(const Key('xe-subtitle'))).data, '2 مريض · 3 صورة');

      await t.tap(find.byKey(Key('xe-folder-$pkSalem')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-items-grid')), findsOneWidget);
      expect(find.byKey(const Key('xe-item-$kS1')), findsOneWidget);
      expect(find.byKey(const Key('xe-item-$kS2')), findsOneWidget);
      expect(find.byKey(const Key('xe-item-$kS3')), findsNothing, reason: 'صورةُ ع2 ليست هنا');
      expect(t.widget<Text>(find.byKey(const Key('xe-title'))).data, 'سالم');
      expect(t.widget<Text>(find.byKey(const Key('xe-crumb'))).data, 'ع1');
      expect(find.text('2 صورة · 3.9 ك.ب'), findsOneWidget);

      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byKey(Key('xe-folder-$pkSalem')), findsOneWidget, reason: 'مستوى المرضى');
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-clinic-ع1')), findsOneWidget, reason: 'الجذر');
      expect(find.byType(XrayExplorerScreen), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('🔴 شاهدُ الكسل: 120 صورةً في السحابة ⇒ صفرُ طلباتٍ في المجلدات، وأقلُّ من صفحةٍ عند الفتح',
        (t) async {
      await seed(manyItems: true);
      await pumpExplorer(t);
      expect(remote.fetches, 0, reason: '🔴 الجذرُ لا يطلب شيئاً من السحابة');
      await t.tap(find.byKey(const Key('xe-clinic-ع1')));
      await t.pumpAndSettle();
      expect(remote.fetches, 0,
          reason: '🔴 أيقوناتُ مجلدات المرضى من المخبأ المحلي فقط — كانت تطلب معاينةً لكل مجلد');
      final pk = patientKeyFor(name: 'كثير', phone: '0922')!;
      await t.tap(find.byKey(Key('xe-folder-$pk')));
      await t.pumpAndSettle();
      final built = find.byWidgetPredicate(
        (w) => w.key is ValueKey<String> && (w.key as ValueKey<String>).value.startsWith('xe-item-'),
      );
      final builtCount = t.widgetList(built).length;
      expect(builtCount, lessThan(kXrayPageSize), reason: 'الشبكةُ كسولة — يُبنى الظاهرُ فقط');
      expect(remote.fetches, greaterThan(0), reason: 'الظاهرُ يُسترجع فوراً (م353)');
      // (قد تُبنى بلاطاتٌ قليلةٌ زائدةٌ أثناء أوّل تخطيطٍ ثم تُطوى — لذا الحدُّ
      //  نصفُ الصفحة لا عددُ الظاهر حرفياً.)
      expect(remote.fetches, lessThan(kXrayPageSize ~/ 2),
          reason: '🔴 كانت كلُّ الـ120 تُطلب دفعةً واحدة عند فتح المجلد');
      expect(find.byKey(const Key('xe-more-items')), findsNothing,
          reason: 'بلاطةُ «المزيد» لم تُبنَ بعد — الصفحةُ الثانية لم تُطلب');

      // التمريرُ إلى الأسفل يبني بلاطةَ «المزيد» فتكبر الصفحة — والطلباتُ تتبع.
      final before = remote.fetches;
      for (var i = 0; i < 6; i++) {
        await t.drag(find.byKey(const Key('xe-items-grid')), const Offset(0, -2000));
        await t.pumpAndSettle();
      }
      expect(remote.fetches, greaterThan(before), reason: 'ما ظهر لاحقاً طُلب لاحقاً');
      expect(remote.fetches, lessThanOrEqualTo(120), reason: 'كلُّ صورةٍ تُطلب مرةً واحدة');
      expect(t.takeException(), isNull);
    });

    testWidgets('🔴 الحذفُ داخل عيادةٍ يصل الصفَّ والإعداداتَ والخزنة، ويحدّث العدَّ', (t) async {
      await seed();
      await pumpExplorer(t);
      await t.tap(find.byKey(const Key('xe-clinic-ع1')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(Key('xe-folder-$pkSalem')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('xe-view-toggle')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('xe-item-delete-$kS1')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('xe-confirm-ok')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-item-$kS1')), findsNothing, reason: '🔴 الصورةُ باقيةٌ بعد الحذف');
      expect(find.byKey(const Key('xe-item-$kS2')), findsOneWidget);
      expect(t.widget<Text>(find.byKey(const Key('xe-subtitle'))).data, '1 صورة');
      final del = fresh((c) => c.read(localDbProvider).queryFirst(
          'SELECT _deleted FROM xrays WHERE id = ?', [kS1]));
      expect(del?['_deleted'], 1, reason: 'شاهدةٌ على الصف');
      // م355/ج — المعرضُ في الجدول: الشاهدةُ على الصف هي الحذف (لا إعدادات).
      expect(fresh((c) => c.read(reposProvider).xrays.getById(kS2)), isNotNull);
      expect(fresh((c) => c.read(reposProvider).xrays.getById(kS3)), isNotNull);
      expect(fresh((c) => c.read(xrayStoreProvider).fileBytes(kS1)), isNull, reason: 'الخزنة');
      // العودةُ إلى العيادة: العدُّ تحدّث بلا إعادة استعلامٍ كامل.
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      expect(t.widget<Text>(find.byKey(const Key('xe-subtitle'))).data, '2 مريض · 2 صورة');
      expect(t.takeException(), isNull);
    });

    testWidgets('حذفُ مجلدٍ كاملٍ يعود إلى مستوى العيادة ويحذف صورَ هذه العيادة وحدَها', (t) async {
      await seed();
      await pumpExplorer(t);
      await t.tap(find.byKey(const Key('xe-clinic-ع1')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(Key('xe-folder-$pkSalem')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('xe-delete-folder')));
      await t.pumpAndSettle();
      expect(find.textContaining('تُحذف 2 صورة'), findsOneWidget, reason: 'صورُ ع1 وحدَها');
      await t.tap(find.byKey(const Key('xe-confirm-ok')));
      await t.pumpAndSettle();
      expect(find.byKey(Key('xe-folder-$pkSalem')), findsNothing);
      expect(find.byKey(Key('xe-folder-$pkHind')), findsOneWidget);
      expect(t.widget<Text>(find.byKey(const Key('xe-subtitle'))).data, '1 مريض · 1 صورة');
      final c = ProviderContainer(overrides: ov());
      addTearDown(c.dispose);
      final src = srcOf(c);
      expect(src.patients('ع2').items.single.images, 1, reason: 'صورةُ ع2 لم تُمسّ');
      expect(fresh((x) => x.read(xrayStoreProvider).fileBytes(kS3)), isNotNull);
      expect(t.takeException(), isNull);
    });
  });

  group('م354/ج — المكتب', () {
    testWidgets('قائمةُ عياداتٍ برؤوس ← قائمةُ مرضى ← زرٌّ أيمن ← الصور', (t) async {
      await seed();
      await pumpExplorer(t, desktop: true);
      expect(find.byKey(const Key('xe-clinic-list')), findsOneWidget,
          reason: 'المكتبُ يبدأ بقائمة التفاصيل');
      expect(find.byKey(const Key('xe-clinic-header')), findsOneWidget);
      expect(find.text('العيادة'), findsOneWidget);
      expect(find.text('المرضى'), findsOneWidget);
      await t.tap(find.byKey(const Key('xe-clinic-ع1')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-list')), findsOneWidget);
      expect(find.text('آخر تعديل'), findsOneWidget);
      final folder = find.byKey(Key('xe-folder-$pkHind'));
      final g = await t.startGesture(t.getCenter(folder), buttons: kSecondaryButton);
      await g.up();
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-ctx-open')), findsOneWidget);
      await t.tap(find.byKey(const Key('xe-ctx-open')));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('xe-items-list')), findsOneWidget);
      expect(find.byKey(const Key('xe-item-$kH1')), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });

  group('م354/د — بعد م355/ج: الإعداداتُ لا تحمل المعرض', () {
    testWidgets('مفتاحُ إعداداتٍ قديمٌ بلا صفٍّ لا يُعرض ولا يُنبَّه عليه — الجدولُ وحدَه المصدر',
        (t) async {
      await seed(extraConfigKey: 'xray/u/شبح/1_ghost.jpg');
      await pumpExplorer(t);
      expect(find.byKey(const Key('xe-gap-note')), findsNothing);
      expect(find.byKey(const Key('xe-clinic-ع1')), findsOneWidget, reason: 'العرضُ مستمرّ');
      // الإعداداتُ المركَّبة لم تعد تحمل خريطتَي المعرض (م355/ج).
      final cfg = fresh((c) => c.read(appConfigProvider));
      expect(cfg.containsKey('patientXrays'), isFalse);
      expect(cfg.containsKey('xrayMeta'), isFalse);
      expect(xrayConfigKeyCount(cfg), 0);
    });
  });
}
