/// اختبار م237 — علامةُ «التحاليل الثلاثية» تختفي للمريض المحجوب.
///
/// البلاغ (المالك 2026-08-28): لو عمل المريضُ التحاليلَ سابقاً يجب أن
/// **يختفي الزرُّ** من ورقة الزيارة السريعة. وكان الظهورُ معلَّقاً على
/// تفعيلِ الميزة وحدَه، والبوّابةُ (`passTriGate`) تعمل **عند الحفظ فقط** —
/// فيؤشّر المستخدمُ ويملأ النموذجَ كلَّه ثم يُصَدّ.
///
/// ما يحرسه هذا الاختبار:
///   • تحليلٌ سابقٌ **بهويةٍ مؤكَّدة** (نفسُ الهاتف) داخل مدة التكرار
///     ⇒ العلامةُ غائبةٌ وسببُ الحجب معروض.
///   • لا تحليلَ سابقاً ⇒ العلامةُ حاضرةٌ كما كانت.
///   • تحليلٌ سابقٌ **قديمٌ** خارج مدة التكرار ⇒ العلامةُ تعود.
///   • دلالةُ الحجب لا الميزة: إيقافُ الميزة يُخفي كلَّ شيءٍ بلا رسالة.
///
/// ولماذا الحجبُ وحدَه يُخفي: التحذيرُ (تطابقُ اسمٍ بلا هويةٍ مؤكَّدة) يبقى
/// قراراً للطبيب عند الحفظ — إخفاؤه يمنعه من حقٍّ يملكه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/features/settings/analyses3.dart'
    show kTriAnalysesCfgKey, kTriAnalysesName;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;
import 'patient_identity_test_fixture.dart' show stampPatientIdentityFixtures;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m237_'));
  tearDown(() {
    BrandColors.darkMode = false;
    tmp.deleteSync(recursive: true);
  });

  const phone = '0911111111';

  ProviderContainer container() => ProviderContainer(
    overrides: [staffAdminSession(), dbDirProvider.overrideWithValue(tmp.path)],
  );

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// يوم قبل [days] يوماً بصيغة yyyy-MM-dd.
  String daysAgo(int days) {
    final d = DateTime.now().subtract(Duration(days: days));
    final mm = d.month.toString().padLeft(2, '0');
    final dd = d.day.toString().padLeft(2, '0');
    return '${d.year}-$mm-$dd';
  }

  /// [priorAnalysisDate] — تاريخُ تحليلٍ سابقٍ لنفس المريض، أو null فلا سابقة.
  Future<void> boot(
    WidgetTester tester, {
    required bool featureOn,
    String? priorAnalysisDate,
  }) async {
    final c = container();
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    final repos = c.read(reposProvider);
    repos.settings.set('app.config', {
      'centerName': 'مركز م237',
      'clinics': ['ع1'],
      'services': ['حشو', 'خلع'],
      'payments': ['كاش', 'تحويل'],
      'servicePrices': {'حشو': 120},
      kTriAnalysesCfgKey: {
        'enabled': featureOn,
        'price': 50,
        'repeatMonths': 6,
      },
    });
    repos.records.upsertLocal({
      'id': 'r1',
      'name': 'أحمد',
      'patient_name': 'أحمد',
      'clinic': 'ع1',
      'service': 'خلع',
      'amount': 50,
      'payment': 'كاش',
      'phone': phone,
      'date': getCurrentDate(),
    });
    if (priorAnalysisDate != null) {
      // صفُّ تحليلٍ سابقٍ لنفس المريض بنفس الهاتف ⇒ هويةٌ مؤكَّدة.
      repos.records.upsertLocal({
        'id': 'a1',
        'isAnalysis': 1,
        'analysisName': kTriAnalysesName,
        'name': 'أحمد',
        'patient_name': 'أحمد',
        'clinic': 'ع1',
        'amount': 50,
        'payment': 'كاش',
        'phone': phone,
        'date': priorAnalysisDate,
      });
    }
    stampPatientIdentityFixtures(repos);
    c.dispose();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          staffAdminSession(),
          dbDirProvider.overrideWithValue(tmp.path),
        ],
        child: const DentalApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('السجلات'), warnIfMissed: false);
    await settle(tester);
    await tester.tap(
      find.byKey(const Key('clinic-card-ع1')),
      warnIfMissed: false,
    );
    await settle(tester);
    await tester.tap(find.text('أحمد').first, warnIfMissed: false);
    await settle(tester);
    await tester.tap(
      find.byKey(const Key('pp-add-visit')),
      warnIfMissed: false,
    );
    await settle(tester);
  }

  final toggle = find.byKey(const Key('qv-analysis-toggle'));
  final blocked = find.byKey(const Key('qv-analysis-blocked'));

  testWidgets(
    'م237: تحليلٌ سابقٌ قريبٌ بهويةٍ مؤكَّدة ⇒ العلامةُ تختفي ويُعرض السبب',
    (tester) async {
      await boot(tester, featureOn: true, priorAnalysisDate: daysAgo(20));

      expect(
        toggle,
        findsNothing,
        reason: 'العلامةُ كانت تظهر ثم يُصَدُّ المستخدمُ عند الحفظ — هذا م237',
      );
      expect(blocked, findsOneWidget, reason: 'السببُ يُعرض بدل صمتٍ مُحيّر');
    },
  );

  testWidgets('م237: لا سابقةَ للمريض ⇒ العلامةُ حاضرةٌ ولا رسالةَ حجب', (
    tester,
  ) async {
    await boot(tester, featureOn: true);

    expect(toggle, findsOneWidget);
    expect(blocked, findsNothing);
  });

  testWidgets('م237: سابقةٌ خارجَ مدة التكرار ⇒ العلامةُ تعود', (tester) async {
    // مدةُ التكرار ستةُ أشهر — وسنةٌ كاملةٌ خارجَها يقيناً.
    await boot(tester, featureOn: true, priorAnalysisDate: daysAgo(400));

    expect(
      toggle,
      findsOneWidget,
      reason: 'الحجبُ مؤقَّتٌ بمدة التكرار لا أبديّ',
    );
    expect(blocked, findsNothing);
  });

  testWidgets('م237: الميزةُ موقوفةٌ ⇒ لا علامةَ ولا رسالةَ حجب', (
    tester,
  ) async {
    await boot(tester, featureOn: false, priorAnalysisDate: daysAgo(20));

    expect(toggle, findsNothing);
    expect(
      blocked,
      findsNothing,
      reason: 'إيقافُ الميزة يُخفي القسمَ كلَّه — لا يُبرّر رسالةَ حجب',
    );
  });
}
