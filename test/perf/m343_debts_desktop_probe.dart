/// م343 — **مسبارُ بطء تبويب الديون على المكتب** (بلاغُ المالك 2026-09-03).
///
/// البلاغ: «فتح تبويب الدين فيه ثقل وبطء عند فتح من الكمبيوتر» — حساب
/// `ibabd981@gmail.com`. وحجمُه المقيسُ على الخادم (عدٌّ تجميعيٌّ بلا صفوف):
/// **1,600 ديناً · 8,513 سجلاً · 1,401 تركيبة · 20,147 صفاً** — أي حسابُ م222.
///
/// ## ما لا نفترضه
///
/// الشاشةُ تقرأ من `debtsOnlyProvider` (الديونُ **وحدَها**، بقرار المالك لا
/// تُقصَر) — فالعلّةُ ليست القراءةَ الكاملةَ للجداول الثلاثة. أين إذن؟
/// يُقاس كلُّ جزءٍ على حِدة على حجمه بالضبط:
///
///   ١) `repos.debts.getAll()` — القراءةُ وفكُّ JSON.
///   ٢) `sortByDateNewest` على 1,600 دَين.
///   ٣) أوّلُ إطارٍ للشاشة كاملةً (`DesktopDebtsScreen`).
///   ٤) نقرةٌ على دَينٍ (فتحُ لوحة التفصيل).
///
///     flutter test --no-pub test/perf/m343_debts_desktop_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart'
    show dbDirProvider, reposProvider;
import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show sortByDateNewest;
import 'package:dental_clinic_flutter/features/desktop/desktop_gate.dart';
import 'package:dental_clinic_flutter/features/desktop/screens/debts_desktop.dart'
    show DesktopDebtsScreen;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../finance/money_db_fixture.dart';
import '../staff_test_session.dart' show staffAdminSession;

int _med(List<int> xs) => (xs.toList()..sort())[xs.length ~/ 2];
String _ms(int us) => (us / 1000).toStringAsFixed(1);

void main() {
  testWidgets('م343 — أين يذهب زمنُ تبويب الديون على المكتب؟', (t) async {
    debugForceDesktopUi = true;
    t.view.physicalSize = const Size(1600, 1000);
    t.view.devicePixelRatio = 1.0;
    addTearDown(() {
      t.view.reset();
      debugForceDesktopUi = null;
    });

    final tmp = Directory.systemTemp.createTempSync('m343_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final fx = buildMoneyFixture(total: 20000);
    final repos = fx.repos;
    final nDebts = repos.debts.count();
    final out = StringBuffer('\n══ م343 — الديونُ على المكتب عند $nDebts دَين ══\n');

    // ١) القراءةُ
    final tRead = _med([
      for (var i = 0; i < 5; i++)
        (() {
          final sw = Stopwatch()..start();
          repos.debts.getAll();
          return sw.elapsedMicroseconds;
        })(),
    ]);
    out.writeln('١) debts.getAll()            : ${_ms(tRead)} مث');

    // ٢) الفرزُ
    final debts = repos.debts.getAll().cast<Map<String, Object?>>();
    final tSort = _med([
      for (var i = 0; i < 5; i++)
        (() {
          final sw = Stopwatch()..start();
          sortByDateNewest(debts);
          return sw.elapsedMicroseconds;
        })(),
    ]);
    out.writeln('٢) sortByDateNewest          : ${_ms(tSort)} مث');

    // ٠) خطُّ الأساس: أوّلُ إطارٍ لتطبيقٍ فارغٍ بنفس القشرة — ليُطرح من ٣.
    final sw0 = Stopwatch()..start();
    await t.pumpWidget(const MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: SizedBox()),
      ),
    ));
    await t.pump();
    out.writeln('٠) خطُّ الأساس (قشرةٌ فارغة)  : ${_ms(sw0.elapsedMicroseconds)} مث');

    // ٣) أوّلُ إطارٍ للشاشة
    final sw = Stopwatch()..start();
    await t.pumpWidget(ProviderScope(
      overrides: [
        reposProvider.overrideWithValue(repos),
        dbDirProvider.overrideWithValue(tmp.path),
        staffAdminSession(),
      ],
      child: const MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: DesktopDebtsScreen()),
        ),
      ),
    ));
    await t.pump();
    final tFirst = sw.elapsedMicroseconds;
    out.writeln('٣) أوّلُ إطارٍ للشاشة         : ${_ms(tFirst)} مث');

    // إطاراتٌ لاحقةٌ بلا تغيير (كلفةُ إعادة البناء وحدَها)
    final tRebuild = _med([
      for (var i = 0; i < 5; i++)
        (() {
          final s2 = Stopwatch()..start();
          t.binding.scheduleFrame();
          return s2.elapsedMicroseconds;
        })(),
    ]);
    await t.pump();
    out.writeln('   (جدولةُ إطار)              : ${_ms(tRebuild)} مث');

    // ٤) نقرةٌ على أوّل دَين
    final tiles = find.byType(InkWell);
    final n = tiles.evaluate().length;
    out.writeln('   عناصرُ InkWell المرسومة    : $n');
    if (n > 0) {
      final s3 = Stopwatch()..start();
      await t.tap(tiles.first);
      await t.pump();
      out.writeln('٤) نقرةٌ على دَين (إطارٌ واحد) : ${_ms(s3.elapsedMicroseconds)} مث');
    }
    final search = find.byType(TextField);
    if (search.evaluate().isNotEmpty) {
      final s4 = Stopwatch()..start();
      await t.enterText(search.first, 'م');
      await t.pump();
      out.writeln('٥) حرفٌ في البحث (إطارٌ واحد)  : ${_ms(s4.elapsedMicroseconds)} مث');
    }

    // ignore: avoid_print
    print(out);
    fx.dispose();
  });
}
