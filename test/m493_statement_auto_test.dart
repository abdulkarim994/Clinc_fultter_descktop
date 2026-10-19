/// م493 — التوصيلُ الواجهيُّ لكشف الحساب: نطاقٌ فارغٌ محلياً يُجلب من
/// السحابة **تلقائياً وفوراً** (بلا حجب)، ثم تظهر صفوفُه وشهادةُ الجلب.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart'
    show dbDirProvider, transportProvider;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show getCurrentDate;
import 'package:dental_clinic_flutter/data/sync/auto_evictor.dart'
    show resetAutoEvictForTest;
import 'package:dental_clinic_flutter/features/finance/statement_section.dart'
    show StatementSection;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/fake_sync_server.dart';

void main() {
  testWidgets('كشفٌ فارغٌ محلياً: الجلبُ التلقائيُّ من الخادم يُظهر الصفوف',
      (t) async {
    final tmp = Directory.systemTemp.createTempSync('stmt493_');
    final c = ProviderContainer(
        overrides: [dbDirProvider.overrideWithValue(tmp.path)]);
    addTearDown(() {
      c.dispose();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    // صفٌّ على «الخادم» بتاريخ اليوم — والجهازُ فارغٌ تماماً (مُخلى).
    final today = getCurrentDate();
    final server = c.read(transportProvider) as FakeSyncServer;
    server.rows.putIfAbsent('records', () => {})['sr-1'] = SrvRow(
      payload: {
        'id': 'sr-1',
        'patient_name': 'مريض سحابي',
        'date': today,
        'service': 'حشو',
        'amount': 150,
        'clinic': 'عيادة المركز',
        'payment': 'كاش',
        'isDebt': 0,
        'isPros': 0,
        'isDebtPayment': 0,
        // حقولُ الكتلةِ مبثوثةٌ في الجذر (هكذا يسافرُ الصفُّ سلكياً).
        'name': 'مريض سحابي',
        '_t': 'r',
      },
      hlc: '100:0:A',
      deleted: false,
      serverSeq: 1,
      txid: 1,
    );

    t.view.physicalSize = const Size(420, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(UncontrolledProviderScope(
      container: c,
      child: const MaterialApp(home: Scaffold(body: StatementSection())),
    ));
    // إطارُ البناء الأول (فارغ) ثم إطارُ ما-بعد-المهام: الجلب يلحق.
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('مريض سحابي'), findsWidgets,
        reason: 'الصفُّ المجلوبُ ظهر في الكشف بلا إعادة تشغيل');
    expect(find.byKey(const Key('st-cloud-badge')), findsOneWidget,
        reason: 'شهادةُ الجلبِ من السحابة ظاهرة');

    // م486/م487 — المُرحِّلُ التلقائيُّ مؤقّتٌ (٦٠ث)؛ يُلغى قبل نهاية الجسم.
    resetAutoEvictForTest();
  }, timeout: const Timeout(Duration(minutes: 2)));
}
