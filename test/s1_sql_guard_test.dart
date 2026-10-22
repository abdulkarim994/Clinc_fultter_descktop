/// S1/S6 — حارسُ ملفّات الهجرة الجديدة (0125–0127): وجودها، منحُها، رجوعُها،
/// وأنّ الدوال القديمة التي يعتمد عليها البناء 2416 لم تُمَسّ.
/// نصيٌّ بحت (لا اتصال بأيّ قاعدة) — نمطُ م221.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

String _read(String path) => File(path).readAsStringSync();

/// يزيل التعليقات (-- …) كي لا يُخدَع الحارسُ بنصٍّ في الشرح.
String _code(String sql) => sql
    .split('\n')
    .map((l) {
      final i = l.indexOf('--');
      return i < 0 ? l : l.substring(0, i);
    })
    .join('\n');

void main() {
  const mig = 'supabase/migrations';
  const rb = 'supabase/rollback';
  const files = {
    '0125_sync_scale_indexes_v2.sql': ['debt_is_open'],
    '0126_sync_read_rpcs_v2.sql': [
      'fetch_patient_history_v2',
      'fetch_entity_range_v2',
      'pull_changes_v2',
    ],
    '0127_bootstrap_window.sql': ['bootstrap_window'],
  };

  test('كلُّ هجرةٍ جديدةٍ لها ملفُّ rollback بالاسم نفسه', () {
    for (final f in files.keys) {
      expect(File(p.join(mig, f)).existsSync(), isTrue, reason: f);
      expect(File(p.join(rb, f)).existsSync(), isTrue, reason: 'rollback $f');
    }
  });

  test('كلُّ دالةٍ جديدةٍ: create or replace + drop في الـrollback', () {
    files.forEach((f, fns) {
      final up = _code(_read(p.join(mig, f)));
      final down = _code(_read(p.join(rb, f)));
      for (final fn in fns) {
        expect(up, contains('create or replace function public.$fn('),
            reason: '$f يعرّف $fn');
        expect(down, contains('drop function if exists public.$fn('),
            reason: 'rollback يُسقط $fn');
      }
    });
  });

  test('الفهارسُ: IF NOT EXISTS في الأمام و IF EXISTS في الخلف', () {
    final up = _code(_read(p.join(mig, '0125_sync_scale_indexes_v2.sql')));
    final down = _code(_read(p.join(rb, '0125_sync_scale_indexes_v2.sql')));
    final created = RegExp(r'create index if not exists (\w+)')
        .allMatches(up)
        .map((m) => m[1]!)
        .toList();
    expect(created.length, 6);
    expect(RegExp(r'create index (?!if not exists)').hasMatch(up), isFalse);
    for (final i in created) {
      expect(down, contains('drop index if exists public.$i;'), reason: i);
    }
    // M3: على الأب ON ONLY فقط (الشرائح في 0125b)، M6: الفهرس غير المستعمل (1) محذوف.
    expect(RegExp(r'create index if not exists \w+\s+on only public\.sync_rows')
        .allMatches(up)
        .length, 6);
    expect(up, isNot(contains('idx_sync_rows_live_entity_date')));
    // كلُّها جزئيةٌ على الصفوف الحيّة.
    for (final m in RegExp(r'create index if not exists \w+[^;]*;').allMatches(up)) {
      expect(m[0], contains('not _deleted'));
    }
  });

  test('لا منحَ لـanon/public: revoke صريحٌ + grant لـauthenticated وحده', () {
    for (final f in files.keys) {
      final up = _code(_read(p.join(mig, f))).replaceAll(RegExp(r'\s+'), ' ');
      expect(up, isNot(matches(RegExp(r'grant [^;]* to (anon|public)\b'))),
          reason: f);
      final grants = RegExp(r'grant execute on function ([\w.]+)\(([^)]*)\) to (\w+);')
          .allMatches(up)
          .toList();
      final revokes = RegExp(
              r'revoke all on function ([\w.]+)\(([^)]*)\) from public, anon;')
          .allMatches(up)
          .toList();
      expect(grants, isNotEmpty, reason: f);
      for (final g in grants) {
        // service_role مسموحٌ لـ debt_is_open وحدها (صيانة الفهرس 6، m6) — لا anon/public أبداً.
        final okRole = g[3] == 'authenticated' ||
            (g[3] == 'service_role' && g[1] == 'public.debt_is_open');
        expect(okRole, isTrue, reason: '$f ${g[1]} -> ${g[3]}');
        expect(
            revokes.any((r) => r[1] == g[1] && r[2] == g[2]), isTrue,
            reason: '$f: revoke من public, anon قبل منح ${g[1]}');
      }
    }
  });

  test('الدوالُّ الجديدة لا تُعيد تعريف القديمة ولا تُسقطها', () {
    const legacy = [
      'pull_changes',
      'fetch_patient_history',
      'fetch_entity_range',
      'fetch_entity_month',
      'apply_changes',
    ];
    for (final f in files.keys) {
      for (final src in [_code(_read(p.join(mig, f))), _code(_read(p.join(rb, f)))]) {
        for (final fn in legacy) {
          expect(
              RegExp('(create or replace function|drop function( if exists)?|alter function)\\s+public\\.$fn\\s*\\(')
                  .hasMatch(src),
              isFalse,
              reason: '$f لا يمسّ $fn (البناء 2416)');
        }
      }
    }
  });

  test('بلا كتابة بيانات: لا insert/update/delete/truncate على الجداول', () {
    for (final f in files.keys) {
      final up = _code(_read(p.join(mig, f))).toLowerCase();
      expect(RegExp(r'\b(insert into|delete from|truncate)\b').hasMatch(up), isFalse,
          reason: f);
      expect(RegExp(r'\bupdate\s+public\.').hasMatch(up), isFalse, reason: f);
    }
  });

  test('v2 تحفظ العقد: pull_changes_v2 نفسُ التوقيع ومفاتيحُ الإرجاع، ومقارنةُ صفّ', () {
    final up = _code(_read(p.join(mig, '0126_sync_read_rpcs_v2.sql')));
    final body = up.substring(up.indexOf('function public.pull_changes_v2'));
    for (final k in ["'rows'", "'safe'", "'archive_horizon'", "'horizon'"]) {
      expect(body, contains(k));
    }
    expect(body, contains('(txid, server_seq) > (p_page_txid'));
    expect(body, isNot(contains('txid = p_page_txid')),
        reason: 'لا OR-keyset القديم');
    expect(body, contains('security definer'));
    // مفصولةٌ عن التعليقات: لا LIKE في النطاق v2.
    final range = up.substring(up.indexOf('function public.fetch_entity_range_v2'),
        up.indexOf('function public.pull_changes_v2'));
    expect(range.toLowerCase(), isNot(contains(' like ')));
    expect(range, contains("(s.payload ->> 'date') <  v_to"));
    // السقف 2000 في الثلاث.
    expect(RegExp(r'least\(greatest\(coalesce\(p_limit, \d+\), 1\), 2000\)')
        .allMatches(up)
        .length, 3);
  });

  test('bootstrap_window: يُعيد high_water ويفلتر الأعضاء ويقرأ الديون المفتوحة', () {
    final up = _code(_read(p.join(mig, '0127_bootstrap_window.sql')));
    expect(up, contains("'high_water'"));
    expect(up, contains('can_see_row'));
    expect(up, contains('public.debt_is_open'));
    expect(up, contains('pg_snapshot_xmin'));
    expect(up, contains('security invoker'));
  });

  test('B2: debt_is_open يحوي فرع installments وimmutable ومنحُ service_role', () {
    final up = _code(_read(p.join(mig, '0125_sync_scale_indexes_v2.sql')));
    final fn = up.substring(up.indexOf('function public.debt_is_open'),
        up.indexOf('comment on function public.debt_is_open'));
    expect(fn, contains('immutable'));
    expect(fn, contains("'installments'"));
    expect(fn, contains('jsonb_array_elements'));
    expect(fn, contains('_deleted'));
    for (final k in ["'total'", "'totalAmount'", "'total_amount'", "'remaining'", "'status'"]) {
      expect(fn, contains(k));
    }
    expect(fn, contains('0.01'));
    expect(up, contains('grant execute on function public.debt_is_open(jsonb) to service_role;'));
    expect(up, contains('raise warning'));
  });

  test('M3: 0125b — CONCURRENTLY لكلّ شريحة + ATTACH + معالجة INVALID', () {
    final raw = _read(p.join(mig, '0125b_sync_scale_indexes_partitions.sql'));
    final up = _code(raw);
    expect(up, contains('create index concurrently if not exists'));
    expect(up, contains('attach partition'));
    expect(up, contains('not x.indisvalid'));
    expect(up, contains('drop index concurrently if exists'));
    expect(RegExp(r'\bbegin\b\s*;').hasMatch(up), isFalse, reason: 'خارج معاملة');
    final down = _code(_read(p.join(rb, '0125_sync_scale_indexes_v2.sql')));
    expect(down, contains("set local lock_timeout = '5s'"));
  });

  test('M4: history بلا OR بين patient_id وpatient_name (فروع UNION ALL)', () {
    final up = _code(_read(p.join(mig, '0126_sync_read_rpcs_v2.sql')));
    final h = up.substring(up.indexOf('function public.fetch_patient_history_v2'),
        up.indexOf('function public.fetch_entity_range_v2'));
    expect(RegExp(r'=\s*v_key\s+or\s+nullif', multiLine: true).hasMatch(h), isFalse);
    expect('union all'.allMatches(h).length, greaterThanOrEqualTo(3));
    expect(h, contains('distinct on (p.entity, p.id)'));
  });

  test('M1/M2: مرشِّحٌ مسبقٌ للأعضاء قبل can_see_row في كلّ الدوال', () {
    for (final f in ['0126_sync_read_rpcs_v2.sql', '0127_bootstrap_window.sql']) {
      final up = _code(_read(p.join(mig, f))).replaceAll(RegExp(r'\s+'), ' ');
      final pre = RegExp(r"<> ''?settings''? and (s\.)?clinic_id = any \(\$?\w+\)+ or app_private\.can_see_row")
          .allMatches(up)
          .length;
      final all = 'app_private.can_see_row('.allMatches(up).length;
      // can_see_row ينادى دائماً بعد المرشِّح (عدا تعريفٍ لا يوجد هنا).
      expect(pre, all, reason: '$f: كلُّ استدعاءٍ مسبوقٌ بالمرشِّح');
      expect(pre, greaterThan(0));
    }
  });

  test('B1/m1: bootstrap فيه مرحلةٌ بلا تاريخ، وmax_* مفلترةٌ بالرؤية', () {
    final up = _code(_read(p.join(mig, '0127_bootstrap_window.sql')));
    expect(up, contains("coalesce(s.payload ->> ''date'', '''') = ''''"));
    expect(up, contains('v_phase > 12'));
    expect(up, contains('v_phase < 12'));
    final max = up.substring(up.indexOf('if p_hw is null then'), up.indexOf('v_since :='));
    expect(max, contains('can_see_row'));
  });
}
