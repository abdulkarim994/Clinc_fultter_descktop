/// م-تبديل — **التقدّمُ مكانَ الاسمِ** (قرارُ المالك).
///
/// ## ما يُحرَس
/// 1. ضخمةٌ (merged>10) ⇒ نصُّ التقدّمِ مكانَ الاسمِ **بالأسلوبِ نفسِه
///    حرفياً** (كائنُ الـstyle ذاتُه — الحجمُ والتفاصيلُ مطابقةٌ تماماً).
/// 2. صفرٌ أو 1–10 ⇒ الاسمُ باقٍ ولا وميضَ (العتبةُ على مدمَجِ الدورةِ لا
///    على التراكميّ الذي لا يُصفَّر).
/// 3. الاستقرارُ ⇒ عودةُ الاسمِ (fade) — لا علوقَ لنصِّ التحميل.
/// 4. العتبةُ نفسُها: `kSyncSwapMinRows == 10`.
library;

import 'package:dental_clinic_flutter/app/providers.dart'
    show syncActivityProvider;
import 'package:dental_clinic_flutter/features/shell/sync_name_swap.dart'
    show SyncNameSwap, kSyncSwapMinRows;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const nameStyle =
      TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700);

  Future<void> pumpSwap(
      WidgetTester t, ProviderContainer c, String name) async {
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 300,
            child: SyncNameSwap(name: name, style: nameStyle),
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
  }

  ProviderContainer containerWith(
      {required int rows, required bool active, required int merged}) {
    final c = ProviderContainer(overrides: [
      syncActivityProvider.overrideWith(
          (ref) => (rows: rows, active: active, merged: merged)),
    ]);
    addTearDown(c.dispose);
    return c;
  }

  test('العتبةُ: 10 كما أُمرت', () {
    expect(kSyncSwapMinRows, 10);
  });

  testWidgets('ضخمةٌ ⇒ التقدّمُ مكانَ الاسمِ بالأسلوبِ نفسِه', (t) async {
    final c = containerWith(rows: 1520, active: true, merged: 1500);
    await pumpSwap(t, c, 'الصفوة');
    expect(find.textContaining('1520'), findsOneWidget);
    expect(find.text('الصفوة'), findsNothing,
        reason: '🔴 الاسمُ يجب أن يتلاشى أثناء العرض');
    // الأسلوبُ مطابقٌ تماماً: كائنُ الـstyle ذاتُه.
    final shown =
        t.widget<Text>(find.textContaining('1520'));
    expect(shown.style, nameStyle);
    expect(shown.maxLines, 1);
    expect(shown.overflow, TextOverflow.ellipsis);
  });

  testWidgets('صفرٌ أو 1–10 ⇒ الاسمُ باقٍ ولا وميض', (t) async {
    for (final m in [0, 1, 10]) {
      final c = containerWith(rows: m, active: true, merged: m);
      await pumpSwap(t, c, 'الصفوة');
      expect(find.text('الصفوة'), findsOneWidget,
          reason: '🔴 merged=$m يجب ألّا يُظهر التقدّم');
      expect(find.textContaining('جارٍ التحميل'), findsNothing);
    }
  });

  testWidgets('الاستقرارُ ⇒ عودةُ الاسم', (t) async {
    final c = containerWith(rows: 1520, active: true, merged: 1500);
    await pumpSwap(t, c, 'الصفوة');
    expect(find.textContaining('1520'), findsOneWidget);
    c.read(syncActivityProvider.notifier).state =
        (rows: 1520, active: false, merged: 0);
    await t.pumpAndSettle();
    expect(find.text('الصفوة'), findsOneWidget,
        reason: '🔴 الاسمُ لم يعد بعد الاستقرار');
    expect(find.textContaining('جارٍ التحميل'), findsNothing);
  });
}
