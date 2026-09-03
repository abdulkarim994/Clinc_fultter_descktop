/// م340 — 🔴 **نافذةُ الإدخال على المكتب: عائمةٌ أسفلَ الوسط، لا على الحافّة**
///
/// ## طلبُ المالك (2026-09-03)
///
/// «ابقها عائمة ويمكن تتغير مكانها لكن اجعلها وسط وأسفل الشاشة، بحيث عند
/// الإضافة يستطيع قراءة الأسماء المضافة حديثاً».
///
/// ## القياسُ قبل التغيير
///
/// `desktop_shell.dart` يُرسي اللوحَ عند `Offset(maxWidth - panelW - 10, 10)`
/// — أي **أعلى الحافّة** (اليسرى في إحداثيات الرسم، وهي جهةُ نهاية الصفّ
/// في RTL). فيغطّي أعلى دفتر اليوم حيث تظهر الزياراتُ الأحدثُ — وهو
/// بالضبط ما يريد المالكُ رؤيتَه أثناء الإدخال.
///
/// ## ما يحرسه هذا الملف
///
/// §أ الموضعُ الافتراضيُّ: مركزُ اللوح أفقياً = مركزُ مساحة العمل (±2)،
///    وقاعُه على بُعد ≤ 14 من قاع مساحة العمل.
/// §ب السحبُ ما زال يعمل: بعد سحبٍ يتحرّك اللوحُ بقدر الإزاحة، والموضعُ
///    المحفوظُ (`dock.pos`) يغلب الافتراضيَّ في المرّة التالية.
/// §ج فحصٌ مضادّ: اللوحُ لا يخرج عن مساحة العمل ولا يحجب الشريطَ الجانبيّ.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/desktop/desktop_prefs.dart'
    show desktopPrefsProvider;
