/// م347 — 🔴 **تغييرٌ من اللوحة يُرى في اللحظة نفسِها — لا عند إعادة التشغيل**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «عند المستخدم بتطلع شاشة إجبارية بنفس اللحظة إنه تم التجديد يرجى اختيار
/// العيادات النشطة حسب الخطة الجديدة … الإشعار بيطلع فوراً وإجباري (مو لحتى
/// يسجّل خروج أو يغلق التطبيق) — هذا سلوك مرفوض».
///
/// ## القياسُ قبل التغيير
///
/// الرخصةُ تُقيَّم عند الدخول وعند العودة من الخلفية فقط؛ ولا قناةَ تنشر
/// جدولَ `subscriptions`. فتخفيضُ الخطة من اللوحة لا يُظهر نافذةَ الاختيار
/// حتى تصغيرٍ أو إعادةِ تشغيل.
///
/// ## ما يحرسه هذا الملف
///
/// §أ نبضةٌ مع خطةٍ مخفَّضة (3←1 وعنده 3 عيادات) ⇒ نافذةُ الاختيار **فوراً**.
/// §ب نبضةٌ بلا تغييرٍ ⇒ لا نافذة (لا إزعاجَ بلا سبب).
/// §ج على شاشة التفعيل (منتهٍ) ثم تجديدٌ من اللوحة + نبضة ⇒ يعود إلى الصدفة.
/// §د الحسمُ من `verify_license` الرسمي لا من الحدث: النبضةُ بلا حمولة.
library;

import 'dart:async';
import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/license/license_state.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart'
    show FakeSyncServer;
import 'package:dental_clinic_flutter/data/sync/transport.dart'
    show LicenseTransport, SyncTransport;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

/// خادمُ رخصةٍ مزوّرٌ بحمولةٍ قابلةٍ للتبديل أثناء الفحص.
class _Cloud extends FakeSyncServer implements LicenseTransport {
  _Cloud(this.payload);
  Map<String, Object?> payload;
  int verifyCalls = 0;

  @override
  Future<Map<String, Object?>> verifyLicense(Map<String, Object?> d) async {
    verifyCalls++;
    return payload;
  }

  @override
  Future<Map<String, Object?>> activateCode(
    String c,
    Map<String, Object?> d,
  ) async => payload;

  @override
  Future<Map<String, Object?>> getMySubscription() async => payload;

  @override
  Future<List<Map<String, Object?>>> listPublicPlans() async => const [];

  @override
  Future<Map<String, Object?>> setActiveClinics(List<String> c) async => {
    'active_clinics': c,
  };

  @override
  Future<bool> releaseDevice(String id) async => false;
}

/// قناةُ نبضاتٍ مزوّرة — بلا حمولة (§د).
class _Pokes implements LicensePokeSource {
  final ctl = StreamController<void>.broadcast();
  int listeners = 0;
  @override
  Stream<void> pokes(String uid) {
    listeners++;
    return ctl.stream;
  }
}

