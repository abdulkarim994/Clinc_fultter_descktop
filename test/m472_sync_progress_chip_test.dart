/// م472/P0 — **شاهدُ شريحة التقدّم**: تظهر بالعدد أثناء العمل وتختفي عند الاستقرار.
///
/// ## لماذا
/// الشريحةُ هي **الوجهُ المرئيُّ** لمؤشّر التقدّم أمام المستخدم. فلا يكفي أنّ
/// العدّادَ التراكميَّ صحيحٌ في المحرّك (مثبَتٌ في `m472_sync_progress_test`) —
/// بل يُثبَت أنّ الواجهةَ **تعرضه حين تعمل وتُخفيه حين تستقرّ**، لا عكسَ ذلك
/// (شريحةٌ دائمةٌ ضجيجٌ لا تقدّم).
library;

import 'package:dental_clinic_flutter/app/providers.dart'
    show syncActivityProvider;
import 'package:dental_clinic_flutter/features/shell/sync_progress_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('تظهر بالعدد أثناء العمل، وتختفي عند الاستقرار', (t) async {
    final c = ProviderContainer(overrides: [
      syncActivityProvider.overrideWith((ref) => (rows: 150, active: true, merged: 150)),
    ]);
    addTearDown(c.dispose);

    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(home: Scaffold(body: SyncProgressChip())),
    ));
    // الإدخالُ في الـOverlay يتمّ بعد الإطار — نبضةٌ زائدةٌ للرسم.
    await t.pump();
    expect(find.textContaining('150'), findsOneWidget);
    expect(find.byKey(const Key('shell-sync-progress')), findsOneWidget);

    // 🔴 بصفرِ بصمةٍ في التخطيط: الويدجتُ نفسُه لا مساحةَ له أبداً —
    // اسمُ المركزِ لا يُزاحَم مهما كان الرقم.
    expect(t.getSize(find.byType(SyncProgressChip)), Size.zero);

    // 🔴 الخطُّ Qomra بوزنٍ ثقيلٍ ولونٍ كريميٍّ — وبلا حبّةٍ ذهبية.
    final label = t.widget<Text>(find.byKey(const Key('shell-sync-progress')));
    expect(label.style?.fontFamily, 'Qomra');
    expect(label.style?.fontWeight, FontWeight.w700);
    expect(label.style?.color, const Color(0xFFF3EAD3));
    expect(
        find.ancestor(
            of: find.byKey(const Key('shell-sync-progress')),
            matching: find.byWidgetPredicate((w) =>
                w is Container &&
                w.decoration is BoxDecoration &&
                (w.decoration as BoxDecoration).color != null &&
                    (w.decoration as BoxDecoration).color!.a > 0.01)),
        findsNothing,
        reason: '🔴 حبّةُ خلفيةٍ — ممنوعةٌ بقرار المالك');

    // استقرّت المزامنة ⇒ الشريحةُ تختفي (لا ضجيج).
    c.read(syncActivityProvider.notifier).state = (rows: 150, active: false, merged: 150);
    await t.pump();
    await t.pump();
    expect(find.byKey(const Key('shell-sync-progress')), findsNothing);
    expect(t.getSize(find.byType(SyncProgressChip)), Size.zero);
  });
}
