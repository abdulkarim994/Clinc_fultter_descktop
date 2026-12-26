/// م342 — 🔴 **نافذةُ الإدخال على المكتب: أرحبُ وأسرعُ بلوحة المفاتيح**
///
/// ## طلبُ المالك (2026-09-03)
///
/// «أريد تصميم جديد لشاشة إدخال الكمبيوتر أحسها مضغوطة شوية ومافيها سرعة
/// بالإضافة البيانات».
///
/// ## القياسُ قبل التغيير
///
/// * عرضُ اللوح `screen.width × .52` بسقف 840 ⇒ **832** على شاشة 1600.
/// * حشوُ الحقول 13 عمودياً، وفواصلُ الأقسام 10.
/// * لا اختصاراتَ حفظ: الحفظُ بالماوس فقط، وEnter لا ينقل التركيز.
///
/// ## ما يحرسه هذا الملف
///
/// §أ العرضُ ≥ 940 على 1600 (ولا يملأ الشاشة: ≤ 1100).
/// §ب Ctrl+Enter يحفظ (ويُغلق كالزرّ) · Ctrl+Shift+Enter يحفظ ويُبقي اللوح.
/// §ج الحقولُ النصيةُ الأفقيةُ تنقل التركيزَ بـEnter (`TextInputAction.next`)
///    والحشوُ أرحب — حرّاسُ مصدرٍ لأنّ الرسمَ لا يُرى في الحاوية.
/// §د رأسُ اللوح يُعلن الاختصارات — فالسرعةُ لا تُكتشف بالصدفة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/desktop/widgets/add_record_dock.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

