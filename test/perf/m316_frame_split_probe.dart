/// م316/ب — **تشريحُ الأربعِ ثوانٍ**: أين تذهب فعلاً عند حجمِ المالك؟
///
/// م310/ب قاس «أوّلَ إطارٍ للشاشة» فأعطى **4,808 مث** على 850 صفَّ سجلٍّ
/// و**92** بندَ تحليلٍ فقط. و92 سطراً لا تُفسّر أربعَ ثوانٍ ⇒ **طيُّ
/// السطور (م316) لا يكفي، وربّما لا يلمس السببَ أصلاً.**
///
/// فيُقسَم القياسُ إلى مراحلَ متتاليةٍ على **نفسِ** القاعدة:
///
///   أ) فتحُ القاعدةِ وبناءُ المستودعات (بلا شجرةِ ودجات).
///   ب) إطارٌ لشجرةٍ فارغةٍ داخلَ نفسِ `ProviderScope` — ثمنُ الإطار نفسِه.
///   ج) مزوّدُ الصفوف وحدَه.
///   د) الشاشةُ كاملةً.
///
/// ⇒ الفرقُ (د − ج − ب) هو **ثمنُ رسمِ الجدول** وحدَه، وهو ما يقيسه هذا
/// الملفُّ حتى لا يُنسب البطءُ إلى طبقةٍ بريئة (كما نُسب إلى القراءةِ
/// ثلاثَ مرّاتٍ قبل اليوم).
///
///     flutter test --no-pub test/perf/m316_frame_split_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart';
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:path/path.dart' as p;
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

String _ms(int us) => (us / 1000).toStringAsFixed(1);

void main() {
  for (final total in const [2000, 20000]) {
    testWidgets('م316/ب — تشريحُ فتحِ سجلِّ التحاليل · $total صف',
        (tester) async {
    final tmp = Directory.systemTemp.createTempSync('m316b_');
    final key = 'a' * 64;

    // ── القاعدةُ تُزرع خارجَ القياس ─────────────────────────────────────
    {
      final seedDb = LocalDb.open(
          p.join(tmp.path, 'dental_clinic_offline.db'),
          encryptionKey: key);
      seedDb.setOwnerUid('m316b-owner');
      final gen = M222Generator(total: total).build();
      for (final e in gen.rows.entries) {
        for (final r in e.value) {
          r['owner_uid'] = 'm316b-owner';
        }
        seedRawRows(seedDb, e.key, e.value.cast<JMap>());
      }
      seedDb.db.execute('ANALYZE');
      seedDb.close();
    }

    final overrides = [
      dbDirProvider.overrideWithValue(tmp.path),
      dbEncryptionKeyProvider.overrideWithValue(key),
    ];

    // ── أ) فتحُ القاعدةِ والمستودعات ────────────────────────────────────
    final c = ProviderContainer(overrides: overrides);
    final swOpen = Stopwatch()..start();
    final repos = c.read(reposProvider);
    swOpen.stop();

    // ── ج) مزوّدُ الصفوف وحدَه ──────────────────────────────────────────
    final swRows = Stopwatch()..start();
    final rows = c.read(analysesRegistryRowsProvider);
    swRows.stop();
    final liveRecords = repos.records.getAll().length;
    c.dispose();

    // ── ب) إطارٌ لشجرةٍ فارغةٍ ──────────────────────────────────────────
    final swEmpty = Stopwatch()..start();
    await tester.pumpWidget(ProviderScope(
      overrides: overrides,
      child: const MaterialApp(
          locale: Locale('ar'), home: Scaffold(body: SizedBox.shrink())),
    ));
    swEmpty.stop();

    // ── د) الشاشةُ بدفعةِ الرسم الجديدة ─────────────────────────────────
    Future<int> pumpCard(int step) async {
      final sw = Stopwatch()..start();
      await tester.pumpWidget(ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          locale: const Locale('ar'),
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              body: ListView(
                children: [AnalysesRegistryCard(dense: true, drawStep: step)],
              ),
            ),
          ),
        ),
      ));
      sw.stop();
      await tester.pumpWidget(const SizedBox.shrink());
      return sw.elapsedMicroseconds;
    }

    // 🔴 «ما قبلُ» يُقاس بدفعةٍ تسعُ السجلَّ كلَّه — وهو سلوكُ 2283 حرفياً.
    final beforeUs = await pumpCard(1 << 30);
    final afterUs = await pumpCard(kAnalysesDrawStep);

    final drawn = rows.length < kAnalysesDrawStep ? rows.length : kAnalysesDrawStep;

    final bar = '═' * 78;
    stdout.writeln('\n$bar');
    stdout.writeln('م316/ب · $total صفّاً مزروعاً · $liveRecords '
        'صفَّ سجلٍّ · ${rows.length} بندَ تحليلٍ · **يُرسم منها $drawn**');
    stdout.writeln('─' * 78);
    stdout.writeln('  ${'أ) فتحُ القاعدةِ والمستودعات'.padRight(38)}'
        '${_ms(swOpen.elapsedMicroseconds)} مث'.padLeft(12));
    stdout.writeln('  ${'ب) إطارٌ لشجرةٍ فارغة'.padRight(38)}'
        '${_ms(swEmpty.elapsedMicroseconds)} مث'.padLeft(12));
    stdout.writeln('  ${'ج) مزوّدُ الصفوف'.padRight(38)}'
        '${_ms(swRows.elapsedMicroseconds)} مث'.padLeft(12));
    stdout.writeln('  ${'د) الشاشةُ — السجلُّ كلُّه (2283)'.padRight(38)}'
        '${_ms(beforeUs)} مث'.padLeft(12));
    stdout.writeln('  ${'هـ) الشاشةُ — دفعةُ $kAnalysesDrawStep (2284)'.padRight(38)}'
        '${_ms(afterUs)} مث'.padLeft(12));
    stdout.writeln('─' * 78);
    stdout.writeln('  ⇒ ${'التسريعُ على فتحِ الشاشة'.padRight(36)}'
        '×${(beforeUs / afterUs).toStringAsFixed(1)}'.padLeft(12));
    stdout.writeln('$bar\n');

    tmp.deleteSync(recursive: true);
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}
