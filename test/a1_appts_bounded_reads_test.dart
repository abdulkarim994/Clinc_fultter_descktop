/// A1 — قراءةُ المواعيد محدودةٌ: نطاقٌ/يومٌ/سلسلةٌ/اسمٌ بفهارس، لا الجدولُ كلُّه.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:dental_clinic_flutter/data/sync/feature_flags.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'perf/m222_counting_db.dart';

void main() {
  late Directory tmp;
  late LocalDb inner;
  late CountingDb db;
  late Repositories repos;

  String d(int i) => DateTime(2030, 1, 1)
      .add(Duration(days: i))
      .toIso8601String()
      .substring(0, 10);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('a1_appts_');
    inner = LocalDb.open(p.join(tmp.path, 'dental_clinic_offline.db'));
    db = CountingDb(inner);
    repos = Repositories(db);
    syncFlags.resetForTest();
    // 400 يوماً × موعدان؛ وسلسلةٌ دورية من 4 صفوف.
    for (var i = 0; i < 400; i++) {
      for (var k = 0; k < 2; k++) {
        repos.appointments.upsertLocal({
          'id': 'a${i}_$k',
          'name': 'مريض${i % 50}',
          'date': d(i),
          'time': '1$k:00',
          'status': 'pending',
          if (i % 100 == 0 && k == 0) 'repeatGroup': 'g1',
          if (i % 100 == 0 && k == 0) 'repeatIndex': i ~/ 100,
        });
      }
    }
    db.reset();
  });

  tearDown(() {
    inner.close();
    tmp.deleteSync(recursive: true);
    syncFlags.resetForTest();
  });

  test('الأسبوع: يقرأ صفوفَ النطاق فقط (≤ 14 من 800)', () {
    final rows = repos.appointments.getByDateRange(d(10), d(16));
    expect(rows.length, 14);
    expect(db.rowsRead, lessThanOrEqualTo(rows.length));
  });

  test('اليوم (التعارض): صفّان فقط', () {
    final rows = repos.appointments.getByDate(d(5));
    expect(rows.length, 2);
    expect(db.rowsRead, lessThanOrEqualTo(2));
  });

  test('«من تاريخ»: القادمُ فقط', () {
    final rows = repos.appointments.getFromDate(d(390));
    expect(rows.length, 20);
    expect(db.rowsRead, 20);
  });

  test('السلسلة بـrepeatGroup: 4 صفوف لا 800، والخطةُ فهرسية', () {
    final rows = repos.appointments.getByRepeatGroup('g1');
    expect(rows.length, 4);
    expect(db.rowsRead, 4);
    final plan = inner
        .query(
            'EXPLAIN QUERY PLAN SELECT * FROM appointments WHERE _deleted = 0 '
            // FX2 — التعبير بحارس json_valid (مطابقٌ لـgetByRepeatGroup).
            "AND (CASE WHEN json_valid(data) THEN json_extract(data, '\$.repeatGroup') END) = ?",
            ['g1'])
        .map((r) => '${r['detail']}')
        .join(' | ');
    expect(plan, contains('idx_appts_repeat_group'));
  });

  test('اسمُ المريض: صفوفُه فقط بترتيب الإدخال', () {
    final rows = repos.appointments.getByPatientNameRowid('مريض7');
    expect(rows.length, 16);
    expect(db.rowsRead, 16);
    final ids = [for (final r in rows) '${r['id']}'];
    expect(ids.first, 'a7_0');
  });

  test('النطاقُ يستعمل idx_appts_date', () {
    final plan = inner
        .query(
            'EXPLAIN QUERY PLAN SELECT * FROM appointments WHERE _deleted = 0 '
            'AND date >= ? AND date <= ?',
            ['2030-01-01', '2030-01-07'])
        .map((r) => '${r['detail']}')
        .join(' | ');
    expect(plan, contains('idx_appts_date'));
  });

  test('شاهد سلبي: getAll يقرأ الجدول كلَّه (800) فيفشل شرطُ الحدّ', () {
    db.reset();
    repos.appointments.getAll();
    expect(db.rowsRead, 800);
  });
}
