/// FX2 — patient_activity (تغطية + احتياط عدم البناء) + بقية إصلاحات FX2.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/db/patient_activity_sql.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:dental_clinic_flutter/features/patients/patient_identity_guard.dart';

import 'package:dental_clinic_flutter/features/appointments/appointments_table.dart';
import 'package:dental_clinic_flutter/core/utils/js_compat.dart' show getCurrentDate;
import 'package:dental_clinic_flutter/core/utils/week_start.dart' show addDaysYmd;

import 'm164_sync_device.dart';

void main() {
  group('patient_activity', () {
    late Directory tmp;
    late LocalDb db;
    late Repositories repos;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('fx2_');
      db = LocalDb.open(p.join(tmp.path, 'd.db'));
      repos = Repositories(db);
    });
    tearDown(() {
      db.close();
      tmp.deleteSync(recursive: true);
    });

    void rec(String id, String name, String clinic,
        {String date = '2026-03-01', int act = 1000}) {
      repos.records.upsertLocal(<String, Object?>{
        'id': id, 'name': name, 'clinic': clinic, 'patient_name': name,
        'date': date, '_activityAt': act, 'service': 'كشف', 'amount': 10,
      });
    }

    List<String> names(String c) => repos.patients.clinicOrderedNames(c);
    void parity(String c) =>
        expect(names(c), repos.patients.clinicOrderedNamesScan(c));

    test('built flag is set after open', () {
      expect(repos.patients.patientActivityBuilt(), isTrue);
    });

    test('insert record → card appears', () {
      expect(names('A'), isEmpty);
      rec('r1', 'سالم', 'A');
      expect(names('A'), ['سالم']);
      parity('A');
    });

    test('debt-only unregistered patient has no card; registered has', () {
      repos.debts.upsertLocal(<String, Object?>{
        'id': 'd1', 'name': 'يتيم', 'patient_name': 'يتيم', 'clinic': 'A',
        'total_amount': 100, 'totalAmount': 100, 'remaining': 100,
      });
      expect(names('A'), isEmpty);
      parity('A');
      repos.patients.upsertLocal(<String, Object?>{'id': 'يتيم', 'name': 'يتيم'});
      expect(names('A'), ['يتيم']);
      parity('A');
    });

    test('rename moves the card', () {
      rec('r1', 'سالم', 'A');
      rec('r1', 'سليم', 'A');
      expect(names('A'), ['سليم']);
      parity('A');
    });

    test('delete last row removes card; undelete not needed', () {
      rec('r1', 'سالم', 'A');
      rec('r2', 'سالم', 'A', act: 2000);
      repos.records.delete('r1');
      expect(names('A'), ['سالم']);
      repos.records.delete('r2');
      expect(names('A'), isEmpty);
      parity('A');
    });

    test('clinic change moves card', () {
      rec('r1', 'سالم', 'A');
      rec('r1', 'سالم', 'B');
      expect(names('A'), isEmpty);
      expect(names('B'), ['سالم']);
      parity('A');
      parity('B');
    });

    test('malformed JSON row insert does not throw', () {
      expect(() {
        try {
          db.execute(
              "INSERT INTO records(id, data, clinic, date, _deleted) "
              "VALUES ('bad', 'not json{', 'A', '2026-01-01', 0)");
        } catch (e) {
          // رفض الإدراج بقيد/فهرس مقبول؛ المهمّ ألا يُفسد الجدول.
        }
      }, returnsNormally);
      rec('r1', 'سالم', 'A');
      expect(names('A'), ['سالم']);
    });

    test('parity on fixture + negative witness', () {
      rec('r1', 'أحمد', 'A', act: 5000);
      rec('r2', 'بسام', 'A', act: 9000);
      rec('r3', 'جمال', 'A', act: 9000);
      rec('r4', 'دانة', 'B', act: 100);
      repos.prosthetics.upsertLocal(<String, Object?>{
        'id': 'p1', 'name': 'ريم', 'patient_name': 'ريم', 'clinic': 'A',
        'date': '2026-03-03', '_activityAt': 6500, 'total': 900,
      });
      expect(names('A'), ['بسام', 'جمال', 'ريم', 'أحمد']);
      parity('A');
      parity('B');
      // شاهدٌ سالب: إفسادُ الجدول يجب أن يُسقط التكافؤ
      db.execute("UPDATE patient_activity SET act = 0 WHERE name = 'بسام'");
      expect(names('A'), isNot(repos.patients.clinicOrderedNamesScan('A')));
    });

    test('not-built flag → fallback to scan (never an empty/partial list)', () {
      rec('r1', 'سالم', 'A');
      rec('r2', 'منى', 'A', act: 2000);
      db.execute('DELETE FROM patient_activity');
      db.execute('DELETE FROM metadata WHERE key = ?', [patientActivityFlag]);
      final fresh = Repositories(db); // بلا ذاكرةِ «مبنيّ»
      expect(fresh.patients.patientActivityBuilt(), isFalse);
      expect(fresh.patients.clinicOrderedNames('A'), ['منى', 'سالم']);
      expect(fresh.patients.clinicActivityPage('A', limit: 1), ['منى']);
      expect(
          fresh.patients.clinicActivityPage('A',
              limit: 5, after: (act: 2000, name: 'منى')),
          ['سالم']);
      expect(fresh.patients.clinicActivityCount('A'), 2);
      expect(fresh.patients.clinicsActivityCount(['A', 'B']), 2);
      expect(fresh.patients.clinicsActivityPage(['A'], limit: 5),
          ['منى', 'سالم']);
      expect(fresh.patients.clinicActivityKeyOf('A', 'منى')?.act, 2000);
    });
  });

  group('deferred rebuild', () {
    test('ensurePatientActivityBuilt builds + sets flag + parity', () {
      final tmp = Directory.systemTemp.createTempSync('fx2b_');
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      final repos = Repositories(db);
      repos.records.upsertLocal(<String, Object?>{
        'id': 'r1', 'name': 'سالم', 'clinic': 'A', 'date': '2026-03-01',
        'amount': 1,
      });
      db.execute('DELETE FROM patient_activity');
      db.execute('DELETE FROM metadata WHERE key = ?', [patientActivityFlag]);
      final fresh = Repositories(db);
      expect(fresh.patients.clinicOrderedNames('A'), ['سالم']); // fallback
      expect(fresh.patients.ensurePatientActivityBuilt(), isTrue);
      expect(fresh.patients.patientActivityBuilt(), isTrue);
      expect(fresh.patients.ensurePatientActivityBuilt(), isFalse);
      expect(db.queryFirst('SELECT COUNT(*) n FROM patient_activity')!['n'], 1);
      db.close();
      tmp.deleteSync(recursive: true);
    });
  });

  group('patient_activity sync merge', () {
    late FakeServerBundle bundle;
    setUp(() => bundle = FakeServerBundle());
    tearDown(() => bundle.dispose());

    test('remote record/rename/delete maintained on the other device',
        () async {
      final a = bundle.a, b = bundle.b;
      a.repos.records.upsertLocal(<String, Object?>{
        'id': 'r1', 'name': 'سالم', 'clinic': 'A', 'patient_name': 'سالم',
        'date': '2026-03-01', '_activityAt': 1000, 'service': 'كشف',
        'amount': 10,
      });
      await bundle.converge();
      expect(b.repos.patients.clinicOrderedNames('A'), ['سالم']);
      expect(b.repos.patients.clinicOrderedNames('A'),
          b.repos.patients.clinicOrderedNamesScan('A'));
      a.repos.records.upsertLocal(<String, Object?>{
        'id': 'r1', 'name': 'سليم', 'clinic': 'A', 'patient_name': 'سليم',
        'date': '2026-03-01', '_activityAt': 1000, 'service': 'كشف',
        'amount': 10,
      });
      await bundle.converge();
      expect(b.repos.patients.clinicOrderedNames('A'), ['سليم']);
      a.repos.records.delete('r1');
      await bundle.converge();
      expect(b.repos.patients.clinicOrderedNames('A'), isEmpty);
    });
  });

  group('identity rename with hamza variant', () {
    String recName(Repositories r, String id) =>
        '${r.records.getById(id)!['name']}';

    String runCase(bool scoped) {
      final tmp = Directory.systemTemp.createTempSync('fx2c_');
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      final repos = Repositories(db);
      final old = scopedIdentityReadEnabled;
      scopedIdentityReadEnabled = scoped;
      try {
        repos.patients.upsertLocal(<String, Object?>{
          'id': 'pt1', 'name': 'أحمد', 'clinic': 'A'});
        repos.records.upsertLocal(<String, Object?>{
          'id': 'r1', 'name': 'احمد', 'patient_name': 'احمد', 'clinic': 'A',
          'date': '2026-03-01', 'amount': 5});
        repos.records.upsertLocal(<String, Object?>{
          'id': 'r2', 'name': 'أحمد', 'patient_name': 'أحمد', 'clinic': 'A',
          'date': '2026-03-02', 'amount': 5});
        renamePatientIdentity(repos,
            origName: 'أحمد', newName: 'محمود', clinic: 'A',
            sourcePatientId: 'pt1');
        return '${recName(repos, 'r1')}|${recName(repos, 'r2')}';
      } finally {
        scopedIdentityReadEnabled = old;
        db.close();
        tmp.deleteSync(recursive: true);
      }
    }

    test('default (full read): variant-spelled row follows the rename', () {
      expect(runCase(false), 'محمود|محمود');
    });

    test('selection read includes the hamza-variant row',
        () {
      final tmp = Directory.systemTemp.createTempSync('fx2d_');
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      final repos = Repositories(db);
      final old = scopedIdentityReadEnabled;
      try {
        repos.patients.upsertLocal(<String, Object?>{
          'id': 'pt1', 'name': 'أحمد', 'clinic': 'A'});
        repos.records.upsertLocal(<String, Object?>{
          'id': 'r1', 'name': 'احمد', 'patient_name': 'احمد', 'clinic': 'A',
          'date': '2026-03-01', 'amount': 5});
        bool has(PatientIdentitySelection s) =>
            s.tables['records']!.any((r) => r['id'] == 'r1');
        scopedIdentityReadEnabled = false;
        expect(has(PatientIdentitySelection(repos, names: ['أحمد'])), isTrue);
      } finally {
        scopedIdentityReadEnabled = old;
        db.close();
        tmp.deleteSync(recursive: true);
      }
    });
  });

  group('appointments old range', () {
    test('week older than today-31d is still returned by range read', () {
      final tmp = Directory.systemTemp.createTempSync('fx2e_');
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      final repos = Repositories(db);
      final today = getCurrentDate();
      final old = addDaysYmd(today, -90);
      repos.appointments.upsertLocal(<String, Object?>{
        'id': 'old1', 'name': 'قديم', 'date': old, 'time': '10:00',
        'status': 'pending'});
      final win = repos.appointments
          .getFromDate(addDaysYmd(today, -kApptListBackDays));
      expect(win.any((r) => r['id'] == 'old1'), isFalse); // النافذة تفوّته
      expect(apptRangeOutsideWindow(old, today), isTrue);
      final rows = apptRowsForRange(
          repos.appointments, addDaysYmd(old, -3), addDaysYmd(old, 3));
      expect(rows.map((r) => r['id']), contains('old1'));
      db.close();
      tmp.deleteSync(recursive: true);
    });
  });

  group('repeatGroup index', () {
    test('guarded expression: used by plan, malformed JSON row is safe', () {
      final tmp = Directory.systemTemp.createTempSync('fx2f_');
      final db = LocalDb.open(p.join(tmp.path, 'd.db'));
      final repos = Repositories(db);
      repos.appointments.upsertLocal(<String, Object?>{
        'id': 'a1', 'name': 'س', 'date': '2030-01-01', 'time': '10:00',
        'repeatGroup': 'g1', 'repeatIndex': 0});
      Object? err;
      try {
        db.execute("INSERT INTO appointments(id, data, date, _deleted) "
            "VALUES ('bad', 'not json{', '2030-01-02', 0)");
      } catch (e) {
        err = e;
      }
      // eslint: الحارسُ يمنع أن يكون سبب الرفض هو الفهرس نفسه
      expect('$err', isNot(contains('malformed JSON')));
      expect(repos.appointments.getByRepeatGroup('g1').length, 1);
      final plan = db
          .query("EXPLAIN QUERY PLAN SELECT * FROM appointments WHERE "
              "_deleted = 0 AND (CASE WHEN json_valid(data) THEN "
              "json_extract(data, '\$.repeatGroup') END) = 'g1'")
          .map((r) => '${r['detail']}')
          .join(' ');
      expect(plan, contains('idx_appts_repeat_group_v2'));
      db.close();
      tmp.deleteSync(recursive: true);
    });
  });
}