String _live(String p) => File(p)
    .readAsLinesSync()
    .where((l) {
      final t = l.trimLeft();
      return !t.startsWith('//') && !t.startsWith('///');
    })
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late ProviderContainer probe;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m342_'));
  tearDown(() {
    debugForceDesktopUi = null;
    probe.dispose();
    tmp.deleteSync(recursive: true);
  });

  List<Override> ov() => [
    staffAdminSession(),
    dbDirProvider.overrideWithValue(tmp.path),
  ];

  Future<void> boot(WidgetTester t) async {
    debugForceDesktopUi = true;
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final c0 = ProviderContainer(overrides: ov());
    final auth = c0.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    c0.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1'],
      'services': ['حشو', 'قلع'],
      'payments': ['كاش', 'تحويل'],
    });
    c0.dispose();
    probe = ProviderContainer(overrides: ov());
    await t.pumpWidget(
      ProviderScope(overrides: ov(), child: const DentalApp()),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(find.byType(AddRecordSidePanel), findsOneWidget);
  }

  Future<void> ctrlEnter(WidgetTester t, {bool shift = false}) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    if (shift) await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    if (shift) await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
  }

  int records() => probe.read(reposProvider).records.count();

  testWidgets(
    'explicit lookup selects only the requested clinic and fills the exact phone and file',
    (t) async {
      await boot(t);
      final container = ProviderScope.containerOf(
        t.element(find.byType(AddRecordSidePanel)),
        listen: false,
      );
      final repos = container.read(reposProvider);
      for (final id in ['one', 'two']) {
        repos.patients.upsert({
          'id': id,
          'name': 'نور الهدى',
          'phone': id == 'one' ? '0912345678' : '0922113344',
          'clinic_id': id == 'one' ? 'ع1' : 'ع2',
          'file_code': id == 'one' ? '100XJ' : '102XJ',
        });
      }
      final name = find.byKey(const Key('rec-name'));
      final phone = find.byKey(const Key('rec-phone'));
      final lookup = find.byKey(const Key('entry-patient-search'));
      await t.enterText(name, 'نور');
      await t.pumpAndSettle();
      expect(find.byKey(const Key('rec-suggest-نور الهدى')), findsNothing);
      expect(t.widget<TextField>(phone).controller!.text, isEmpty);
      expect(lookup, findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.f2);
      await t.pumpAndSettle();
      expect(find.byKey(const Key('entry-hit-two')), findsNothing);
      await t.tap(find.byKey(const Key('entry-hit-one')));
      await t.pumpAndSettle();
      expect(t.widget<TextField>(name).controller!.text, 'نور الهدى');
      expect(t.widget<TextField>(phone).controller!.text, '0912345678');
      expect(find.text('100XJ'), findsWidgets);
      expect(
        t.widget<TextField>(find.byKey(const Key('rec-amount'))).focusNode!.hasFocus,
        isTrue,
      );
      await t.enterText(phone, '091234');
      await t.pumpAndSettle();
      expect(find.text('100XJ'), findsNothing);
      await t.tap(lookup);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('entry-hit-one')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const Key('rec-amount')), '80');
      await ctrlEnter(t);
      expect(repos.records.getAll().single['patient_id'], 'one');
    },
  );

  group('م342/أ — العرض', () {
    testWidgets('🔴 اللوحُ أرحب: ≥ 940 على شاشة 1600 ولا يملأها', (t) async {
      await boot(t);
      final w = t.getRect(find.byType(AddRecordSidePanel)).width;
      expect(
        w,
        greaterThanOrEqualTo(940),
        reason: '🔴 العرضُ $w — «مضغوطة شوية» كما قال المالك (كان 832)',
      );
      expect(w, lessThanOrEqualTo(1100), reason: 'لا يملأ الشاشة');
    });
  });

  group('م342/ب — الحفظُ بلوحة المفاتيح', () {
    testWidgets('two consecutive visits keep focus and clear patient data', (
      t,
    ) async {
      await boot(t);
      final before = records();
      final name = find.byKey(const Key('rec-name'));
      final phone = find.byKey(const Key('rec-phone'));
      final amount = find.byKey(const Key('rec-amount'));
      for (int i = 1; i <= 2; i++) {
        await t.enterText(name, i == 1 ? 'ريم سمير' : 'ليلى نور');
        await t.enterText(phone, '091234567$i');
        await t.enterText(amount, '150');
        await t.pumpAndSettle();
        await ctrlEnter(t, shift: true);
        expect(records(), before + i);
        expect(find.text('تم الحفظ في هذه الجلسة  •  $i'), findsOneWidget);
        for (final field in [name, phone, amount]) {
          expect(t.widget<TextField>(field).controller!.text, isEmpty);
        }
        expect(t.widget<TextField>(name).focusNode!.hasFocus, isTrue);
      }
    });

    testWidgets('🔴 Ctrl+Enter يحفظ ويُغلق كالزرّ', (t) async {
      await boot(t);
      final before = records();
      await t.enterText(find.byKey(const Key('rec-name')), 'مريض لوحة');
      await t.enterText(find.byKey(const Key('rec-amount')), '150');
      await t.pumpAndSettle();
      await ctrlEnter(t);
      expect(records(), before + 1, reason: '🔴 Ctrl+Enter لم يحفظ شيئاً');
      expect(
        find.byType(AddRecordSidePanel),
        findsNothing,
        reason: 'الحفظُ العاديُّ يُغلق اللوح — كالزرّ حرفاً',
      );
    });

    testWidgets('🔴 Ctrl+Shift+Enter يحفظ ويُبقي اللوحَ للتالي', (t) async {
      await boot(t);
      final before = records();
      await t.enterText(find.byKey(const Key('rec-name')), 'مريض لوحة ٢');
      await t.enterText(find.byKey(const Key('rec-amount')), '80');
      await t.pumpAndSettle();
      await ctrlEnter(t, shift: true);
      expect(records(), before + 1, reason: '🔴 لم يحفظ');
      expect(
        find.byType(AddRecordSidePanel),
        findsOneWidget,
        reason: '🔴 اللوحُ أُغلق رغم «حفظٌ وإضافة»',
      );
    });
  });

  group('م342/ج — حرّاسُ المصدر (الرسمُ لا يُرى في الحاوية)', () {
    test('🔴 حقولُ الأفقيّ تنقل التركيزَ بـEnter، والحشوُ أرحب', () {
      final live = _live('lib/features/records/add_record_screen.dart');
      final s = live.indexOf('Widget _horizontalBody(');
      expect(s, greaterThan(0));
      final body = live.substring(s, live.indexOf('\n  }\n', s));
      final nexts = RegExp(
        r'textInputAction: TextInputAction\.next',
      ).allMatches(body).length;
      expect(
        nexts,
        greaterThanOrEqualTo(3),
        reason:
            '🔴 $nexts فقط — الاسمُ والهاتفُ والقيمةُ يجب أن تنقل التركيزَ '
            'بـEnter؛ «مافيها سرعة بالإضافة» كما قال المالك',
      );
      expect(
        body.contains('vertical: 16'),
        isTrue,
        reason: '🔴 حشوُ الحقول ما زال 13 — «مضغوطة»',
      );
      expect(
        body.contains('CallbackShortcuts'),
        isTrue,
        reason: '🔴 لا اختصاراتَ حفظٍ في الأفقيّ',
      );
    });

    test('🔴 العرضُ الافتراضيُّ للوح 60% بسقفٍ أعلى', () {
      final live = _live('lib/features/desktop/widgets/add_record_dock.dart');
      expect(
        live.contains('screen.width * .60'),
        isTrue,
        reason: '🔴 ما زال .52',
      );
    });
  });

  group('م342/د — رأسُ اللوح يُعلن الاختصارات', () {
    testWidgets('النصُّ يذكر Ctrl+Enter', (t) async {
      await boot(t);
      expect(
        find.textContaining('Ctrl+Enter'),
        findsWidgets,
        reason: '🔴 السرعةُ لا تُكتشف بالصدفة — الرأسُ يُعلنها',
      );
    });
  });
}
