/// م348 — 🔴 **زرُّ «السماح برفع صور الأشعة» في اللوحة يعمل فعلاً**
///
/// ## بلاغُ المالك (2026-09-04)
///
/// «الشاشة المنبثقة فيها خيار يمسح برفع صور الأشعة أو إيقافها نهائياً لكنه
/// غير مفعّل (لو طفيت الزر بيبقى الحساب برفع صور). فعّل الزر بشكل حقيقي: لو
/// الخطة ما فيها رفع أشعة أو تم إيقافه من الخيارات — نفس السلوك: يختفي تبويب
/// الأشعة من ملفات المرضى + لا مؤشر لمساحة التخزين».
///
/// ## القياسُ قبل التغيير
///
/// اللوحةُ تكتب `allow_xray` في الخادم صحيحاً، والخادمُ يعيده في `features`،
/// **والتطبيقُ لا يقرؤه في أيِّ مكان** (بحثٌ صفريٌّ في `lib/`).
///
/// ## ما يحرسه هذا الملف
///
/// §أ `allow_xray=false` ⇒ لا تبويبَ أشعةٍ في ملف المريض ولا أزرارَ رفع.
/// §ب `true`/غائب ⇒ التبويبُ كما كان (توافقٌ رجعي — لا يتغيّر شيءٌ لأحد).
/// §ج التبديلُ حيٌّ: إيقافٌ يصل وهو على تبويب الأشعة ⇒ ينتقل إلى الزيارات.
/// §د شريطُ التخزين في الاشتراك يتبع المفتاحَ نفسَه (حارسُ مصدر).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/license/license_state.dart';
import 'package:dental_clinic_flutter/features/auth/license_service.dart';
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

LicenseSnapshot _snap({required bool? allowXray}) => LicenseSnapshot(
  result: LicenseGateResult.allowed,
  status: 'active',
  planCode: 'basic',
  enforce: true,
  expiresAt: DateTime(2099),
  fromCache: false,
  features: {'max_clinics': 3, 'allow_xray': ?allowXray},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m348_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<ProviderContainer> bootProfile(
    WidgetTester t, {
    required bool? allowXray,
  }) async {
    t.view.physicalSize = const Size(420, 1200);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    List<Override> ov() => [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
      currentLicenseProvider.overrideWith((ref) => _snap(allowXray: allowXray)),
    ];
    final s = ProviderContainer(overrides: ov());
    final auth = s.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    final repos = s.read(reposProvider);
    repos.settings.set('app.config', {
      'centerName': 'م',
      'clinics': ['ع1'],
      'services': ['حشو'],
      'payments': ['كاش'],
    });
    repos.records.upsertLocal({
      'id': 'r1',
      'name': 'سالم',
      'date': '2026-09-01',
      'amount': 100,
      'paid': 100,
      'payment': 'كاش',
      'clinic': 'ع1',
      '_t': 'r',
    });
    s.dispose();
    await t.pumpWidget(
      ProviderScope(
        overrides: ov(),
        child: const MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: PatientProfileScreen(patientName: 'سالم', clinic: 'ع1'),
          ),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    return ProviderScope.containerOf(
      t.element(find.byType(PatientProfileScreen)),
      listen: false,
    );
  }

  testWidgets('🔴 §أ allow_xray=false ⇒ لا تبويبَ أشعةٍ ولا أزرارَ رفع', (
    t,
  ) async {
    await bootProfile(t, allowXray: false);
    expect(
      find.byKey(const Key('psec-xrays')),
      findsNothing,
      reason: '🔴 تبويبُ الأشعة ظاهرٌ رغم إيقافه من اللوحة/الخطة',
    );
    expect(find.byKey(const Key('pp-fab-upload')), findsNothing);
    expect(find.byKey(const Key('pp-fab-camera')), findsNothing);
    expect(
      find.byKey(const Key('psec-visits')),
      findsOneWidget,
      reason: 'بقيةُ التبويبات كما هي',
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('§ب true ⇒ التبويبُ كما كان', (t) async {
    await bootProfile(t, allowXray: true);
    expect(find.byKey(const Key('psec-xrays')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('§ب غائبٌ ⇒ كما كان (توافقٌ رجعي: خطةٌ قديمةٌ بلا المفتاح)', (
    t,
  ) async {
    await bootProfile(t, allowXray: null);
    expect(
      find.byKey(const Key('psec-xrays')),
      findsOneWidget,
      reason: 'خطةٌ قديمةٌ بلا المفتاح لا تفقد الأشعة',
    );
    expect(t.takeException(), isNull);
  });

  testWidgets(
    '🔴 §ج إيقافٌ يصل وهو على تبويب الأشعة ⇒ يختفي التبويبُ وينتقل للزيارات',
    (t) async {
      final c = await bootProfile(t, allowXray: true);
      await t.tap(find.byKey(const Key('psec-xrays')));
      await t.pumpAndSettle();
      expect(
        find.byKey(const Key('pp-fab-upload')),
        findsOneWidget,
        reason: 'على تبويب الأشعة: زرُّ الرفع ظاهر',
      );

      c.read(currentLicenseProvider.notifier).state = _snap(allowXray: false);
      await t.pump();
      await t.pump(const Duration(milliseconds: 50));
      await t.pumpAndSettle();

      expect(
        find.byKey(const Key('psec-xrays')),
        findsNothing,
        reason: '🔴 التبويبُ بقي بعد الإيقاف الحيّ',
      );
      expect(find.byKey(const Key('pp-fab-upload')), findsNothing);
      expect(
        find.byKey(const Key('pp-add-visit')),
        findsOneWidget,
        reason: 'انتقل إلى الزيارات — لا قسمَ خاوياً بلا تبويب',
      );
      expect(t.takeException(), isNull);
    },
  );

  test('§د شريطُ التخزين في الاشتراك مشروطٌ بالمفتاح نفسِه (حارسُ مصدر)', () {
    final s = File(
      'lib/features/settings/subscription_section.dart',
    ).readAsStringSync();
    final i = s.indexOf('_storageCard(meter),');
    expect(i, greaterThan(0));
    final before = s.substring((i - 220).clamp(0, i), i);
    expect(
      before,
      contains('ref.watch(xrayAllowedProvider)'),
      reason: '🔴 شريطُ التخزين يُعرض بلا شرطِ الأشعة',
    );
    final x = File('lib/features/xrays/xray_section.dart').readAsStringSync();
    expect(
      x,
      contains('_xrayBlocked()'),
      reason: 'دفاعٌ ثانٍ في مسار الرفع (الكاميرا والملفات)',
    );
  });
}
