/// م358 — 🔴 **ثلاثةُ بلاغاتٍ بعد 2299: تاريخُ الإدخال، إعادةُ اليوم عند الخروج، اختفاءُ الأسنان**
///
/// بلاغُ المالك (2026-09-04 ليلاً):
/// ١) «لازم يكون تطابقٌ بين تاريخ إدخال اليوم المحدد والتاريخ بشاشة زيارة
///    جديدة» — اللقطةُ تُظهر «2026/08/2»: النصُّ كان **يُقصّ** خلف أيقونتَي
///    التثبيت واليوم على الهاتف فقُرئ 2 بدل 29.
/// ٢) «بمجرد الخروج من الشاشة أو التبويب يعود للتاريخ الافتراضي بدون توهج».
/// ٣) «الأسنانُ المحددة تختفي من البطاقة: تظهر ثانيتَين ثم يختفي التحديد».
///
/// ## الجذرُ المقيس (٣)
/// `_openTeethSelector` كان يكتب `report` **مصفوفةً عارية** بينما واصفُ الدمج
/// `records.report` كائنٌ `{entries, meta}` (وهو ما يكتبه `record_saver`).
/// في `mergeNode('object')` تُجمع المفاتيحُ بـ`_keysOf` التي تعيد فراغاً لغير
/// الخرائط ⇒ الناتجُ `{}` بعد أوّل دورةِ مزامنة (الدفعُ ثم السحبُ يعيد الصفَّ
/// نفسَه) — فتظهر الأسنانُ ثانيتَين (الكتابةُ المحلية) ثم تختفي (الدمج).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart' show getCurrentDate;
import 'package:dental_clinic_flutter/data/sync/merge/descriptors.dart'
    show entityStrategies;
import 'package:dental_clinic_flutter/data/sync/merge/merge_engine.dart'
    show mergeRecordValues;
