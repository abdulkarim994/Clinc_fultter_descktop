/// نافذة الزيارة في مساحة عمل سطح المكتب. اختبارات الفتح والإغلاق
/// وتغيير حجم النافذة وعزل أزرار الحفظ عن تمرير المحتوى.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_shell.dart';
import 'package:dental_clinic_flutter/features/desktop/widgets/add_record_dock.dart';
import 'package:dental_clinic_flutter/features/records/add_record_screen.dart'
    show AddRecordScreen;
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('dock_'));
  tearDown(() {
    debugForceDesktopUi = null;
    tmp.deleteSync(recursive: true);
  });

  Future<void> boot(WidgetTester tester) async {
    debugForceDesktopUi = true;
    tester.view.physicalSize = const Size(1600, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ]);
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    c.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'extraRevenueTypes': {
        'opg': {'name': 'صور OPG', 'price': 20, 'enabled': true},
        'brush': {'name': 'فرشاة', 'price': 12.35, 'enabled': true, 'kind': 'pharmacy'},
      },
      'clinics': ['ع1'],
      'services': ['حشو', 'قلع', 'تركيبات'],
      'payments': ['كاش', 'تحويل'],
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
  }

  Future<void> sendCtrlN(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  testWidgets('Ctrl+N يفتح اللوح الجانبي بعنوان «زيارة جديدة»',
      (tester) async {
    await boot(tester);
    expect(find.byType(AddRecordSidePanel), findsNothing);
    await sendCtrlN(tester);
    expect(find.byType(AddRecordSidePanel), findsOneWidget);
    expect(find.byType(AddRecordScreen), findsOneWidget);
    expect(find.byKey(const Key('dock-title')), findsOneWidget);
    expect(find.text('زيارة جديدة'), findsWidgets);
  });

  testWidgets('Alt shortcuts keep the dock and isolate unsaved fields', (t) async {
    await boot(t);
    await sendCtrlN(t);
    final dock = find.byType(AddRecordSidePanel);
    final frame = t.getRect(dock);
    Future<void> switchTo(LogicalKeyboardKey key) async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await t.sendKeyEvent(key);
      await t.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await t.pumpAndSettle();
      expect(t.getRect(dock), frame);
    }
    await t.enterText(find.byKey(const Key('rec-name')), 'هند');
    await switchTo(LogicalKeyboardKey.digit2);
    await t.enterText(find.byKey(const Key('entry-expense-title')), 'كهرباء');
    await switchTo(LogicalKeyboardKey.digit3);
    expect(find.byKey(const Key('revenue-patient-name')), findsOneWidget);
    await t.tap(find.text('الصيدلية'));
    await t.pumpAndSettle();
    final note = find.byKey(const Key('revenue-note'));
    expect(t.getBottomRight(note).dy,
        lessThan(t.getTopLeft(find.byKey(const Key('anal-reg-edit-save'))).dy));
    await switchTo(LogicalKeyboardKey.digit1);
    expect(t.widget<TextField>(find.byKey(const Key('rec-name'))).controller!.text, 'هند');
    expect(t.takeException(), isNull);
  });

  testWidgets('resize preserves the draft and keeps save inside the workspace',
      (tester) async {
    await boot(tester);
    await sendCtrlN(tester);
    final name = find.byKey(const Key('rec-name'));
    await tester.enterText(name, 'ليلى نور');
    for (final size in const [Size(1024, 720), Size(900, 620), Size(1366, 768)]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.widget<TextField>(name).controller!.text, 'ليلى نور');
      final space = tester.getRect(find.byKey(const Key('desk-workspace')));
      final panel = tester.getRect(find.byType(AddRecordSidePanel));
      final save = find.byKey(const Key('rec-save'));
      expect(space.contains(panel.topLeft), isTrue);
      expect(space.contains(panel.bottomRight), isTrue);
      expect(save.hitTestable(), findsOneWidget);
      expect(panel.contains(tester.getRect(save).bottomRight), isTrue);
      if (size.width == 1024) {
        expect(find.byKey(const Key('rec-debt-toggle')).hitTestable(), findsOneWidget);
      }
    }
  });

  testWidgets('Esc يغلق اللوح الجانبي', (tester) async {
    await boot(tester);
    await sendCtrlN(tester);
    expect(find.byType(AddRecordSidePanel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AddRecordSidePanel), findsNothing);
    expect(find.byType(AddRecordScreen), findsNothing);
  });

  testWidgets('زر إغلاق اللوح (dock-close) يغلقه', (tester) async {
    await boot(tester);
    await sendCtrlN(tester);
    expect(find.byType(AddRecordSidePanel), findsOneWidget);
    await tester.tap(find.byKey(const Key('dock-close')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(AddRecordSidePanel), findsNothing);
  });

  testWidgets('كل حقول عقد «د» موجودة داخل اللوح بمفاتيحها', (tester) async {
    await boot(tester);
    await sendCtrlN(tester);
    for (final k in [
      'rec-date',
      'rec-clinic',
      'rec-phone',
      'rec-name',
      'rec-service',
      'rec-amount',
      'rec-calc',
      'rec-payment-seg',
      'rec-debt-toggle',
      'rec-report-open',
      'rec-medical-open',
      'rec-notes',
      'rec-save',
      'rec-today',
    ]) {
      expect(find.byKey(Key(k)), findsOneWidget,
          reason: 'الحقل $k مفقود من لوح عقد «د»');
    }
    // مفاتيح عقد «ج» المستبدلة + شريط الدفع المكرر (م146/هـ) يجب ألا تعود.
    for (final gone in [
      'rec-payment',
      'rec-debt',
      'rec-report-tgl',
      'rec-debtpay-seg',
      // م167 — شريحة «موعد» حُذفت نهائياً (قرار المالك).
      'rec-followup',
    ]) {
      expect(find.byKey(Key(gone)), findsNothing,
          reason: 'المفتاح القديم $gone عاد للظهور — عقد «د» استبدله');
    }
  });

  testWidgets('الحاسبة زرٌّ صغير داخل حقل القيمة نفسه', (tester) async {
    await boot(tester);
    await sendCtrlN(tester);
    final amountBox = tester.getRect(find.byKey(const Key('rec-amount')));
    final calcCenter = tester.getCenter(find.byKey(const Key('rec-calc')));
    expect(amountBox.contains(calcCenter), isTrue,
        reason: 'زر الحاسبة يجب أن يسكن داخل حدود حقل القيمة (suffix)');
  });

  testWidgets(
      'تسجيل دين يكشف الدفعة الأولى دون تحريك النافذة أو أزرار الحفظ',
      (tester) async {
    await boot(tester);
    tester.view.physicalSize = const Size(1600, 1300);
    await tester.pump();
    await sendCtrlN(tester);
    final panel = find.byType(AddRecordSidePanel);
    final firstPay = find.byKey(const Key('rec-firstpay'));
    final save = find.byKey(const Key('rec-save'));
    final before = tester.getRect(panel);
    final button = tester.getRect(save);
    expect(firstPay, findsNothing);
    expect(before.height, lessThan(1000));
    await tester.tap(find.byKey(const Key('rec-debt-toggle')));
    await tester.pumpAndSettle();
    expect(firstPay.hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('rec-debtpay-seg')), findsNothing);
    expect(find.text('الدفعة الأولى (كاش)'), findsOneWidget);
    expect(tester.getRect(panel), before);
    expect(tester.getRect(save), button);
    await tester.tap(find.byKey(const Key('rec-debt-toggle')));
    await tester.pumpAndSettle();
    expect(firstPay, findsNothing);
    expect(tester.getRect(panel), before);
  });

  testWidgets('اللوح يطفو فوق مساحة العمل ولا يحجب الشِل ولا الشريط الجانبي',
      (tester) async {
    await boot(tester);
    await sendCtrlN(tester);
    expect(find.byType(DesktopShell), findsOneWidget);
    // الشريط الجانبي (زر زيارة جديدة) ما يزال ظاهراً — اللوح لا يغطيه.
    expect(find.byKey(const Key('desk-new-visit')), findsOneWidget);
    // اللوح أسفل الهيدر وأضيق من الشاشة (جزء من الجدول يبقى مرئياً).
    final rect = tester.getRect(find.byType(AddRecordSidePanel));
    expect(rect.top, greaterThan(0));
    // Compare against the real workspace: the approved wide design has no
    // fixed 1100px ceiling, but must leave the sidebar and app header visible.
    final workspace = tester.getRect(find.byKey(const Key('desk-workspace')));
    expect(rect.width, lessThan(workspace.width));
    expect(rect.left, greaterThanOrEqualTo(workspace.left));
    expect(rect.right, lessThanOrEqualTo(workspace.right));
    expect(rect.top, greaterThanOrEqualTo(workspace.top));
    expect(rect.bottom, lessThanOrEqualTo(workspace.bottom));
  });
}
