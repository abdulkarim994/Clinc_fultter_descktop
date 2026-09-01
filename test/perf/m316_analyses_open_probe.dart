/// م316 — **أين يذهب زمنُ فتحِ «إيراد التحاليل الثلاثية»؟**
///
/// بلاغُ المالك (2026-09-01، على نسخة 2283): «إيراد التحاليل الثلاثية بطيء
/// بالفتح» — **وهو البلاغُ الثالثُ على هذه الشاشة** (م276 ثم م293).
///
/// فلا يُلمس شيءٌ قبل أن يُقاس: الشاشةُ تقرأ ثم تُرشّح ثم **تبني كلَّ
/// سطرٍ ودجةً في `Column`** (لا `ListView` كسولة). وأيُّ الثلاثةِ يغلب؟
///
///     flutter test --no-pub test/perf/m316_analyses_open_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/finance/analyses_registry.dart'
    show analysesRegistryRows;
import 'package:dental_clinic_flutter/features/finance/analyses_filter.dart'
    show filterAnalysesRows;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../finance/money_db_fixture.dart' show seedRawRows;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

const _reps = 5;

int _median(List<int> xs) {
  final s = xs.toList()..sort();
  return s[s.length ~/ 2];
}

int _timeMedian(void Function() body) => _median([
      for (var i = 0; i < _reps; i++)
        (() {
          final sw = Stopwatch()..start();
          body();
          sw.stop();
          return sw.elapsedMicroseconds;
        })(),
    ]);

String _ms(int us) => (us / 1000).toStringAsFixed(1);

void main() {
  for (final total in const [20000, 100000]) {
    test('م316 — فتحُ سجلِّ التحاليل · $total صف', () {
      final tmp = Directory.systemTemp.createTempSync('m316_');
      final db = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'),
          encryptionKey: 'a' * 64);
      const uid = 'm316-owner';
      db.setOwnerUid(uid);
      final repos = Repositories(db);

      final gen = M222Generator(total: total).build();
      for (final e in gen.rows.entries) {
        for (final r in e.value) {
          r['owner_uid'] = uid;
        }
        seedRawRows(db, e.key, e.value.cast<JMap>());
      }
      db.db.execute('ANALYZE');

      // ── ١) القراءةُ المضيَّقة (المسارُ الشاحن) ──────────────────────────
      var read = <Map<String, Object?>>[];
      final tRead = _timeMedian(() {
        read = repos.records
            .getWhereJsonFlagPresent('isAnalysis')
            .cast<Map<String, Object?>>();
      });

      final plan = db
          .query("EXPLAIN QUERY PLAN SELECT * FROM records WHERE _deleted = 0 "
              "AND json_extract(data, '\$.isAnalysis') IS NOT NULL")
          .map((r) => '${r['detail']}')
          .join(' | ');

      // ── ٢) نفسُها بعد فهرسِ تعبير ────────────────────────────────────────
      db.db.execute("CREATE INDEX IF NOT EXISTS idx_records_janalysis "
          "ON records(json_extract(data, '\$.isAnalysis')) WHERE _deleted = 0");
      db.db.execute('ANALYZE');
      final tReadIdx =
          _timeMedian(() => repos.records.getWhereJsonFlagPresent('isAnalysis'));
      final planIdx = db
          .query("EXPLAIN QUERY PLAN SELECT * FROM records WHERE _deleted = 0 "
              "AND json_extract(data, '\$.isAnalysis') IS NOT NULL")
          .map((r) => '${r['detail']}')
          .join(' | ');

      // ── ٣) الترشيحُ والفرزُ في Dart ──────────────────────────────────────
      var registry = <Map<String, Object?>>[];
      final tRows = _timeMedian(() => registry = analysesRegistryRows(read));
      var visible = <Map<String, Object?>>[];
      final tFilter = _timeMedian(() => visible = filterAnalysesRows(registry,
          query: '', mode: 'all', clinic: ''));

      final bar = '═' * 78;
      stdout.writeln('\n$bar');
      stdout.writeln('م316 · $total صفّاً · سجلاتٌ مقروءةٌ: ${read.length} · '
          '**سطورٌ تُبنى ودجاتٍ: ${visible.length}**');
      stdout.writeln('─' * 78);
      stdout.writeln('  ${'١) القراءةُ بلا فهرس'.padRight(38)}'
          '${_ms(tRead)} مث'.padLeft(12));
      stdout.writeln('  ${'٢) القراءةُ بفهرسِ تعبير'.padRight(38)}'
          '${_ms(tReadIdx)} مث'.padLeft(12));
      stdout.writeln('  ${'٣) الترشيحُ والفرز'.padRight(38)}'
          '${_ms(tRows)} مث'.padLeft(12));
      stdout.writeln('  ${'٤) فلاترُ الشاشة'.padRight(38)}'
          '${_ms(tFilter)} مث'.padLeft(12));
      stdout.writeln('─' * 78);
      stdout.writeln('  الخطةُ قبل: $plan');
      stdout.writeln('  الخطةُ بعد: $planIdx');
      stdout.writeln('$bar\n');

      db.close();
      tmp.deleteSync(recursive: true);
    }, timeout: const Timeout(Duration(minutes: 10)));
  }
}
