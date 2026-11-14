/// م473 — **مِسبارُ كلفة البحث لكلِّ حرف** (يدويّ، لا يدخل حزمة CI).
/// يقيس ما يجري فعلاً مع كلِّ حرفٍ يُكتب في مربّعات البحث الثلاثة
/// (بوابةٌ بلا مهلة · قائمتا عيادةٍ بمهلة 280مث · اقتراحاتُ الباركود)،
/// قبل أيِّ علاج — فالقرارُ بالأرقام لا بالظنّ.
///
/// التشغيل:
///     flutter test --no-pub test/perf/m473_search_probe.dart
///     SCALE=115000 REPS=3 flutter test --no-pub test/perf/m473_search_probe.dart
///
/// ⚠️ إن سبق التشغيلَ `analyze` أو `pub get`: أعِد زرعَ sqlcipher (فخُّ المشروع).
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/core/utils/ar_normalize.dart' show normAr;
import 'package:dental_clinic_flutter/features/patients/patients_logic.dart';
import 'package:dental_clinic_flutter/features/patients/scoped_list_rows.dart'
    show clinicQueryRows, matchedClinicNamesForQuery;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'm222_data.dart' hide JMap;
import 'm472_scale_probe.dart' show seedRaw;

typedef JMap = Map<String, Object?>;

final int _scale = () {
  final raw = Platform.environment['SCALE'];
  final n = raw == null ? 30000 : (int.tryParse(raw.trim()) ?? 30000);
  return n < 1000 ? 1000 : n;
}();

final int _reps = () {
  final raw = Platform.environment['REPS'];
  final n = raw == null ? 3 : (int.tryParse(raw.trim()) ?? 3);
  return n < 1 ? 1 : n;
}();

const _ownerUid = 'm473-owner';

int _ms(void Function() fn) {
  final ss = <int>[];
  for (var i = 0; i < _reps; i++) {
    final sw = Stopwatch()..start();
    fn();
    sw.stop();
    ss.add(sw.elapsedMilliseconds);
  }
  ss.sort();
  return ss[ss.length ~/ 2];
}

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('m473_search_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    db.setOwnerUid(_ownerUid);
    repos = Repositories(db);
    final gen = M222Generator(total: _scale).build();
    for (final e in gen.rows.entries) {
      for (final r in e.value) {
        r['owner_uid'] = _ownerUid;
      }
      seedRaw(db, e.key, e.value);
    }
    db.db.execute('ANALYZE');
  });

  tearDownAll(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  test('كلفةُ كلِّ حرف (مقياس $_scale)', () {
    // الخريطةُ مذكَّرةٌ في الإنتاج (م216) — تُبنى مرّةً هنا.
    final swMap = Stopwatch()..start();
    final map = buildPatientMap(
      repos.records.getAll(),
      repos.prosthetics.getAll(),
      repos.debts.getAll(),
      collectEntries: false,
    );
    swMap.stop();
    stdout.writeln('aggs=${map.length} map_build_ms=${swMap.elapsedMilliseconds}');

    // استعلامٌ شائع (بادئةُ أوّلِ اسم) وآخرُ نادر (مسحٌ كامل).
    final firstName = map.values.first.name;
    final hitQ = firstName.trim().length >= 3
        ? firstName.trim().substring(0, 3)
        : firstName.trim();
    const missQ = 'زقحثغض';
    // أنشطُ عيادة.
    final clinics = <String, int>{};
    for (final a in map.values) {
      final c = a.firstClinic ?? '';
      if (c.isNotEmpty) clinics[c] = (clinics[c] ?? 0) + 1;
    }
    final clinic = clinics.entries
        .fold<MapEntry<String, int>?>(null, (b, e) =>
            b == null || e.value > b.value ? e : b)?.key ?? '';
    stdout.writeln('hitQ="$hitQ" missQ="$missQ" clinic="$clinic"');

    final idxMs = _ms(() {
      nameIndexOf(map);
    });
    stdout.writeln('nameIndexOf_fullmap_ms=$idxMs');

    final ftsMs = _ms(() {
      repos.patients.containsNamePids(hitQ);
      repos.patients.containsNormNames(hitQ);
    });
    stdout.writeln('fts_pids_plus_norms_ms=$ftsMs');

    final landHit = _ms(() {
      landingSearchResults(
        hitQ,
        patientMap: map,
        phoneMode: false,
        normNamesOf: (q) => repos.patients.containsNormNames(q),
      );
    });
    stdout.writeln('landing_hit_ms=$landHit');

    final landMiss = _ms(() {
      landingSearchResults(
        missQ,
        patientMap: map,
        phoneMode: false,
        normNamesOf: (q) => repos.patients.containsNormNames(q),
      );
    });
    stdout.writeln('landing_miss_fullscan_ms=$landMiss');

    final landPhone = _ms(() {
      landingSearchResults(
        '77',
        patientMap: map,
        phoneMode: true,
      );
    });
    stdout.writeln('landing_phone_digits_ms=$landPhone');

    final codeMs = _ms(() {
      final rows = repos.patients.byFileCodePrefix('10');
      fileCodeSearchResults(rows, patientMap: map);
    });
    stdout.writeln('filecode_prefix_plus_results_ms=$codeMs');

    if (clinic.isNotEmpty) {
      final ordMs = _ms(() {
        repos.patients.clinicOrderedNames(clinic);
      });
      stdout.writeln('clinicOrderedNames_sql_ms=$ordMs');

      final matchMs = _ms(() {
        matchedClinicNamesForQuery(clinic, hitQ, repos);
      });
      stdout.writeln('matched_names_fuzzy_ms=$matchMs');

      final qRowsMs = _ms(() {
        clinicQueryRows(clinic, hitQ, repos);
      });
      stdout.writeln('clinicQueryRows_full_ms=$qRowsMs');

      // م473 — المسارُ الجديد: كونٌ مذكَّر + مطبَّعٌ سلفاً (كما يمرّر المزوّد).
      final memoNames = repos.patients.clinicOrderedNames(clinic);
      final memoNorms = [for (final n in memoNames) normAr(n)];
      final matchNewMs = _ms(() {
        matchedClinicNamesForQuery(clinic, hitQ, repos,
            names: memoNames, normNames: memoNorms);
      });
      stdout.writeln('matched_names_memoized_ms=$matchNewMs');

      final qRowsNewMs = _ms(() {
        clinicQueryRows(clinic, hitQ, repos,
            names: memoNames, normNames: memoNorms);
      });
      stdout.writeln('clinicQueryRows_memoized_ms=$qRowsNewMs');
    }

    // مسارُ البوابة المقصور (pids من FTS).
    final scopedMs = _ms(() {
      final pids = repos.patients.containsNamePids(hitQ) ?? const [];
      buildScopedSearchMapByPids(
          pids.take(kLandingLimit).toList(),
          repos: repos);
    });
    stdout.writeln('scoped_by_pids_ms=$scopedMs');
  });
}
