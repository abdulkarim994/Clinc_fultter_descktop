/// م472-بطء (إصلاح ٣) — **إجماليُ متبقّي الديون في SQL = نفسُه في دارت حرفياً**.
///
/// المالُ لا يتغيّر بقرش: يُقارَن الجمعُ الجديد (`openRemainingTotal`) بحساب
/// دارت القديم (`getAll().where(status != 'paid').fold(remaining)`) على بياناتٍ
/// عدائية — بما فيها **صفٌّ بلا حالة** (دارتُ يُدخله و`status <> 'paid'` في SQL
/// كان يُسقطه) وصفٌّ محذوف و`remaining` فارغة.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/core/utils/js_compat.dart' show jsNumOr0;
import 'package:dental_clinic_flutter/data/db/local_db.dart';
import 'package:dental_clinic_flutter/data/repositories/repositories.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tmp;
  late LocalDb db;
  late Repositories repos;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('m472_odebt_');
    db = LocalDb.open(p.join(tmp.path, 'd.db'));
    repos = Repositories(db);
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  void debt(String id, {num? remaining, String? status, bool deleted = false}) {
    repos.debts.upsertLocal(<String, Object?>{
      'id': id,
      'patient_name': 'م',
      'total_amount': 1000,
      'paid_amount': 0,
      'remaining': ?remaining,
      'status': ?status,
    });
    if (deleted) {
      db.db.execute('UPDATE debts SET _deleted = 1 WHERE id = ?', [id]);
    }
  }

  num legacy() => repos.debts
      .getAll()
      .where((d) => d['status'] != 'paid')
      .fold<num>(0, (s, d) => s + jsNumOr0(d['remaining']));

  test('🔴 الجمعُ الجديد يطابق دارتَ حرفياً', () {
    debt('a', remaining: 500, status: 'unpaid');
    debt('b', remaining: 300, status: 'partial');
    debt('c', remaining: 200, status: 'paid'); // مسدَّد ⇒ لا يُحتسب
    debt('d', remaining: 150); // 🔴 بلا حالة ⇒ يُحتسب (كما دارت)
    debt('e', remaining: null, status: 'unpaid'); // remaining فارغة ⇒ 0
    debt('f', remaining: 999, status: 'unpaid', deleted: true); // محذوف ⇒ لا
    expect(repos.debts.openRemainingTotal(), legacy());
    expect(repos.debts.openRemainingTotal(), 950); // 500+300+150+0
  });

  test('قاعدةٌ فارغة ⇒ صفر', () {
    expect(repos.debts.openRemainingTotal(), 0);
  });
}
