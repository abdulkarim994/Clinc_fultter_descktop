/// م317/ب — **مكسبُ صفحةِ المكتب مقيساً** لا مفترضاً.
///
/// ×15.8 قُيست على **عيادةٍ واحدةٍ** في الهاتف. والمكتبُ يدمج **النطاقَ
/// كلَّه**، فالمسارُ الكاملُ عنده أثقلُ والصفحةُ بحجمها ⇒ **الرقمُ يختلف
/// ولا يُنقل**. (وقاعدةُ المالك: لا تُبشّر بمكسبٍ أوسعَ من قياسه.)
///
///     flutter test --no-pub test/perf/m317_desktop_page_probe.dart
library;

import 'dart:io';

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/patients_tab.dart'
    show clinicsPageKeyOf, clinicsPageRowsProvider, kClinicPageSize;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../finance/money_db_fixture.dart';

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
    test(
      'م317/ب — صفحةُ المكتب على نطاقٍ مدموج · $total صف',
      () {
        final fx = buildMoneyFixture(total: total);
        addTearDown(fx.dispose);

        // ── أ) المسارُ القائم: كلُّ عيادةٍ كاملةً ثم الدمج ────────────────
        var fullCards = 0;
        final fullPath = _timeMedian(() {
          final r = fx.repos.records.getAll();
          final q = fx.repos.prosthetics.getAll();
          final d = fx.repos.debts.getAll();
          final map = buildPatientMap(r, q, d, collectEntries: false);
          fullCards = 0;
          for (final c in fx.clinics) {
            fullCards += clinicPatients(
              c,
              patientMap: map,
              records: r.cast<JMap>(),
              prosthetics: q.cast<JMap>(),
              debts: d.cast<JMap>(),
            ).length;
          }
        });

        // ── ب) صفحةُ المكتب — 🔴 حاوٍ جديدٌ لكلِّ دورةٍ فلا يُقاس مذكَّرٌ ──
        var pageCards = 0;
        var totalNames = 0;
        final pagePath = _timeMedian(() {
          final c = ProviderContainer(
            overrides: [reposProvider.overrideWithValue(fx.repos)],
          );
          final p = c.read(
            clinicsPageRowsProvider((
              clinicsJoined: clinicsPageKeyOf(fx.clinics),
              offset: 0,
              limit: kClinicPageSize,
            )),
          );
          pageCards = p.rows.length;
          totalNames = p.totalNames;
          c.dispose();
        });

        final bar = '═' * 78;
        stdout.writeln('\n$bar');
        stdout.writeln(
          'م317/ب · $total صفّاً · ${fx.clinics.length} عيادةً '
          'مدموجةً · $totalNames اسماً · $fullCards بطاقةً كاملةً',
        );
        stdout.writeln('─' * 78);
        stdout.writeln(
          '  ${'أ) المسارُ القائم (كما يفتح 2284)'.padRight(40)}'
                  '${_ms(fullPath)} مث'
              .padLeft(12),
        );
        stdout.writeln(
          '  ${'ب) صفحةُ $kClinicPageSize اسماً ($pageCards بطاقة)'.padRight(40)}'
                  '${_ms(pagePath)} مث'
              .padLeft(12),
        );
        stdout.writeln('─' * 78);
        stdout.writeln(
          '  ⇒ ${'التسريعُ على المكتب'.padRight(38)}'
                  '×${(fullPath / pagePath).toStringAsFixed(1)}'
              .padLeft(12),
        );
        stdout.writeln('$bar\n');
      },
      timeout: const Timeout(Duration(minutes: 10)),
    );
  }
}