Map<String, Object?> _payload({
  required int maxClinics,
  String status = 'active',
  bool allowXray = true,
}) => {
  'enforce': true,
  'status': status,
  'plan_code': 'basic',
  'expires_at': status == 'expired'
      ? '2020-01-01T00:00:00Z'
      : '2099-12-31T00:00:00Z',
  'server_time': DateTime.now().toUtc().toIso8601String(),
  'grace_days': 7,
  'features': {'max_clinics': maxClinics, 'allow_xray': allowXray},
  'device_allowed': true,
  'device_block': false,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m347_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<(_Cloud, _Pokes)> boot(WidgetTester t, Map<String, Object?> p) async {
    t.view.physicalSize = const Size(420, 1200);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final cloud = _Cloud(p);
    final pokes = _Pokes();
    addTearDown(pokes.ctl.close);
    List<Override> ov() => [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
      transportProvider.overrideWithValue(cloud as SyncTransport),
      licensePokeSourceProvider.overrideWithValue(pokes),
    ];
    final c0 = ProviderContainer(overrides: ov());
    final auth = c0.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    c0.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1', 'ع2', 'ع3'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    c0.dispose();
    await t.pumpWidget(
      ProviderScope(overrides: ov(), child: const DentalApp()),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.pumpAndSettle();
    return (cloud, pokes);
  }

  /// نبضةٌ ثم مهلةُ التجميع (400ms) ثم استقرار.
  Future<void> poke(WidgetTester t, _Pokes p) async {
    p.ctl.add(null);
    await t.pump(const Duration(milliseconds: 450));
    await t.pumpAndSettle();
  }

  testWidgets('🔴 §أ تخفيضُ الخطة من اللوحة + نبضة ⇒ نافذةُ الاختيار فوراً', (
    t,
  ) async {
    final (cloud, pokes) = await boot(t, _payload(maxClinics: 3));
    expect(
      find.byKey(const Key('fab-add')),
      findsOneWidget,
      reason: 'الإقلاعُ إلى الصدفة (3 عيادات وخطة 3)',
    );
    expect(find.byKey(const Key('clinics-pick-save')), findsNothing);
    expect(pokes.listeners, 1, reason: 'البوابةُ اشتركت في القناة');
    final before = cloud.verifyCalls;

    cloud.payload = _payload(maxClinics: 1); // اللوحةُ خفّضت الخطة
    await poke(t, pokes);

    expect(
      cloud.verifyCalls,
      greaterThan(before),
      reason: 'النبضةُ أعادت التقييمَ الرسمي (لا حكمَ من الحدث)',
    );
    expect(
      find.byKey(const Key('clinics-pick-save')),
      findsOneWidget,
      reason: '🔴 لا نافذةَ اختيار — التغييرُ لا يُرى حتى إعادة التشغيل',
    );
    expect(
      find.byKey(const Key('fab-add')),
      findsNothing,
      reason: 'النافذةُ إلزامية: الصدفةُ محجوبةٌ خلفها',
    );
  });

  testWidgets('§ب نبضةٌ بلا تغييرٍ ⇒ لا نافذةَ ولا انقطاع', (t) async {
    final (_, pokes) = await boot(t, _payload(maxClinics: 3));
    await poke(t, pokes);
    expect(find.byKey(const Key('clinics-pick-save')), findsNothing);
    expect(find.byKey(const Key('fab-add')), findsOneWidget);
  });

  testWidgets(
    '🔴 §ج منتهٍ على شاشة التفعيل ثم تجديدٌ من اللوحة + نبضة ⇒ الصدفة',
    (t) async {
      final (cloud, pokes) = await boot(
        t,
        _payload(maxClinics: 3, status: 'expired'),
      );
      final container = ProviderScope.containerOf(
        t.element(find.byType(DentalApp)),
      );

      // ══ م372 — تصحيحُ ادّعاءٍ لا إضعافُ اختبار ══
      //
      // كان هذا السطرُ يحرس `findsNothing` مع «منتهٍ ⇒ لا صدفة» — أي أنّه
      // كان يحرس **السياسةَ القديمة**: المنتهي يُحجز على جدار التفعيل فلا
      // يرى سجلاتِ مرضاه. وقرارُ المالك (م372) عكسَها: **يدخل في وضع
      // القراءة**، ويبقى العرضُ والتصديرُ وحفظُ الصور.
      //
      // ولو تركنا الادّعاءَ القديمَ لسقط الاختبارُ على سلوكٍ **صحيح**؛ ولو
      // حذفناه لضاعت قيمتُه. فالمُميِّزُ تبدّل من «صدفةٌ أم جدار» إلى
      // **«قراءةٌ أم كتابة»** — وهو أدقُّ ممّا كان: يُثبت أنّ النبضةَ نقلت
      // التجديدَ حيّاً *وأنّ* وضعَ القراءة رُفع فعلاً.
      expect(
        find.byKey(const Key('fab-add')),
        findsOneWidget,
        reason: '🔴 م372: المنتهي يدخل الصدفةَ (قراءةً) لا جدارَ التفعيل',
      );
      expect(
        container.read(subscriptionReadOnlyProvider),
        isTrue,
        reason: '🔴 دخل — لكن الكتابةُ مصدودةٌ فعلاً (لا دخولٌ بلا حراسة)',
      );

      cloud.payload = _payload(maxClinics: 3); // جُدِّد من اللوحة
      await poke(t, pokes);

      expect(
        find.byKey(const Key('fab-add')),
        findsOneWidget,
        reason: 'بقي في الصدفة بعد التجديد',
      );
      expect(
        container.read(subscriptionReadOnlyProvider),
        isFalse,
        reason: '🔴 التجديدُ من اللوحة لم يرفع وضعَ القراءة — كان يلزمه '
            'إعادةُ تشغيل',
      );
    },
  );

  testWidgets('§د اللقطةُ الحيّةُ تُنشر للواجهات (allow_xray يتبدّل بالنبضة)', (
    t,
  ) async {
    final (cloud, pokes) = await boot(t, _payload(maxClinics: 3));
    final container = ProviderScope.containerOf(
      t.element(find.byType(DentalApp)),
    );
    expect(container.read(xrayAllowedProvider), isTrue);

    cloud.payload = _payload(maxClinics: 3, allowXray: false);
    await poke(t, pokes);

    expect(
      container.read(xrayAllowedProvider),
      isFalse,
      reason: '🔴 إيقافُ الأشعة من اللوحة لم يصل الواجهةَ فوراً',
    );
    expect(
      find.byKey(const Key('fab-add')),
      findsOneWidget,
      reason: 'لا نافذةَ عيادات — الحدُّ لم يتغيّر',
    );
  });
}
