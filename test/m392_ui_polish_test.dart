/// ============================================================================
///  اختبارات م392 — أربعةُ مطالبَ من المالك بصورةٍ ومستطيلٍ أحمر
/// ============================================================================
///
///  ① رقمُ الملفّ يُنقل إلى **ترويسة الورقة** (موضعُ المستطيل الأحمر)
///    **بلا سطرِ الشرحِ** الذي كان بجانبه.
///  ② «زيارة جديدة» على **مستوى المربّع** بأقصى اليمين، **وحُذف الشرحُ**
///    تحتها.
///  ③ أيقونةُ QR كانت صغيرةً داخل مربّعها ⇒ تُوحَّد بنيتُها ببنيةِ زرِّ
///    الفلتر فيتطابق المربّعان ويكبر الرمز. **ومغادرةُ التبويب تمسح البحث.**
///  ④ كتابةُ رقمٍ تُعطي **اقتراحاتٍ حسب الرقم** — «مرات يكون مكرر».
library;

import 'dart:io';
import 'dart:convert';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show PatientsTab;
import 'package:dental_clinic_flutter/features/patients/patient_profile_screen.dart'
    show PatientProfileScreen;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'staff_test_session.dart';

String liveCode(String path) => File(path)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  // ══════════════════════════════════════════════════════════════════════
  group('م392/أ — 🔴 تمييزُ رقمِ الملفِّ عن رقمِ الهاتف', () {
    test('يقبل بدايةَ رقمِ ملفٍّ بصورها', () {
      for (final q in ['15', '150', '150A', '150ab', '1023', '99']) {
        expect(looksLikeFileCodePrefix(q), isTrue, reason: q);
      }
    });

    test('🔴 ويرفض ما يبدأ بصفرٍ — وهو رقمُ هاتفٍ لا ملفّ', () {
      // ══════════════════════════════════════════════════════════════════
      //  أرقامُ الملفات تبدأ من 100 فلا تبدأ بصفرٍ أبداً، وأرقامُ الهواتف
      //  هنا تبدأ بـ«09». ولولا هذا الشرطُ لظهرت اقتراحاتُ أرقامِ ملفاتٍ
      //  لمن يكتب رقمَ هاتفٍ — ضجيجٌ في أكثرِ مسارٍ يُستعمل يومياً.
      // ══════════════════════════════════════════════════════════════════
      for (final q in ['09', '0911234', '0']) {
        expect(looksLikeFileCodePrefix(q), isFalse, reason: q);
      }
    });

    test('ويرفض الأسماءَ والمقاطعَ القصيرة', () {
      for (final q in ['محمد', 'م', '1', 'a1', '', '  ', '15-']) {
        expect(looksLikeFileCodePrefix(q), isFalse, reason: '«$q»');
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م392/ب — اقتراحاتُ الرقمِ من القاعدة', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('m392_');
      db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
      repos = Repositories(db);
      syncFlags.resetForTest();
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
      syncFlags.resetForTest();
    });

    test('البادئةُ تُرجع المطابقين مرتَّبين', () {
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '150AB',
      });
      repos.patients.upsertLocal({
        'id': 'ب',
        'name': 'ب',
        'file_code': '151CD',
      });
      repos.patients.upsertLocal({
        'id': 'ج',
        'name': 'ج',
        'file_code': '260AB',
      });
      final rows = repos.patients.byFileCodePrefix('15');
      expect(rows.map((r) => r['file_code']).toList(), ['150AB', '151CD']);
    });

    test('🔴 والمكرَّرُ يظهر كلُّه — «مرات يكون مكرر»', () {
      // إخفاءُ الثاني يجعل المالكَ يفتح ملفاً ويظنّه الوحيد.
      db.execute(
        'INSERT INTO patients(id, name, file_code, _deleted) VALUES '
        "('أ','أ','150AB',0), ('ب','ب','150AB',0)",
      );
      final rows = repos.patients.byFileCodePrefix('150AB');
      expect(rows.length, 2, reason: '🔴 أُخفي أحدُ حاملَي الرقم');
    });

    test('ولا يُظهر المحذوفين، ويحترم الحدَّ الأعلى', () {
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '150AB',
      });
      repos.patients.delete('أ');
      expect(repos.patients.byFileCodePrefix('150'), isEmpty);
      for (var i = 0; i < 30; i++) {
        repos.patients.upsertLocal({
          'id': 'م$i',
          'name': 'م$i',
          'file_code': '${300 + i}AB',
        });
      }
      expect(repos.patients.byFileCodePrefix('3', limit: 5).length, 5);
    });

    test('وبادئةٌ فارغةٌ لا تُرجع كلَّ الملفات', () {
      repos.patients.upsertLocal({
        'id': 'أ',
        'name': 'أ',
        'file_code': '150AB',
      });
      expect(
        repos.patients.byFileCodePrefix('  '),
        isEmpty,
        reason: '🔴 قائمةٌ بكلِّ المرضى على أوّلِ محرفٍ يُمحى',
      );
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م392/ج — بناءُ النتائج من الصفوف', () {
    test('🔴 حاملانِ لرقمٍ واحدٍ يظهران **معاً**', () {
      // Code ownership requires the exact registry PID in the aggregate;
      // name-only fixtures must not authorize a namesake's file number.
      final map = buildPatientMap(
        [
          {'id': 'r-a', 'patient_id': 'P1', 'name': 'أ', 'clinic': 'ع1'},
          {'id': 'r-b', 'patient_id': 'P2', 'name': 'ب', 'clinic': 'ع1'},
        ],
        [],
        [],
      );
      final out = fileCodeSearchResults([
        {'id': 'P1', 'name': 'أ', 'file_code': '150AB'},
        {'id': 'P2', 'name': 'ب', 'file_code': '150AB'},
      ], patientMap: map);
      expect(
        out.map((r) => r.agg.name).toList(),
        ['أ', 'ب'],
        reason: '🔴 أُخفي أحدُ الحاملَين ⇒ يُفتح ملفٌّ ويُظنّ الوحيد',
      );
      expect(out.map((r) => r.patientId), ['P1', 'P2']);
    });

    test('ولا يتكرّر الصفُّ الواحدُ مرّتين', () {
      final map = buildPatientMap(
        [
          {'id': 'r-a', 'patient_id': 'P1', 'name': 'أ', 'clinic': 'ع1'},
        ],
        [],
        [],
      );
      final out = fileCodeSearchResults([
        {'id': 'P1', 'name': 'أ', 'file_code': '150AB'},
        {'id': 'P1', 'name': 'أ', 'file_code': '150AB'},
      ], patientMap: map);
      expect(out.length, 1);
      expect(out.single.patientId, 'P1');
    });

    test('الاسم وحده لا يثبت ملكية رقم الملف', () {
      final unresolved = {'legacy': PatientAgg('أ', 'ع1')};
      for (final row in [
        {'name': 'أ', 'file_code': '150AB'},
        {'id': 'P1', 'name': 'أ', 'file_code': '150AB'},
      ]) {
        expect(fileCodeSearchResults([row], patientMap: unresolved), isEmpty);
      }
    });

    test('ومَن لا مجموعةَ له (لا زيارات) لا يُخترع له صفّ', () {
      final out = fileCodeSearchResults([
        {'name': 'لا-أحد', 'file_code': '150AB'},
      ], patientMap: const {});
      expect(out, isEmpty);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م392/د — حرّاسُ المصدر: الأربعةُ مركَّبةٌ فعلاً', () {
    const add = 'lib/features/records/add_record_screen.dart';
    const qv = 'lib/features/patients/quick_visit_sheet.dart';
    const tab = 'lib/features/patients/patients_tab.dart';
    const shell = 'lib/features/shell/app_shell.dart';

    test('🔴 ① المربّعُ في ترويسةِ الورقة، و② الشرحُ تحت العنوان حُذف', () {
      final s = liveCode(add);
      final hdr = s.indexOf("widget.editEntry != null ? 'تعديل زيارة'");
      expect(hdr, greaterThan(-1), reason: 'ترويسةُ الورقة لم تُوجد');
      final block = s.substring(hdr, hdr + 1400);
      expect(
        block,
        contains('FileCodeBox('),
        reason: '🔴 المربّعُ لم ينتقل إلى الترويسة',
      );
      expect(
        s.contains('كل خيارات الإدخال — تُحفظ فوراً'),
        isFalse,
        reason: '🔴 الشرحُ تحت العنوان ما زال — طلبَ حذفَه صريحاً',
      );
    });

    test('🔴 ولا مربّعان في الورقة المضغوطة', () {
      // ظهرا مرّتين بنفس المفتاح فعلاً، وأمسكه اختبارُ م391.
      expect(
        liveCode(add),
        contains('if (!widget.compact && widget.editEntry == null)'),
        reason: '🔴 مربّعان بنفس المفتاح في شاشةٍ واحدة',
      );
    });

    test('والزيارةُ السريعةُ نقلته إلى ترويستها كذلك', () {
      final s = liveCode(qv);
      expect(
        s,
        contains('compact: true'),
        reason: 'بقي بسطرِ الشرحِ في مسلكٍ والآخرُ بلا شرح ⇒ اختلافٌ بصريّ',
      );
    });

    test('🔴 ③ زرُّ QR ببنيةِ زرِّ الفلترِ نفسِها', () {
      final s = liveCode(tab);
      // م412 — dart format أبقى المفتاح والـ borderRadius على سطرين متتاليين؛
      // نطابق القرب المرن لا سلسلةَ «مفتاح,\n  borderRadius» الهشّة حرفياً.
      final keyAt = s.indexOf("key: const Key('scan-file-code')");
      expect(keyAt, isNot(-1), reason: '🔴 زرُّ المسح غاب');
      final afterKey = s.substring(keyAt, keyAt + 120);
      expect(
        afterKey,
        contains('borderRadius'),
        reason: '🔴 عودةُ IconButton ⇒ مربّعٌ أوسعُ ورمزٌ صغيرٌ داخله',
      );
      // والرمزان بالحجم نفسِه فيتوازنان.
      expect(
        'size: 22'.allMatches(s).length,
        greaterThanOrEqualTo(2),
        reason: '🔴 الرمزان بحجمين مختلفين',
      );
    });

    test('🔴 ③/ب مغادرةُ تبويبِ السجلات تمسح البحث', () {
      final s = liveCode(shell);
      expect(
        s,
        contains('patientSearchProvider.notifier).state = \'\''),
        reason: '🔴 البحثُ يبقى بعد المغادرة ⇒ يعود فيجد قائمةً مرشَّحة',
      );
      expect(s, contains("tab.id != 'clinics'"));
    });

    // Phase4 replaced the aggregate tier. Verify its user-facing guarantees on
    // the real field/cards, not obsolete helper names or list-spread spelling.
    testWidgets('🔴 ④ اقتراحاتُ الرقمِ مركَّبةٌ في شاشة البحث', (tester) async {
      await mountFileSearch(tester, [
        {'id': 'P1', 'name': 'سالم محمود', 'file_code': '150AB'},
        {'id': 'P2', 'name': 'سالم محمود', 'file_code': '150AB'},
        {'id': 'P3', 'name': 'سالم محمود', 'file_code': '999CD'},
      ], '150AB');
      expect(renderedPatientIds(tester), ['P1', 'P2']);
      expect(find.byKey(const Key('server-hit-P1')), findsNothing);
      expect(find.byKey(const Key('server-hit-P2')), findsNothing);
      expect(find.textContaining('ملف 150AB'), findsNWidgets(2));
      await tester.tap(find.byKey(const Key('local-hit-P2')));
      await tester.pumpAndSettle();
      final profile = tester.widget<PatientProfileScreen>(
        find.byType(PatientProfileScreen),
      );
      expect(profile.patientId, 'P2');
      expect(profile.clinic, 'ع1');
    });

    testWidgets('واقتراحاتُ الرقمِ تسبق نتائجَ الاسم', (tester) async {
      await mountFileSearch(tester, [
        {'id': 'P1', 'name': 'Zulu Holder', 'file_code': '150AB'},
        {'id': 'P2', 'name': 'Zzz Holder', 'file_code': '150CD'},
        {'id': 'name-decoy', 'name': 'A150inside', 'file_code': '999CD'},
        {'id': 'exact-name', 'name': '150', 'file_code': '888CD'},
      ], '150');
      // Prefix code matches precede a contains-name match even when that name
      // sorts first alphabetically. Exact/prefix/contains ranking stays intact.
      final ids = renderedPatientIds(tester);
      expect(ids, ['exact-name', 'P1', 'P2', 'name-decoy']);
      expect(ids.indexOf('exact-name'), lessThan(ids.indexOf('P1')));
      expect(ids.indexOf('P1'), lessThan(ids.indexOf('name-decoy')));
      expect(ids.indexOf('P2'), lessThan(ids.indexOf('name-decoy')));
      expect(find.textContaining('ملف 150AB'), findsOneWidget);
      expect(find.textContaining('ملف 150CD'), findsOneWidget);
    });
  });
}

List<String> renderedPatientIds(WidgetTester tester) => [
  for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
    if (tile.key case ValueKey<String>(value: final key))
      if (key.startsWith('local-hit-') || key.startsWith('server-hit-'))
        key.substring(key.indexOf('-hit-') + 5),
];

Future<void> mountFileSearch(
  WidgetTester tester,
  List<JMap> patients,
  String query,
) async {
  syncFlags.resetForTest();
  final directory = Directory.systemTemp.createTempSync('m392_widget_');
  addTearDown(() {
    directory.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });
  final db = LocalDb.open(':memory:');
  addTearDown(db.close);
  final repos = Repositories(db);
  final transport = FakeSyncServer();
  repos.settings.set('app.config', {
    'clinics': ['ع1'],
    'services': ['حشو'],
    'payments': ['كاش'],
  });
  for (final patient in patients) {
    final row = {...patient, 'clinic': 'ع1'};
    db.execute(
      'INSERT INTO patients(id,name,phone,file_code,clinic_id,data,_deleted) '
      'VALUES(?,?,?,?,?,?,0)',
      [row['id'], row['name'], '', row['file_code'], 'ع1', jsonEncode(row)],
    );
  }
  final container = ProviderContainer(
    overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(directory.path),
      localDbProvider.overrideWithValue(db),
      reposProvider.overrideWithValue(repos),
      transportProvider.overrideWithValue(transport),
      cloudConfigProvider.overrideWithValue(null),
      supabaseAuthProvider.overrideWithValue(null),
      syncContextProvider.overrideWithValue(
        SyncContext(
          db: db,
          repos: repos,
          transport: transport,
          isOnline: () => false,
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
  });
  tester.view.physicalSize = const Size(440, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: Scaffold(body: PatientsTab())),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.enterText(find.byKey(const Key('patient-search')), query);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 650));
  await tester.pump();
}
