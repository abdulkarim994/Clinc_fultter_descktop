/// م472 — مِسبارُ **أوّلِ مزامنة** (P0): كم يستغرق جهازٌ جديدٌ ليسحب حساباً كاملاً؟
///
/// ## لماذا
/// عنقُ P0 هو أوّلُ دخولٍ على جهازٍ جديد: يستقبل الحسابَ كلَّه قبل أن يكون
/// مفيداً. هذا الملفُّ يقيسه على الخادم المزيّف (نفسُ دلالات Supabase، بلا
/// شبكة) ⇒ كلفةُ الدمج/الاستيراد المحليّة القاطعة، ويُضاف إليها زمنُ الشبكة.
///
///     flutter test --no-pub test/perf/m472_first_sync_probe.dart
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../m164_sync_device.dart' show FakeServerBundle, SyncDevice;
import 'm222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

final List<int> _scales = () {
  final raw = Platform.environment['SCALE'];
  if (raw == null || raw.trim().isEmpty) return const [5000, 20000, 50000];
  return raw
      .split(',')
      .map((s) => int.parse(s.trim()))
      .toList(growable: false);
}();

int _seedA(SyncDevice a, String table, List<JMap> rows) {
  final repos = a.repos;
  switch (table) {
    case 'patients':
      for (final r in rows) {
        repos.patients.upsertLocal(r);
      }
    case 'records':
      for (final r in rows) {
        repos.records.upsertLocal(r);
      }
    case 'prosthetics':
      for (final r in rows) {
        repos.prosthetics.upsertLocal(r);
      }
    case 'debts':
      for (final r in rows) {
        repos.debts.upsertLocal(r);
      }
    case 'appointments':
      for (final r in rows) {
        repos.appointments.upsertLocal(r);
      }
    case 'xrays':
      for (final r in rows) {
        repos.xrays.upsertLocal(r);
      }
    case 'expenses':
      for (final r in rows) {
        repos.expenses.upsertLocal(r);
      }
    case 'queue_patients':
      for (final r in rows) {
        repos.queue.upsertLocal(r);
      }
    default:
      return 0;
  }
  return rows.length;
}

void main() {
  final report = <String, Object?>{
    'item': 'م472 — أوّل مزامنة',
    'generated_at': DateTime.now().toIso8601String(),
    'scales': <Object?>[],
  };

  tearDownAll(() {
    final f = File('/tmp/opencode/m472_first_sync.json');
    f.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(report));
    stdout.writeln('\n📄 ${f.path}');
  });

  for (final scale in _scales) {
    group('م472 — أوّل مزامنة عند $scale صف', () {
      late FakeServerBundle bundle;
      setUp(() => bundle = FakeServerBundle());
      tearDown(() => bundle.dispose());

      test('دفعُ الجهاز المصدريّ ثم سحبُ جهازٍ جديدٍ كاملاً', () async {
        final a = bundle.a, b = bundle.b;
        final out = <String, Object?>{'scale': scale};

        final gen = M222Generator(total: scale).build();
        var seeded = 0;
        final swSeed = Stopwatch()..start();
        // 🔴 صفُّ إعدادٍ **أوّلَ كلِّ شيء**: يحاكي إنشاءَ الحساب (إعداداتٌ في
        // أدنى txid) — وبه نعرف متى يمكن لبوابة الدخول أن تفتح (isSetupComplete).
        a.repos.settings.set('app.config', <String, Object?>{
          'centerName': 'مركز المسبار',
          'clinics': ['عيادة أ'],
        });
        for (final e in gen.rows.entries) {
          seeded += _seedA(a, e.key, e.value);
        }
        swSeed.stop();
        out['rows_seeded'] = seeded;
        out['seed_ms'] = swSeed.elapsedMilliseconds;

        // دفعُ A حتى يفرغ الطابور.
        final swPush = Stopwatch()..start();
        var cycles = 0;
        while (cycles < 2000) {
          cycles++;
          await a.engine.runCycle('probe');
          if (a.engine.getEngineStatus().pending == 0) break;
        }
        swPush.stop();
        out['push_cycles'] = cycles;
        out['push_ms'] = swPush.elapsedMilliseconds;

        // سحبُ B كاملاً حتى دورةٍ ناجحةٍ بلا دمج.
        final swPull = Stopwatch()..start();
        var pc = 0;
        var merged = 0;
        int? configCycle; // أوّلُ دورةٍ وصل فيها app.config إلى B
        var mergedBeforeConfig = 0;
        while (pc < 2000) {
          pc++;
          final r = await b.engine.runCycle('probe');
          merged += r.merged;
          if (configCycle == null &&
              b.repos.settings.get('app.config') != null) {
            configCycle = pc;
            mergedBeforeConfig = merged;
          }
          if (r.ok && r.merged == 0) break;
        }
        swPull.stop();
        out['config_cycle'] = configCycle;
        out['merged_before_config'] = mergedBeforeConfig;
        out['pull_cycles'] = pc;
        out['pull_merged_total'] = merged;
        out['pull_ms'] = swPull.elapsedMilliseconds;

        final bRecords =
            b.db.query('SELECT COUNT(*) c FROM records WHERE _deleted = 0')
                .first['c'];
        out['b_records'] = bRecords;
        out['pull_per_1k_ms'] =
            merged == 0 ? null : (swPull.elapsedMilliseconds * 1000 / merged);

        (report['scales'] as List).add(out);

        stdout.writeln('\n── م472 · $scale صف · بذر ${swSeed.elapsedMilliseconds}مث'
            ' · دفع ${swPush.elapsedMilliseconds}مث ($cycles دورة)'
            ' · سحب ${swPull.elapsedMilliseconds}مث ($pc دورة · $merged صف)'
            ' · B سجلات=$bRecords ──');

        expect(bRecords, greaterThan(0));
      }, timeout: const Timeout(Duration(minutes: 30)));
    });
  }
}