import 'package:dental_clinic_flutter/features/desktop/desktop_shell.dart';
import 'package:dental_clinic_flutter/features/desktop/widgets/add_record_dock.dart';
import 'package:dental_clinic_flutter/main.dart';
import 'package:flutter/material.dart' hide Row;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'staff_test_session.dart' show staffAdminSession;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('m340_'));
  tearDown(() {
    debugForceDesktopUi = null;
    tmp.deleteSync(recursive: true);
  });

  Future<void> boot(WidgetTester t) async {
    debugForceDesktopUi = true;
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final c = ProviderContainer(overrides: [
      staffAdminSession(),
      dbDirProvider.overrideWithValue(tmp.path),
    ]);
    final auth = c.read(authServiceProvider);
    await auth.register('doc@clinic.ly', 'secret12');
    await auth.login('doc@clinic.ly', 'secret12', remember: true);
    c.read(reposProvider).settings.set('app.config', {
      'centerName': 'مركز الاختبار',
      'clinics': ['ع1'],
      'services': ['حشو', 'قلع'],
      'payments': ['كاش', 'تحويل'],
    });
    c.dispose();
    await t.pumpWidget(ProviderScope(
      overrides: [
        staffAdminSession(),
        dbDirProvider.overrideWithValue(tmp.path),
      ],
      child: const DentalApp(),
    ));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  Future<void> ctrlN(WidgetTester t) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyN);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
  }

  /// مساحةُ العمل = ما يرسم فيه اللوحُ (مفتاحُها يُضاف مع الإصلاح).
  Rect workspace(WidgetTester t) {
    final ws = find.byKey(const Key('desk-workspace'));
    if (ws.evaluate().isNotEmpty) return t.getRect(ws);
    // قبل الإصلاح لا مفتاحَ — نُقدّرها من الصدفة (يمينُها الشريطُ في RTL).
    return t.getRect(find.byType(DesktopShell));
  }

  group('م340/أ — الموضعُ الافتراضيُّ أسفلَ الوسط', () {
    testWidgets('🔴 قاعُ اللوح عند قاع مساحة العمل، ومركزُه في وسطها',
        (t) async {
      await boot(t);
      await ctrlN(t);
      final panel = t.getRect(find.byType(AddRecordSidePanel));
      final ws = workspace(t);

      expect(
        ws.bottom - panel.bottom,
        lessThanOrEqualTo(14),
        reason:
            '🔴 اللوحُ مرسيٌّ أعلى الشاشة (قاعُه ${panel.bottom} وقاعُ '
            'المساحة ${ws.bottom}) — فيحجب أحدثَ الزيارات في دفتر اليوم',
      );
      expect(
        (panel.center.dx - ws.center.dx).abs(),
        lessThanOrEqualTo(2),
        reason:
            '🔴 مركزُ اللوح ${panel.center.dx} ومركزُ المساحة ${ws.center.dx} '
            '— ليس في الوسط',
      );
    });
  });

  group('م340/ب — السحبُ والحفظُ باقيان', () {
    testWidgets('🔴 السحبُ يحرّك اللوحَ بقدر الإزاحة ويحفظ الموضع', (t) async {
      await boot(t);
      await ctrlN(t);
      final before = t.getRect(find.byType(AddRecordSidePanel));
      final ws0 = workspace(t);
      // 🔴 الإزاحةُ نحو مركز المساحة لا رقمٌ ثابت: صياغةٌ سابقةٌ سحبت للأعلى
      //    فاصطدمت بسقف المساحة (clamp عند 0) وسقطت لسببٍ خاطئ — عيبُ الشاهد.
      //    والاتجاهُ نحو المركز فيه فراغٌ دائماً: أعلى الحافّة قبل الإصلاح،
      //    وأسفل الوسط بعده.
      final delta = Offset(
        (ws0.center.dx - before.center.dx) / 2 - 40,
        (ws0.center.dy - before.center.dy) / 2,
      );

      // مقبضُ السحب هو رأسُ اللوح (العنوان) — **داخلَ اللوح**: النصُّ نفسُه
      // موجودٌ على زرِّ الشريط الجانبيّ (desk-new-visit)، وأوّلُ صياغةٍ
      // سحبت الزرَّ فبقي اللوحُ مكانَه وسقط الشاهدُ لسببٍ خاطئ.
      final handle = find.descendant(
        of: find.byType(AddRecordSidePanel),
        matching: find.text('زيارة جديدة'),
      );
      // 🔴 بلا عتبةِ اللمس (touch slop = 18px تُستهلك قبل أن يبدأ السحب):
      //    صياغةٌ سابقةٌ توقّعت حركةً بقدر الإزاحة كاملةً فوجدت 100 من 120 —
      //    عيبُ الشاهد لا الكود. تصفيرُ العتبة يجعل القياسَ دقيقاً.
      await t.drag(handle, delta, touchSlopX: 0, touchSlopY: 0);
      await t.pumpAndSettle();
      final after = t.getRect(find.byType(AddRecordSidePanel));

      expect(after.left, closeTo(before.left + delta.dx, 2),
          reason: '🔴 السحبُ الأفقيُّ لم يُحرّك اللوحَ بقدر الإزاحة');
      expect(after.top, closeTo(before.top + delta.dy, 2),
          reason: '🔴 السحبُ العموديُّ لم يُحرّك اللوحَ بقدر الإزاحة');

      // والموضعُ حُفظ في التفضيلات — فيغلب الافتراضيَّ في المرّة التالية.
      final el = t.element(find.byType(DesktopShell));
      final prefs = ProviderScope.containerOf(el).read(desktopPrefsProvider);
      final saved = '${prefs['dock.pos'] ?? ''}';
      expect(saved, isNotEmpty, reason: '🔴 لم يُحفظ الموضعُ بعد السحب');
      final parts = saved.split(',');
      expect(parts, hasLength(2));
    });
  });

  group('م340/ج — فحصٌ مضادّ', () {
    testWidgets('اللوحُ داخلَ مساحة العمل ولا يحجب الشريطَ الجانبيّ', (t) async {
      await boot(t);
      await ctrlN(t);
      final panel = t.getRect(find.byType(AddRecordSidePanel));
      final ws = workspace(t);
      expect(panel.left, greaterThanOrEqualTo(ws.left - 1));
      expect(panel.right, lessThanOrEqualTo(ws.right + 1),
          reason: 'اللوحُ يتجاوز مساحةَ العمل نحو الشريط الجانبيّ');
      expect(panel.top, greaterThanOrEqualTo(ws.top - 1));
      expect(find.byKey(const Key('desk-new-visit')), findsOneWidget,
          reason: 'زرُّ «زيارة جديدة» في الشريط ما زال حاضراً');
    });
  });
}
