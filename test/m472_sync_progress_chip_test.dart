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
      syncActivityProvider.overrideWith((ref) => (rows: 150, active: true)),
    ]);
    addTearDown(c.dispose);

    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(home: Scaffold(body: SyncProgressChip())),
    ));
    expect(find.textContaining('150'), findsOneWidget);
    expect(find.byKey(const Key('shell-sync-progress')), findsOneWidget);

    // استقرّت المزامنة ⇒ الشريحةُ تختفي (لا ضجيج).
    c.read(syncActivityProvider.notifier).state = (rows: 150, active: false);
    await t.pump();
    expect(find.byKey(const Key('shell-sync-progress')), findsNothing);
  });
}
