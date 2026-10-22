/// E2 — قائمةُ الديون المفتوحةُ + صفحاتُ المسدَّد + كشفُ الحساب بفلاتر SQL.
library;

import 'package:dental_clinic_flutter/app/providers.dart' show reposProvider;
import 'package:dental_clinic_flutter/core/utils/js_compat.dart';
import 'package:dental_clinic_flutter/features/finance/money_tables.dart';
import 'package:dental_clinic_flutter/features/finance/scoped_money_reads.dart';
import 'package:dental_clinic_flutter/features/finance/statement_logic.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'money_db_fixture.dart';

int _cents(Object? v) => (jsNumOr0(v) * 100).round();

void main() {
  late MoneyFixture fx;
  setUpAll(() => fx = buildMoneyFixture(total: 20000));
  tearDownAll(() => fx.dispose());

  test('الديون المفتوحة: مجاميع remaining/paid مطابقة للمسار القديم بالسنت', () {
    final c = ProviderContainer(
        overrides: [reposProvider.overrideWithValue(fx.repos)]);
    addTearDown(c.dispose);
    final open = c.read(debtsOnlyProvider);
    final old = [
      for (final d in fx.repos.debts.getAll())
        if (d['status'] != 'paid') d,
    ];
    int sum(List<Map<String, Object?>> l, String k) =>
        l.fold(0, (a, d) => a + _cents(d[k]));
    expect(open.length, old.length);
    expect(open.length, greaterThan(10));
    expect(sum(open, 'remaining'), sum(old, 'remaining'));
    expect(sum(open, 'paidAmount'), sum(old, 'paidAmount'));
    expect([for (final d in open) d['id']], [for (final d in old) d['id']]);
    // شاهدٌ سالب: مجموعٌ ينقص دَيناً يجب أن يختلف.
    expect(sum(open.skip(1).toList(), 'remaining') == sum(old, 'remaining'),
        isFalse);
  });

  test('عدّاد: القائمة المفتوحة لا تقرأ صفوف المسدَّد', () {
    final open = fx.repos.debts.getAll().length;
    final c = ProviderContainer(
        overrides: [reposProvider.overrideWithValue(fx.repos)]);
    addTearDown(c.dispose);
    final list = c.read(debtsOnlyProvider);
    final paid = fx.db
        .query("SELECT COUNT(*) c FROM debts WHERE _deleted=0 AND status='paid'")
        .first['c'] as int;
    expect(paid, greaterThan(0), reason: 'الفيكستشر بلا مسدَّد');
    expect(list.any((d) => d['status'] == 'paid'), isFalse);
    expect(list.length, open - paid);
  });

  test('صفحات المسدَّد: تغطي كلَّ المسدَّد بلا تكرار + مجموع SQL = دارت', () {
    final all = <Map<String, Object?>>[];
    ({String date, String id})? cur;
    for (var i = 0; i < 1000; i++) {
      final page = paidDebtsPage(fx.repos, after: cur, limit: 50);
      if (page.isEmpty) break;
      expect(page.length, lessThanOrEqualTo(50));
      all.addAll(page);
      final l = page.last;
      cur = (date: '${l['date'] ?? ''}', id: '${l['id']}');
    }
    final expected = [
      for (final d in fx.repos.debts.getAll())
        if (d['status'] == 'paid') '${d['id']}',
    ];
    expect({for (final d in all) '${d['id']}'}, expected.toSet());
    expect(all.length, expected.length);
    final dates = [for (final d in all) '${d['date'] ?? ''}'];
    expect(dates, [...dates]..sort((a, b) => b.compareTo(a)));
    final dartCents = all.fold<int>(0, (a, d) => a + _cents(d['paidAmount'] ?? d['paid_amount']));
    expect(paidDebtsPaidCents(fx.repos), dartCents);
    expect(paidDebtsPaidCents(fx.repos) + 1 == dartCents, isFalse);
  });

  test('كشف الحساب: فلاتر SQL تعطي نفس المخرج وتحمّل صفوفاً أقل', () {
    final r = fx.repos.records.getAll().cast<Map<String, Object?>>();
    final dates = [for (final x in r) '${x['date'] ?? ''}']..sort();
    final from = dates.first, to = dates.last;
    final names = [
      for (final x in r)
        if (jsTruthy(x['name'])) '${x['name']}',
    ];
    final q = names.first.substring(0, 2);
    final clinic = fx.clinics.first;
    final full = statementTables(fx.repos,
        from: from, to: to, scopedDebts: false);
    for (final (qq, cl) in [
      ('', <String>{}),
      (q, <String>{}),
      ('', {clinic}),
      (q, {clinic}),
      ('لا-يوجد-اسم-كهذا', <String>{}),
    ]) {
      final pushed = statementTables(fx.repos,
          from: from, to: to, scopedDebts: false, nameQuery: qq, clinics: cl);
      final a = financialStatement(full.records, full.prosthetics, full.debts,
          from: from, to: to, clinics: cl, nameQuery: qq);
      final b = financialStatement(
          pushed.records, pushed.prosthetics, pushed.debts,
          from: from, to: to, clinics: cl, nameQuery: qq);
      String fp(List<StatementGroup> g) => [
            for (final x in g) '${x.clinic}|${x.total}|${x.patients}',
          ].join('\n');
      expect(fp(b), fp(a), reason: '$qq / $cl');
      expect(statementTotals(b), statementTotals(a));
      if (qq.isNotEmpty || cl.isNotEmpty) {
        expect(pushed.records.length, lessThan(full.records.length),
            reason: 'الفلتر لم يُقلّل الصفوف المحمّلة');
      }
    }
    // شاهد سالب: فلترٌ خاطئ (اسم آخر) يجب أن يُنتج كشفاً مختلفاً.
    final wrong = statementTables(fx.repos,
        from: from, to: to, scopedDebts: false, nameQuery: 'لا-يوجد-اسم-كهذا');
    final a = financialStatement(full.records, full.prosthetics, full.debts,
        from: from, to: to, nameQuery: q);
    final b = financialStatement(wrong.records, wrong.prosthetics, wrong.debts,
        from: from, to: to, nameQuery: q);
    expect(statementTotals(b) == statementTotals(a), isFalse);
  });
}
