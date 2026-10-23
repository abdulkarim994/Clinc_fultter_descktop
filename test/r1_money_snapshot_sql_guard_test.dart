/// R1 — حارسُ هجرة 0128 (لقطات الأرباح الشهرية على الخادم). نصيٌّ بحت، بلا اتصال بقاعدة.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

String _read(String p) => File(p).readAsStringSync();

void main() {
  final sql = _read('supabase/migrations/0128_money_month_snapshots.sql');
  final rb = _read('supabase/rollback/0128_money_month_snapshots.sql');
  final code = sql
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('--'))
      .join('\n');

  String fn(String name) {
    final i = code.indexOf('create or replace function public.$name(');
    expect(i, greaterThanOrEqualTo(0), reason: 'missing $name');
    final j = code.indexOf(r'$fn$;', code.indexOf(r'$fn$', i) + 4);
    return code.substring(i, j);
  }

  const rpcs = {
    'money_month_fingerprints': 'text[]',
    'get_money_snapshots': 'text[]',
    'upsert_money_snapshots': 'text, text, jsonb',
  };

  test('all functions exist, SECURITY DEFINER with fixed search_path', () {
    for (final n in [...rpcs.keys, 'money_month_fp']) {
      final b = fn(n);
      expect(b, contains('security definer'), reason: n);
      expect(b, contains('set search_path = public, app_private, pg_temp'),
          reason: n);
    }
  });

  test('RPCs granted to authenticated only; revoked from anon/public', () {
    rpcs.forEach((n, args) {
      expect(code, contains('revoke all on function public.$n($args) from public, anon;'));
      expect(code, contains('grant execute on function public.$n($args) to authenticated;'));
      expect(RegExp('grant[^;]*public\\.$n[^;]*(anon|public)\\b[^;]*;')
          .hasMatch(code.replaceAll('to authenticated', '')), isFalse);
    });
    // helper: no grant at all
    expect(code, contains('revoke all on function public.money_month_fp(uuid, text) from public, anon, authenticated;'));
    expect(code.contains('grant execute on function public.money_month_fp'), isFalse);
  });

  test('table: RLS on, no policy, no direct grants', () {
    expect(code, contains('create table if not exists public.money_month_snapshots'));
    expect(code, contains('enable row level security'));
    expect(code, contains('revoke all on table public.money_month_snapshots from public, anon, authenticated;'));
    expect(RegExp(r'create policy', caseSensitive: false).hasMatch(code), isFalse);
    expect(RegExp(r'grant\s+[a-z, ]+\s+on\s+(table\s+)?public\.money_month_snapshots').hasMatch(code), isFalse);
    expect(code, contains('primary key (user_id, clinic_key, month)'));
    expect(sql, contains("set lock_timeout"));
  });

  test('rollback drops every object', () {
    expect(rb, contains('drop function if exists public.upsert_money_snapshots(text, text, jsonb);'));
    expect(rb, contains('drop function if exists public.get_money_snapshots(text[]);'));
    expect(rb, contains('drop function if exists public.money_month_fingerprints(text[]);'));
    expect(rb, contains('drop function if exists public.money_month_fp(uuid, text);'));
    expect(rb, contains('drop table if exists public.money_month_snapshots;'));
  });

  test('fingerprint includes tombstones and uses incomeDate + debtId', () {
    final b = fn('money_month_fp');
    expect(b, contains("'incomeDate'"));
    expect(b, contains("'debtId'"));
    expect(b, contains("'debts'"));
    // R (rows) CTE must not filter out deleted rows
    final r = b.substring(b.indexOf('with r as'), b.indexOf('rs as'));
    expect(RegExp(r'not\s+s\._deleted').hasMatch(r), isFalse);
    expect(r, isNot(contains('_deleted = false')));
    // live_count counts live rows only
    expect(b, contains('not r.rdel'));
    expect(b, contains('md5('));
  });

  test('inputs validated: month regex, 36 cap, owner-only upsert', () {
    for (final n in rpcs.keys) {
      expect(fn(n), contains(r"'^[0-9]{4}-[0-9]{2}$'"), reason: n);
    }
    expect(fn('money_month_fingerprints'), contains('> 36'));
    expect(fn('get_money_snapshots'), contains('> 36'));
    expect(fn('get_money_snapshots'), contains('app_private.my_clinics()'));
    expect(fn('upsert_money_snapshots'), contains('return false'));
    expect(fn('upsert_money_snapshots'), contains('is distinct from p_expected_fp'));
    expect(fn('upsert_money_snapshots').contains('delete from'), isFalse);
  });
}
