/// م353 — 🔴 **مستكشفُ الأشعة بعد أوّل تجربةٍ حيّة — أربعةُ بلاغات**
///
/// بلاغُ المالك (2026-09-04، بعد 2294):
/// ١) «السهمُ بالأعلى لازم يتّجه لليمين … الأزرارُ والخطُّ أصغر كي لا يُقطع
///    الاسم» — كان `arrow_forward` (ينعكس في RTL إلى اليسار) والعدُّ يزاحم
///    الاسمَ في السطر نفسِه فيُقصّ إلى «عما…».
/// ٢) «الصورُ تتحمّل بمجرد دخول المجلد» — كانت مكسورةً حتى يُفتح قسمُ أشعة
///    المريض (هو الوحيدُ الذي كان يطلب الاسترجاعَ من R2).
/// ٣) «مشاركةُ صورٍ متعددة كالمعرض لا zip فقط» — خيارٌ عند المشاركة، ومشاركةُ
///    المحدد.
/// ٤) «زرُّ الرجوع يعود مستوىً واحداً» — كان يُغلق المستكشفَ من داخل المجلد.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/cloud/r2_client.dart'
    show R2HeadResult, XrayRemote;
import 'package:dental_clinic_flutter/data/repositories/patients_repository.dart'
    show patientKeyFor;
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/xrays/xray_explorer_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'staff_test_session.dart' show staffAdminSession;

const kA = 'xray/u/عماد المحمد/1000_a.jpg';
const kB = 'xray/u/عماد المحمد/2000_b.jpg';
const kCloudOnly = 'xray/u/عماد المحمد/3000_c.jpg'; // لا نسخةَ محلية — في R2 فقط

Uint8List _png() => Uint8List.fromList(
  img.encodePng(img.Image(width: 8, height: 8)..clear(img.ColorRgb8(20, 120, 90))),
);

