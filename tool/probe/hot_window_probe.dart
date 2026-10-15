/// م478-ب — مسبارُ الحجمِ للنافذةِ الساخنة: أرقامُ الأساس.
///
/// يقيس لكلِّ حجمٍ N:
///   ١) حجمُ القاعدة · ٢) زمنُ أوّلِ مزامنةٍ · ٣) أقصى ذاكرةٍ ·
///   ٤) زمنُ فتحِ قائمةِ المرضى · ٥) زمنُ شاشةِ الأرباحِ السنوية،
/// ثم يطبعها في جدولٍ.
///
/// التشغيل:
///   HW_SCALE=100000 flutter test tool/probe/hot_window_probe.dart --no-version-check
///   (المليونُ يحتاج ~10 دقائقَ بذراً — سُجِّلت أرقامُه في م478-أ)
///
/// القيمُ المقاسةُ تُسجَّل في `docs/SCALE_PLAN_1M_10M_AR.md` تحت «أساس م478».
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/context.dart';
import 'package:dental_clinic_flutter/data/sync/engine.dart';
import 'package:dental_clinic_flutter/data/sync/fake_server.dart';
import 'package:dental_clinic_flutter/features/finance/profits_logic.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../../test/perf/m222_data.dart' hide JMap;
import '../../test/perf/m478a_common.dart';

typedef JMap = Map<String, Object?>;

final int _scale =
    int.tryParse(Platform.environment['HW_SCALE'] ?? '') ?? 100000;

void main() {
  test('م478-ب · مسبارُ الحجمِ (N=$_scale)', () async {
    final tmp = m478aTmpDir('hw_probe_');
    try {
      // ── البذر ──
      final dbPath = p.join(tmp.path, 'hw.db');
      final sw0 = Stopwatch()..start();
      final (db, _) = openEncrypted(dbPath, 'hw-probe-owner');
      seedM222(db, _scale, 'hw-probe-owner');
      db.db.execute('ANALYZE');
      sw0.stop();
      final repos = Repositories(db);

      final dbMb =
          File(dbPath).lengthSync() / (1024 * 1024);

      // ── ٢) أوّلُ مزامنةٍ (دفعٌ + سحبٌ بخادمٍ وهميّ) ──
      final server = FakeSyncServer();
      final ctx = SyncContext(db: db, repos: repos, transport: server);
      final engine = SyncEngine(ctx);
      final swSync = Stopwatch()..start();
      await engine.runCycle('hw-probe-push');
      swSync.stop();
      final firstSyncMs = swSync.elapsedMilliseconds;

      // ── ٤) قائمةُ المرضى ──
      final swList = Stopwatch()..start();
      final patients = repos.patients.getAll();
      swList.stop();
      final patientListMs = swList.elapsedMilliseconds;

      // ── ٥) الأرباحُ السنويةُ ──
      final records = repos.records.getAll().cast<JMap>();
      final prosthetics = repos.prosthetics.getAll().cast<JMap>();
      final debts = repos.debts.getAll().cast<JMap>();
      final years = <String>{
        for (final r in records)
          if ('${r['date'] ?? ''}'.length >= 4) '${r['date']}'.substring(0, 4),
      }.toList()
        ..sort();
      final year = years.isNotEmpty ? years.last : '2026';
      final swProf = Stopwatch()..start();
      yearReport(year,
          records: records,
          prosthetics: prosthetics,
          debts: debts,
          doctorPct: 50,
          expensesOf: (_) => 0);
      swProf.stop();
      final profitsMs = swProf.elapsedMilliseconds;

      final rssMb = maxRssMb();

      // ── الجدول ──
      stdout.writeln('\n┌─────────────────────────────────────────────────┐');
      stdout.writeln('│ م478-ب · أساسُ الحجمِ (N=$_scale)                │');
      stdout.writeln('├─────────────────────────────────────────────────┤');
      stdout.writeln(
          '│ حجمُ القاعدة      : ${dbMb.toStringAsFixed(1).padLeft(8)} م.ب          │');
      stdout.writeln(
          '│ زمنُ البذر         : ${(sw0.elapsedMilliseconds / 1000).toStringAsFixed(1).padLeft(8)} ثا           │');
      stdout.writeln(
          '│ أوّلُ مزامنةٍ      : ${firstSyncMs.toString().padLeft(8)} مث           │');
      stdout.writeln(
          '│ قائمةُ المرضى      : ${patientListMs.toString().padLeft(8)} مث (${patients.length} مريض) │');
      stdout.writeln(
          '│ الأرباحُ السنوية ($year): ${profitsMs.toString().padLeft(8)} مث           │');
      stdout.writeln(
          '│ أقصى ذاكرةٍ        : ${rssMb.toStringAsFixed(0).padLeft(8)} م.ب          │');
      stdout.writeln('└─────────────────────────────────────────────────┘');

      db.close();
    } finally {
      tmp.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}
