/// ============================================================================
///  اختبارات م391 — 🔴 اختيارُ الاقتراحِ يربط الملفَّ **ورقمَه معاً**
/// ============================================================================
///
///  بلاغُ المالك بحرفه:
///  «الاقتراح عن طريق الرقم او الاسم … لو اخترت الاقتراح صح بيربط بملف
///  المريض، **لكن الرقم ما بيرتبط** — بيضل الرقم يلي تولّد تلقائياً نفسه».
///
///  الجذرُ المقيس: مفردةُ اختيارِ الاقتراح تملأ حقلَي الاسم والهاتف
///  **برمجياً**، وضبطُ `controller.text` **لا يُطلق `onChanged`** — وهو
///  المكانُ الوحيدُ الذي كان يُحدّث رقمَ الملفّ.
///
///  🔴 وخطرُه ليس تجميلياً: الرقمُ المعروضُ يُثبَّت عند الحفظ. فمريضٌ له
///  رقمٌ مطبوعٌ على بطاقةٍ كان **يُستبدل رقمُه** برقمٍ جديدٍ لمجرّد تسجيلِ
///  زيارةٍ له — أي أنّ بطاقتَه في جيبه تتوقّف عن فتح ملفِّه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_field.dart';
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'staff_test_session.dart' show staffAdminSession;

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // ══════════════════════════════════════════════════════════════════════
  group('م391/أ — المنطق: القراءةُ الرخيصةُ والعميقة', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m391_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      repos = Repositories(db);
      syncFlags.resetForTest();
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
      syncFlags.resetForTest();
    });

    test('🔴 المرشَّحُ المذكَّرُ يُستعمل بدل مسحٍ كاملٍ جديد', () {
      // مسحُ كلِّ الملفات مع كلِّ حرفٍ يُكتب يُثقل شاشةً فيها 1500 ملفّ.
      repos.patients
          .upsertLocal({'id': 'أ', 'name': 'أ', 'file_code': '150AB'});
      final out = suggestedFileCode(repos,
          name: 'لا-أحد',
          fingerprint: 'dev-1',
          deep: false,
          cachedCandidate: '999ZZ');
      expect(out, '999ZZ', reason: 'لم يُستعمل المرشَّحُ المذكَّر');
    });

    test('ورقمُ المريضِ القائمِ يفوز على المرشَّحِ المذكَّر', () {
      repos.patients
          .upsertLocal({'id': 'سالم', 'name': 'سالم', 'file_code': '150AB'});
      expect(
        suggestedFileCode(repos,
            name: 'سالم',
            fingerprint: 'dev-1',
            deep: false,
            cachedCandidate: '999ZZ'),
        '150AB',
        reason: '🔴 رقمُ بطاقةِ المريض يُستبدل بمرشَّحٍ جديد',
      );
    });

    test('🔴 والقراءةُ الرخيصةُ لا تمسح كلَّ الملفات', () {
      // صفٌّ مفتاحُه لا يُشتقّ من الاسم مع العلَم المطفأ ⇒ العميقةُ وحدَها
      // تجده. وهذا هو الفرقُ الذي يجعل الرخيصةَ رخيصةً.
      db.execute(
          'INSERT INTO patients(id, name, phone, file_code, _deleted) '
          "VALUES ('p:0911:سالم','سالم','0911','151CD',0)");
      expect(
          existingFileCodeFor(repos,
              name: 'سالم', phone: '0911', deep: false),
          isNull);
      expect(
          existingFileCodeFor(repos, name: 'سالم', phone: '0911', deep: true),
          '151CD');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م391/ب — 🔴 تجربةٌ تعمل: اختيارُ اقتراحٍ يجلب رقمَ المريض', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('m391ui_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<ProviderContainer> boot(WidgetTester tester) async {
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final s = ProviderContainer(overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ]);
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
      // مريضٌ قائمٌ **له رقمُ ملفٍّ مطبوعٌ على بطاقته**.
      repos.patients.upsertLocal({
        'id': 'محمد الخالد',
        'clinic_id': 'ع1',
        'name': 'محمد الخالد',
        'phone': '0919292254',
        'file_code': '133AB',
      });
      repos.records.upsertLocal({
        'id': 'r1',
        'name': 'محمد الخالد',
        'patient_name': 'محمد الخالد',
        'phone': '0919292254',
        'clinic': 'ع1',
        'date': '2026-01-01',
        'amount': 100,
        'paid': 100,
      });
      s.dispose();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            staffAdminSession(),
            dbDirProvider.overrideWithValue(tmp.path),
          ],
          child: const MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              // المسلكُ الذي يفتحه المالكُ فعلاً: الورقةُ المضغوطةُ على الهاتف.
              child: Scaffold(body: AddRecordScreen(compact: true)),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      return ProviderScope.containerOf(
        tester.element(find.byType(AddRecordScreen)),
        listen: false,
      );
    }

    String codeText(WidgetTester tester) =>
        tester.widget<TextField>(find.byKey(const Key('rec-file-code')))
            .controller!
            .text;

    testWidgets('🔴 اختيارُ الاقتراحِ يجلب رقمَ المريض لا المرشَّحَ التلقائي',
        (tester) async {
      await boot(tester);
      final before = codeText(tester);
      expect(before, isNotEmpty, reason: 'المرشَّحُ لم يظهر أصلاً');
      expect(before, isNot('133AB'), reason: 'تهيئة: مرشَّحٌ لا رقمُ المريض');

      // كتابة الاسم لا تبدأ البحث قبل الضغط على الزر.
      await tester.enterText(find.byKey(const Key('rec-name')), 'محمد');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('محمد الخالد'), findsNothing);
      await tester.tap(find.byKey(const Key('entry-patient-search')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));

      // اختيارُ الاقتراح — نفسُ ما يفعله المالكُ بإصبعه.
      final sug = find.textContaining('محمد الخالد');
      expect(sug, findsWidgets, reason: 'لا اقتراحَ يظهر — تهيئةٌ خاطئة');
      await tester.tap(sug.first, warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 300));

      expect(codeText(tester), '133AB',
          reason: '🔴🔴 الرقمُ بقي المرشَّحَ التلقائيَّ بعد اختيار الاقتراح ⇒ '
              'الحفظُ يستبدل رقمَ بطاقةِ المريض المطبوعة');
    });

    testWidgets('ولا يدهس رقماً كتبه المالكُ بيده', (tester) async {
      await boot(tester);
      await tester.enterText(
          find.byKey(const Key('rec-file-code')), '199ZZ');
      await tester.pump();
      await tester.enterText(find.byKey(const Key('rec-name')), 'محمد');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('محمد الخالد'), findsNothing);
      await tester.tap(find.byKey(const Key('entry-patient-search')));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.textContaining('محمد الخالد').first,
          warnIfMissed: false);
      await tester.pump(const Duration(milliseconds: 300));
      expect(codeText(tester), '199ZZ',
          reason: '🔴 دُهس رقمٌ كتبه المالكُ بيده');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م391/ج — حرّاسُ المصدر', () {
    const add = 'lib/features/records/add_record_screen.dart';

    test('🔴 اختيارُ الاقتراحِ يُحدّث الرقمَ — والتحديثُ عميق', () {
      final s = liveCode(add);
      final pick = s.indexOf('Future<void> _chooseExistingPatient(');
      expect(pick, greaterThan(-1));
      final end = s.indexOf('\n  }', pick);
      final body = s.substring(pick, end);
      expect(body, contains('selectedPatientId = hit.id'));
      expect(body, contains('_refreshFileCode()'),
          reason: '🔴 اختيارُ الاقتراحِ لا يُحدّث الرقم — بلاغُ المالك');
    });

    test('🔴 والمرشَّحُ مذكَّرٌ لا يُحسب مع كلِّ حرف', () {
      // ⚠️ **حارسُ مصدرٍ لا سلوك** — وهذا مصرَّحٌ به: «لا يُمسح الجدولُ مع
      //  كلِّ محرف» خاصّيّةُ **كلفةٍ** لا نتيجةٍ، والنتيجةُ واحدةٌ في
      //  الحالتين فلا يمسكها اختبارٌ سلوكيّ.
      //
      // 🔴 وصياغتي الأولى فحصت **وجودَ الاسم** `_codeCandidate` — فلم يسقط
      //  الشاهدُ السالب: إبقاءُ التعريفِ ونزعُ الاستعمالِ يُبقيه موجوداً.
      //  ⇒ يُفحص **موضعُ الاستعمال** لا الاسم.
      final s = liveCode(add);
      expect(s, contains('cachedCandidate: _codeCandidate'),
          reason: 'مسحُ 1500 ملفٍّ مع كلِّ محرفٍ يُثقل الشاشة');
      // والكتابةُ الحيّةُ تستعمل القراءةَ الرخيصة (الافتراضُ `deep: false`).
      final live = s.indexOf('void _identityChanged(');
      final endLive = s.indexOf('\n  }', live);
      expect(s.substring(live, endLive), isNot(contains('_refreshFileCode(')),
          reason: 'الكتابةُ الحيّةُ يجب أن تبقى على القراءةِ الرخيصة');
    });
  });
}
