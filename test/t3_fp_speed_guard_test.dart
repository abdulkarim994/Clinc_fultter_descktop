/// T3 — حارس هجرة 0131 (تسريع البصمة). نصي بحت.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _code(String p) => File(p)
    .readAsStringSync()
    .split('\n')
    .where((l) => !l.trimLeft().startsWith('--'))
    .join('\n');

String _fn(String code, String name) {
  final i = code.indexOf('create or replace function public.$name(');
  expect(i, greaterThanOrEqualTo(0), reason: name);
  return code.substring(i, code.indexOf(r'$fn$;', code.indexOf(r'$fn$', i) + 4) + 5);
}

String _hashExpr(String f) {
  final a = f.indexOf('rs as (');
  final b = f.indexOf('d as (');
  final c = f.indexOf('ds as (');
  final e = f.indexOf('from rs, ds;');
  return '${f.substring(a, b)}|${f.substring(c, e)}'.replaceAll(RegExp(r'\s+'), ' ');
}

void main() {
  final m = _code('supabase/migrations/0131_money_fp_speed.sql');
  final rb = _code('supabase/rollback/0131_money_fp_speed.sql');
  final m129 = _code('supabase/migrations/0129_money_month_fp_hash.sql');
  final m128 = _code('supabase/migrations/0128_money_month_snapshots.sql');

  test('fp formula text unchanged vs 0129', () {
    expect(_hashExpr(_fn(m, 'money_month_fp')), _hashExpr(_fn(m129, 'money_month_fp')));
    final f = _fn(m, 'money_month_fp');
    expect(f, contains('md5(string_agg(r.rent'));
    expect(f, contains('order by r.rent collate "C", r.rid collate "C"'));
    expect(f, contains('security definer'));
    expect(f, contains('set search_path = public, app_private, pg_temp'));
  });

  test('index is non-partial, ON ONLY + per partition + attach, one tx', () {
    expect(m, contains('on only public.sync_rows (user_id, entity, (substr(payload ->> \'date\', 1, 7)), id);'));
    final idx = m.substring(m.indexOf('idx_sync_rows_user_entity_datem'), m.indexOf('do \$do\$'));
    expect(idx, isNot(contains('where')));
    expect(m, contains('attach partition'));
    expect(m.trimLeft().startsWith('begin;'), isTrue);
    expect(m.trimRight().endsWith('commit;'), isTrue);
    expect(_fn(m, 'money_month_fp'), contains('any (array(select r.rdebt'));
  });

  test('get_money_snapshots selects stored rows before fp', () {
    final g = _fn(m, 'get_money_snapshots');
    final loop = g.indexOf('for m in select distinct s0.month');
    expect(loop, greaterThanOrEqualTo(0));
    expect(g.indexOf('from public.money_month_snapshots s0'), greaterThan(loop));
    expect(g.indexOf('money_month_fp(v_tenant, m)'), greaterThan(g.indexOf('order by 1 loop')));
    expect(g, contains('s.fp = v_fp'));
    expect(g, contains('app_private.my_clinics()'));
  });

  test('grants unchanged, no anon', () {
    expect(m, contains('revoke all on function public.get_money_snapshots(text[]) from public, anon;'));
    expect(m, contains('grant execute on function public.get_money_snapshots(text[]) to authenticated;'));
    expect(m, contains('revoke all on function public.money_month_fp(uuid, text) from public, anon, authenticated;'));
    expect(RegExp(r'grant[^;]*\banon\b', caseSensitive: false).hasMatch(m), isFalse);
    expect(RegExp(r'grant[^;]*\banon\b', caseSensitive: false).hasMatch(rb), isFalse);
  });

  test('rollback restores 0129 fp and 0128 get_money_snapshots exactly', () {
    expect(_fn(rb, 'money_month_fp'), _fn(m129, 'money_month_fp'));
    expect(_fn(rb, 'get_money_snapshots'), _fn(m128, 'get_money_snapshots'));
    expect(rb, contains('drop index if exists public.idx_sync_rows_user_entity_datem'));
  });
}