/// R2 مزوّر يخدم المصغّرةَ الغائبة محلياً.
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
    tmp = Directory.systemTemp.createTempSync('m353_');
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

  Future<void> seed() async {
    final s = ProviderContainer(overrides: ov());
    final auth = s.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    s.read(reposProvider).settings.set('app.config', {
      'centerName': 'م',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
      'patientXrays': {'عماد المحمد|0912': [kA, kB, kCloudOnly]},
      'xrayMeta': {
        kA: {'name': '1000300517', 'createdAt': 1_700_000_000_000, 'clinic': 'ع1'},
        kB: {'name': '1000300519', 'createdAt': 1_700_100_000_000, 'clinic': 'ع1'},
        kCloudOnly: {'name': '1000300533', 'createdAt': 1_700_200_000_000, 'clinic': 'ع1'},
      },
    });
    // م354 — الشجرةُ من جدول xrays: صفٌّ لكل صورة داخل ع1.
    for (final k in [kA, kB, kCloudOnly]) {
      s.read(reposProvider).xrays.addXray('عماد المحمد', k, clinic: 'ع1', phone: '0912', bytes: 900);
    }
    final store = s.read(xrayStoreProvider);
    final png = _png();
    for (final k in [kA, kB]) {
      store.writeFileBytes(k, png);
      store.writeThumbBytes(k, png);
    }
    // الثالثةُ في السحابة وحدَها (جهازٌ ثانٍ رفعها).
    remote.store[kCloudOnly] = png;
    s.dispose();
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
    // م354 — الجذرُ مجلداتُ العيادات؛ ندخل «ع1» لنصل إلى مجلدات المرضى.
    await t.tap(find.byKey(const Key('xe-clinic-ع1')));
    await t.pumpAndSettle();
  }

  final folderKey = Key('xe-folder-${patientKeyFor(name: 'عماد المحمد', phone: '0912')}');

  testWidgets('🔴 ١) السهمُ إلى اليمين (arrow_back في RTL) والعدُّ في سطرٍ ثانٍ لا يزاحم الاسم',
      (t) async {
    await seed();
    await pumpExplorer(t);
    Icon backIcon() => (t.widget<IconButton>(find.byKey(const Key('xe-back'))).icon) as Icon;
    expect(backIcon().icon, Icons.arrow_back_rounded,
        reason: '🔴 arrow_forward تنعكس في RTL إلى اليسار — الرجوعُ بالعربية يميناً');
    await t.tap(find.byKey(folderKey));
    await t.pumpAndSettle();
    expect(backIcon().icon, Icons.arrow_back_rounded);
    expect(find.byKey(const Key('xe-subtitle')), findsOneWidget,
        reason: 'العدُّ والحجمُ سطرٌ ثانٍ صغير');
    expect(find.text('عماد المحمد'), findsOneWidget, reason: 'الاسمُ كاملٌ بلا قصّ');
    // الأزرارُ مدمجة: لا زرَّ بعرض 48 الافتراضي في شريط الأدوات.
    final back = t.getSize(find.byKey(const Key('xe-back')));
    expect(back.width, lessThanOrEqualTo(40), reason: 'أزرارٌ أصغر (بلاغ المالك)');
    expect(t.takeException(), isNull);
  });

  testWidgets('🔴 ٢) الصورةُ الغائبةُ محلياً تُسترجع من R2 فورَ دخول المجلد', (t) async {
    await seed();
    await pumpExplorer(t);
    // م354 — مستوياتُ المجلدات لا تطلب شيئاً من السحابة (معايناتٌ محلية فقط).
    expect(remote.fetches, 0);
    await t.tap(find.byKey(folderKey));
    await t.pump(); // إطارُ الدخول — الطلبُ صدر
    expect(remote.fetches, greaterThan(0),
        reason: '🔴 لا طلبَ استرجاع — كانت الصورةُ مكسورةً حتى يُفتح قسمُ المريض');
    await t.pump(const Duration(milliseconds: 100));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('xe-thumb-$kCloudOnly')), findsOneWidget,
        reason: 'المصغّرةُ عُرضت بعد الاسترجاع');
    expect(find.byKey(const Key('xe-thumb-failed-$kCloudOnly')), findsNothing);
    // وحُفظت محلياً فلا تُجلب ثانيةً.
    final c = ProviderContainer(overrides: ov());
    addTearDown(c.dispose);
    expect(c.read(xrayStoreProvider).thumbnailBytes(kCloudOnly), isNotNull);
    expect(t.takeException(), isNull);
  });

  testWidgets('🔴 ٣) المشاركةُ بخيارَين (صورٌ متعددة / zip) ومشاركةُ المحدد', (t) async {
    await seed();
    await pumpExplorer(t);
    await t.tap(find.byKey(folderKey));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('xe-share-zip')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('xe-share-mode')), findsOneWidget,
        reason: '🔴 لا خيارَ — كانت zip فقط');
    expect(find.byKey(const Key('xe-share-as-files')), findsOneWidget);
    expect(find.byKey(const Key('xe-share-as-zip')), findsOneWidget);
    expect(find.text('مشاركة 3 صورة'), findsOneWidget);
    await t.tapAt(const Offset(5, 5)); // إغلاقُ الحوار بلا اختيار
    await t.pumpAndSettle();
    // تحديدُ صورةٍ بالضغط المطوّل ⇒ زرُّ مشاركة المحدد.
    await t.longPress(find.byKey(const Key('xe-item-$kA')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('xe-share-selected')), findsOneWidget);
    await t.tap(find.byKey(const Key('xe-share-selected')));
    await t.pumpAndSettle();
    expect(find.text('مشاركة 1 صورة'), findsOneWidget, reason: 'المحددُ وحدَه');
  });

  testWidgets('🔴 ٤) زرُّ الرجوع (النظام) يعود مستوىً واحداً: تحديد ← مجلد ← جذر', (t) async {
    await seed();
    await pumpExplorer(t);
    await t.tap(find.byKey(folderKey));
    await t.pumpAndSettle();
    await t.longPress(find.byKey(const Key('xe-item-$kA')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('xe-selection-bar')), findsOneWidget);

    await t.binding.handlePopRoute(); // زرُّ الرجوع في أندرويد
    await t.pumpAndSettle();
    expect(find.byKey(const Key('xe-selection-bar')), findsNothing, reason: 'أوّلاً يُلغى التحديد');
    expect(find.byKey(const Key('xe-items-grid')), findsOneWidget, reason: 'وما زلنا داخل المجلد');

    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.byKey(folderKey), findsOneWidget,
        reason: '🔴 كان الرجوعُ يُغلق المستكشفَ كلَّه من داخل المجلد');
    expect(find.byType(XrayExplorerScreen), findsOneWidget);
  });
}
