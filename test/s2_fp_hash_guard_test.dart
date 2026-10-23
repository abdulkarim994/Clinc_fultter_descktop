/// S2 — حارس هجرة 0129 (بصمة الشهر بالتجزئة). نصي بحت.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _code(String p) => File(p)
    .readAsStringSync()
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('--'))
    .join('\n');

String _fp(String code) {
  final i = code.indexOf('create or replace function public.money_month_fp(');
  expect(i, greaterThanOrEqualTo(0));
  return code.substring(i, code.indexOf(r'$fn$;', code.indexOf(r'$fn$', i) + 4) + 5);
}

void main() {
  final m = _code('supabase/migrations/0129_money_month_fp_hash.sql');
  final rb = _code('supabase/rollback/0129_money_month_fp_hash.sql');
  final o = _code('supabase/migrations/0128_money_month_snapshots.sql');

  test('0129 hashes id/txid/_deleted with string_agg', () {
    final f = _fp(m);
    expect(f, contains('string_agg(r.rent'));
    expect(f, contains('r.rid'));
    expect(f, contains('r.rtx::text'));
    expect(f, contains('r.rdel::text'));
    expect(f, contains('order by r.rent'));
    expect(f, isNot(contains('rs.cnt')));
    expect(f, contains('security definer'));
    expect(f, contains('set search_path = public, app_private, pg_temp'));
    expect(f, contains('returns table (fp text, live_count integer, max_txid bigint)'));
  });

  test('rollback restores 0128 body exactly', () {
    expect(_fp(rb), _fp(o));
    expect(rb, contains('drop index if exists public.idx_sync_rows_records_income_month'));
  });

  test('grants unchanged, no anon/public access', () {
    for (final s in [m, rb]) {
      expect(s,
          contains('revoke all on function public.money_month_fp(uuid, text) from public, anon, authenticated;'));
      expect(RegExp(r'grant\s+[^;]*(anon|public)', caseSensitive: false).hasMatch(s), isFalse);
      expect(s, isNot(contains('grant execute on function public.money_month_fp')));
    }
  });

  test('index on only + partitions + attach, same expression as function', () {
    const ex = "substr(payload ->> 'incomeDate', 1, 7)";
    expect(m, contains('on only public.sync_rows'));
    expect(m, contains('attach partition'));
    expect(m, contains(ex));
    expect(_fp(m), contains("substr(s.payload ->> 'incomeDate', 1, 7)"));
    expect(m, isNot(contains('delete from public.money_month_snapshots')));
  });
}
