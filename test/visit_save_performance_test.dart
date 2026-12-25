import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/db/visit_indexes.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/features/settings/analyses3.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('visit checks retain namesakes and skip unrelated histories', () {
    final db = LocalDb.open(':memory:');
    addTearDown(db.close);
    final repos = Repositories(db);
    db.execute("""
      WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<5000)
      INSERT INTO patients(id,name) SELECT i, 'أحمد علي ' || i FROM n
    """);
    db.execute("""
      WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<20000)
      INSERT INTO records(id,patient_name,data)
      SELECT i, 'أحمد علي ' || i, json_object('id',i,'name','أحمد علي ' || i) FROM n
    """);
    db.execute('INSERT INTO patients(id,name) VALUES (?,?),(?,?),(?,?)', [
      'other',
      'أحمد${' ' * 65}علي 5000',
      'unicode',
      'Éva',
      'tab',
      '\tاحمد علي 5000',
    ]);
    repos.records.upsert({
      'id': 'tri',
      'name': 'أحمد',
      'isAnalysis': 1,
      'analysisName': kTriAnalysesName,
      'date': '2026-01-01',
      'clinic': 'A',
    });
    for (final sql in visitReadIndexes) {
      db.execute(sql);
    }
    expect(repos.patients.registryByNormName('éva'), hasLength(1));
    const name = 'احمد علي 5000';
    int median(int Function() count, int expected) {
      final samples = <int>[];
      for (var i = 0; i < 5; i++) {
        final w = Stopwatch()..start();
        final n = count();
        samples.add(w.elapsedMicroseconds);
        expect(n, expected);
      }
      return (samples..sort())[2];
    }

    final oldName = median(
      () => db.query(
        'SELECT * FROM patients WHERE _deleted=0 AND p4_registry_name(name)=? ORDER BY id',
        [name],
      ).length,
      3,
    );
    final newName = median(
      () => repos.patients.registryByNormName(name).length,
      3,
    );
    final oldAnalysis = median(
      () => repos.records
          .getAll()
          .where((r) => r['analysisName'] == kTriAnalysesName)
          .length,
      1,
    );
    final newAnalysis = median(
      () => repos.records.analysisCandidates(kTriAnalysesName).length,
      1,
    );
    debugPrint(
      'Median us name $oldName -> $newName, analysis $oldAnalysis -> $newAnalysis',
    );
    expect(
      db.query(
        'EXPLAIN QUERY PLAN SELECT rowid FROM patients WHERE _deleted=0 AND $visitNameExpression=?',
        [name],
      ).toString(),
      contains('idx_visit_registry_name'),
    );
    expect(
      db.query(
        'EXPLAIN QUERY PLAN SELECT rowid FROM records WHERE _deleted=0 AND $analysisNameExpression IS NOT NULL AND $analysisNameExpression=?',
        [kTriAnalysesName],
      ).toString(),
      contains('idx_visit_analysis_name'),
    );
  });
}
