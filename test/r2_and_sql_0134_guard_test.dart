import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// حارسُ هجرة 0134 — البندان 2 و3 من خطة الإصلاح:
///   • إصلاحُ علة 0133 (`c.fc` غيرُ معرَّف ⇒ 42703) في compute_money_month.
///   • work_mem = 32MB على الدالة.
///   • بناءُ اللقطات على الخادم عبر pg_cron، والعميلُ لم يعد يرفعها.
void main() {
  group('SQL 0134 — money snapshots cron + compute fix', () {
    late String sql;
    setUpAll(() {
      sql = File('supabase/migrations/0134_money_snapshots_cron.sql')
          .readAsStringSync();
    });

    test('compute_money_month fixes the c.fc bug and sets work_mem', () {
      final start = sql.indexOf(
        'create or replace function public.compute_money_month',
      );
      expect(start, greaterThan(0));
      final end = sql.indexOf(r'$fn$;', start);
      expect(end, greaterThan(start));
      final body = sql.substring(start, end);

      // علةُ 0133: `c.fc` غيرُ موجودٍ في rc (المعرَّفُ c.pd) ⇒ كلُّ نداء يفشل.
      expect(body.contains('c.fc'), isFalse);
      expect(body, contains('c.pd'));
      expect(body, contains("set work_mem = '32MB'"));
      expect(body, contains('security definer'));
      expect(body, contains('collate "C"'));
    });

    test('builder is cron-only and idempotent', () {
      expect(
        sql,
        contains('create or replace function public.build_money_snapshots'),
      );
      expect(sql, contains("set statement_timeout = 0"));
      expect(
        sql,
        contains(
          'revoke all on function public.build_money_snapshots(integer) '
          'from public, anon, authenticated;',
        ),
      );
      expect(sql, contains("jobname = 'money-snapshots-15m'"));
      expect(sql, contains("'*/15 * * * *'"));
      expect(sql, contains('select public.build_money_snapshots(24)'));
      expect(sql, contains("to_char((now() at time zone 'utc'), 'YYYY-MM')"));
    });

    test('rollback unschedules and drops the builder', () {
      final rb = File(
        'supabase/rollback/0134_money_snapshots_cron.sql',
      ).readAsStringSync();
      expect(rb, contains("cron.unschedule('money-snapshots-15m')"));
      expect(
        rb,
        contains('drop function if exists public.build_money_snapshots(integer)'),
      );
    });

    test('client no longer schedules snapshot uploads', () {
      final providers = File('lib/app/providers.dart').readAsStringSync();
      final serving = File(
        'lib/features/finance/money_snapshot_serving.dart',
      ).readAsStringSync();
      expect(providers.contains('moneySnapshotUploaderProvider'), isFalse);
      expect(serving.contains('moneySnapshotUploaderProvider'), isFalse);
    });
  });
}
