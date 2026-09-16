/// اختبار م236 — طريقةُ الدفع في ورقة الزيارة السريعة لا تختفي أبداً.
///
/// البلاغ (المالك 2026-08-28): حقلُ طريقة الدفع جنبَ القيمة **غائبٌ** في
/// الورقة السريعة. والجذرُ عدمُ تناظرٍ بين توأمين: الشاشةُ الكاملة
/// (`add_record_screen`) ترتدُّ إلى القائمة الافتراضية حين تخلو الإعدادات،
/// أما الورقةُ السريعة فكانت **تُخفي الحقلَ** — فيُحفظ السجلُّ بلا طريقةِ
/// دفعٍ أصلاً.
///
/// ما يحرسه هذا الاختبار:
///   • القائمةُ المنسدلة `qv-pay` **موجودةٌ** حين تكون طرقُ الدفع فارغةً
///     في الإعدادات (وهي الحالةُ التي أسقطت الحقلَ سابقاً).
///   • الافتراضُ ليس نصاً فارغاً — والحفظُ يكتب طريقةَ دفعٍ حقيقية.
///   • الخيارُ الثاني متاحٌ فعلاً فيُحفظ عند اختياره.
///
/// ولماذا لا يُصلَح بالبذر في الإعدادات: بذرُ م143 يجري في معالج التهيئة
/// وحدَه، والحسابُ القائم قد لا يمرّ به مرةً أخرى أبداً.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/theme/app_theme.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'staff_test_session.dart' show staffAdminSession;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m236_'));
  tearDown(() {
    BrandColors.darkMode = false;
    tmp.deleteSync(recursive: true);
  });

  ProviderContainer container() => ProviderContainer(
    overrides: [staffAdminSession(), dbDirProvider.overrideWithValue(tmp.path)],
  );

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// تهيئةٌ بإعداداتٍ **بلا طرقِ دفع** — وهي الحالةُ التي أسقطت الحقل.
  Future<void> boot(WidgetTester tester, {required List<String> pays}) async {
    final c = container();
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    final repos = c.read(reposProvider);
    repos.settings.set('app.config', {
      'centerName': 'مركز م236',
      'clinics': ['ع1'],
      'services': ['حشو', 'خلع'],
      'payments': pays,
      'servicePrices': {'حشو': 120},
    });
    repos.patients.upsertLocal({
      'id': 'p-ahmed',
      'patient_id': 'p-ahmed',
      'name': 'أحمد',
      'phone': '0911111111',
    });
    repos.records.upsertLocal({
      'id': 'r1',
      'patient_id': 'p-ahmed',
      'name': 'أحمد',
      'patient_name': 'أحمد',
      'clinic': 'ع1',
      'service': 'خلع',
      'amount': 50,
      'payment': 'كاش',
      'phone': '0911111111',
      'date': getCurrentDate(),
    });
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

  Future<void> pickService(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('qv-service')), warnIfMissed: false);
    await settle(tester);
    await tester.tap(find.text('حشو').last, warnIfMissed: false);
    await settle(tester);
  }

  Map<String, Object?> savedFilling() {
    final c = container();
    addTearDown(c.dispose);
    final recs = c
        .read(reposProvider)
        .records
        .getAll()
        .where((r) => r['service'] == 'حشو')
        .toList();
    expect(recs, hasLength(1));
    return recs.first;
  }

  testWidgets(
    'م236: طرقُ الدفع فارغةٌ في الإعدادات ⇒ القائمة تظهر والحفظ يكتب طريقةً حقيقية',
    (tester) async {
      await boot(tester, pays: const <String>[]);

      expect(
        find.byKey(const Key('qv-pay')),
        findsOneWidget,
        reason: 'الحقلُ كان يُستبدَل بفراغٍ حين تخلو الإعدادات — هذا هو م236',
      );

      await pickService(tester);
      await tester.enterText(find.byKey(const Key('qv-amount')), '150');
      await settle(tester);
      await tester.tap(find.byKey(const Key('qv-save')), warnIfMissed: false);
      await settle(tester);

      final rec = savedFilling();
      expect(
        '${rec['payment']}',
        isNotEmpty,
        reason: 'كان يُحفظ نصاً فارغاً لأن الافتراضَ لم يُضبط',
      );
      expect(jsNumOr0(rec['amount']), 150);
    },
  );

  testWidgets('م236: الخيارُ الثاني من الارتداد متاحٌ ويُحفظ عند اختياره', (
    tester,
  ) async {
    await boot(tester, pays: const <String>[]);
    await pickService(tester);
    await tester.enterText(find.byKey(const Key('qv-amount')), '90');
    await settle(tester);

    await tester.tap(find.byKey(const Key('qv-pay')), warnIfMissed: false);
    await settle(tester);
    await tester.tap(find.text('تحويل').last, warnIfMissed: false);
    await settle(tester);
    await tester.tap(find.byKey(const Key('qv-save')), warnIfMissed: false);
    await settle(tester);

    expect('${savedFilling()['payment']}', 'تحويل');
  });

  testWidgets(
    'م236: طرقُ الدفع المُعرَّفةُ في الإعدادات تسبق الارتداد ولا تُدهَس',
    (tester) async {
      await boot(tester, pays: const <String>['شيك', 'بطاقة']);
      await pickService(tester);
      await tester.enterText(find.byKey(const Key('qv-amount')), '70');
      await settle(tester);
      await tester.tap(find.byKey(const Key('qv-save')), warnIfMissed: false);
      await settle(tester);

      expect(
        '${savedFilling()['payment']}',
        'شيك',
        reason: 'الارتدادُ لا يعمل إلا عند الفراغ — وإلا دهس إعدادَ المستخدم',
      );
    },
  );
}