import 'package:dental_clinic_flutter/features/records/daily_income_screen.dart';
import 'package:dental_clinic_flutter/features/records/ledger_day.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('م358/٣ — تقريرُ الأسنان يعبر الدمجَ الحقليّ', () {
    final teeth = [
      {'id': 'e1', 'teeth': [{'q': 'UR', 'n': 3}, {'q': 'UL', 'n': 5}]},
    ];
    Map<String, Object?> row(Object? report) => {
          'id': 'r1',
          'name': 'مصطفى',
          'service': 'كشف',
          'amount': 25,
          'report': report,
        };

    test('🔴 الشاهدُ السالب: مصفوفةٌ عاريةٌ تحت واصفِ كائنٍ تصير {} بعد دورةِ مزامنة', () {
      // بعد الدفع يعود الصفُّ نفسُه من الخادم: local == remote.
      final merged = mergeRecordValues(
        strategy: entityStrategies['records'],
        local: row(teeth),
        remote: row(teeth),
        localHlc: '1', remoteHlc: '1',
      );
      expect(merged['report'], isA<Map>());
      expect((merged['report'] as Map).isEmpty, isTrue,
          reason: '🔴 هذا هو الاختفاء: المصفوفةُ ذابت إلى كائنٍ فارغ');
    });

    test('✅ الشكلُ القانونيُّ {entries, meta} ينجو من الدمج ويُوحَّد بالمعرّف', () {
      final canonical = {'entries': teeth, 'meta': {'notation': 'fdi'}};
      final merged = mergeRecordValues(
        strategy: entityStrategies['records'],
        local: row(canonical),
        remote: row(canonical),
        localHlc: '1', remoteHlc: '1',
      );
      final rep = merged['report'] as Map;
      expect((rep['entries'] as List), hasLength(1));
      expect(((rep['entries'] as List).single as Map)['id'], 'e1');
      expect((rep['meta'] as Map)['notation'], 'fdi');

      // جهازٌ ثانٍ يوثّق سنّاً أخرى في الزيارة نفسِها ⇒ الاثنان ينجوان.
      final other = {
        'entries': [
          ...teeth,
          {'id': 'e2', 'teeth': [{'q': 'LL', 'n': 6}]},
        ],
        'meta': {'notation': 'fdi'},
      };
      final both = mergeRecordValues(
        strategy: entityStrategies['records'],
        base: row(canonical),
        local: row(canonical),
        remote: row(other),
        localHlc: '1', remoteHlc: '2',
      );
      expect(((both['report'] as Map)['entries'] as List), hasLength(2));
    });

    test('حارسُ مصدر: محرّرُ الأسنان في الملف يكتب الشكلَ القانونيَّ لا المصفوفةَ العارية', () {
      final src = _live('lib/features/patients/patient_profile_screen.dart');
      expect(src.contains("'report': result.entries"), isFalse,
          reason: '🔴 المصفوفةُ العاريةُ تذوب في الدمج');
      expect(src, contains("'entries': result.entries"));
      expect(src, contains("'report': canonical"));
    });
  });

  group('م358/١ — تاريخُ «زيارة جديدة» يُقرأ كاملاً', () {
    test('حارسُ مصدر: نصُّ التاريخ ينكمش بدل أن يُقصّ خلف الأيقونات', () {
      final src = _live('lib/features/records/add_record_screen.dart');
      final i = src.indexOf("key: const Key('rec-date-text')");
      expect(i, greaterThan(0));
      expect(src.substring((i - 200).clamp(0, i), i), contains('FittedBox('),
          reason: '🔴 كان «2026/08/29» يُقرأ «2026/08/2» على الهاتف');
      expect(src.substring((i - 200).clamp(0, i), i), contains('BoxFit.scaleDown'));
    });
  });

  group('م358/٢ — الخروجُ من الشاشة يعيد اليومَ ويُطفئ التسليح', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m358_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    testWidgets('🔴 يومٌ مختارٌ + تسليحٌ ⇒ بعد نزع شاشة الدفتر: اليومُ الحقيقي وبلا تسليح', (t) async {
      final c = ProviderContainer(overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ]);
      addTearDown(c.dispose);
      final auth = c.read(authServiceProvider);
      await auth.register('doc@clinic.ly', 'secret12');
      await auth.login('doc@clinic.ly', 'secret12', remember: true);
      c.read(reposProvider).settings.set('app.config', {
        'centerName': 'م', 'clinics': ['ع1'], 'services': ['حشو'], 'payments': ['كاش'],
      });
      t.view.physicalSize = const Size(420, 1200);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      Widget host(Widget child) => UncontrolledProviderScope(
            container: c,
            child: MaterialApp(
              home: Directionality(textDirection: TextDirection.rtl, child: Scaffold(body: child)),
            ),
          );
      await t.pumpWidget(host(const DailyIncomeScreen()));
      await t.pump(const Duration(milliseconds: 300));

      final today = getCurrentDate();
      final y = shiftLedgerDay(today, -1, today: today);
      c.read(ledgerDayProvider.notifier).state = y;
      c.read(ledgerDayArmedProvider.notifier).state = true;
      await t.pumpAndSettle();
      expect(find.byKey(const Key('ledger-day-armed')), findsOneWidget);

      // الخروجُ من التبويب = نزعُ الشاشة (الصدفةُ تبدّل الودجة بـswitch).
      await t.pumpWidget(host(const SizedBox.shrink()));
      await t.pumpAndSettle();
      expect(c.read(ledgerDayProvider), today, reason: '🔴 بقي اليومُ المختارُ بعد الخروج');
      expect(c.read(ledgerDayArmedProvider), isFalse, reason: '🔴 بقي التسليحُ بعد الخروج');
      expect(t.takeException(), isNull);
    });

    test('حارسُ مصدر: المكتبُ أيضاً يعيد اليومَ عند الخروج', () {
      // الحاويُ يُلتقط في initState — `ref` لا يُقرأ أثناء dispose.
      expect(_live('lib/features/desktop/screens/home_desktop.dart'),
          contains('resetLedgerDay(_ledgerContainer)'));
      expect(_live('lib/features/records/daily_income_screen.dart'),
          contains('resetLedgerDay(_ledgerContainer)'));
    });
  });
}
