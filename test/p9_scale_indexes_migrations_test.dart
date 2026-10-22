/// ============================================================================
///  اختبارات P9 — فهارسُ التوسّع (0114) ودالّةُ الشهر بالنطاق (0115)
/// ============================================================================
///
///  حرّاسُ مصدرٍ على ملفّي الهجرة (لا قاعدةَ في الاختبار): القراراتُ
///  المقيسةُ في CHANGES.md تُثبَّت هنا كي لا يُعيدها تعديلٌ لاحقٌ بصمت.
///
///  الشاهدُ السالب الرئيسي: فهرسُ التاريخ **بلا** شرط `_deleted` — لأنّ
///  `fetch_entity_range` تعيد الشواهد، وفهرسٌ جزئيٌّ `NOT _deleted` لا
///  يستعمله المخطِّطُ لها فيعود المسحُ الكامل. ومعه: إعادةُ فحص LIKE في
///  0115 (حذفُها يغيّر الدلالة) وسحبُ المنح من anon.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _m0114 = 'supabase/migrations/0114_scale_indexes.sql';
const _m0115 = 'supabase/migrations/0115_fetch_entity_month_range.sql';

/// الكودُ الحيُّ لملفِّ SQL: بلا تعليقات `--` (سطراً كاملاً أو ذيلاً)،
/// بأحرفٍ صغيرة ومسافاتٍ موحَّدة — كي لا يُخدع الحارسُ بنصٍّ في تعليق.
String liveSql(String path) => File(path)
    .readAsLinesSync()
    .map((l) {
      final i = l.indexOf('--');
      return i == -1 ? l : l.substring(0, i);
    })
    .join(' ')
    .toLowerCase()
    .replaceAll(RegExp(r'\s+'), ' ');

/// نصُّ الجملة التي تبدأ بـ[head] حتى أوّل `;` بعدها.
String statement(String sql, String head) {
  final i = sql.indexOf(head);
  expect(i, isNot(-1), reason: 'الجملة «$head» غائبة');
  final end = sql.indexOf(';', i);
  return sql.substring(i, end == -1 ? sql.length : end);
}

void main() {
  group('P9/0114 — فهارس sync_rows', () {
    late String sql;
    setUp(() => sql = liveSql(_m0114));

    test('🔴 فهرسُ التاريخ بلا شرط _deleted (fetch_entity_range تعيد الشواهد)',
        () {
      final s = statement(
          sql, 'create index if not exists idx_sync_rows_user_entity_date');
      expect(s, contains("(user_id, entity, (payload ->> 'date'), id)"));
      expect(s, contains("where (payload ->> 'date') is not null"));
      expect(s, isNot(contains('_deleted')),
          reason: '🔴 فهرسٌ جزئيٌّ NOT _deleted لا يخدم fetch_entity_range');
      // ترتيبٌ افتراضيٌّ عمداً: المستدعون يقارنون بـ >= و <= الافتراضيين.
      expect(s, isNot(contains('collate')),
          reason: 'فهرسُ "C" لا يُستعمل لمقارنةٍ بالترتيب الافتراضي');
    });

    test('🔴 فهرسُ الاسم "C" ليس في 0114 (0110 «يحتوي» لا يستعمله) — مؤجَّلٌ في tool/perf',
        () {
      // مراجعة wave A: search_patients_v2 (0110) يجمع الدلاء من مسحٍ واحدٍ
      // بـ LIKE '%q%' — لا شرطَ "C" مساواةٍ/نطاقٍ ⇒ الفهرسُ بلا مستدعٍ.
      expect(sql, isNot(contains('idx_sync_rows_pat_nname_c')));
      final opt = liveSql('tool/perf/optional_0114b_patients_nname_c.sql');
      final s =
          statement(opt, 'create index if not exists idx_sync_rows_pat_nname_c');
      expect(s, contains(
          "(user_id, (public.norm_name(payload ->> 'name') collate \"c\"), id)"));
      expect(s, contains("where entity = 'patients' and not _deleted"));
    });

    test('🔴 لا CONCURRENTLY على الأب المقسَّم (يفشل على جدولٍ مقسَّم)', () {
      expect(sql, isNot(contains('concurrently')));
    });

    test('lock_timeout قبل البناء ويُعاد بعده', () {
      final lt = sql.indexOf("set lock_timeout");
      final ci = sql.indexOf('create index');
      expect(lt, isNot(-1));
      expect(lt < ci, isTrue, reason: 'المهلة يجب أن تسبق البناء');
      expect(sql, contains('reset lock_timeout'));
    });

    test('لا فهرسَ بلا استعلامٍ مسمّى: لا debts/expenses/prosthetics هنا', () {
      expect(sql, isNot(contains("'status'")));
      expect(sql, isNot(contains("'category'")));
      expect(sql, isNot(contains("'labname'")));
      expect(RegExp(r'create index').allMatches(sql).length, 1);
    });
  });

  group('P9/0115 — fetch_entity_month بالنطاق', () {
    late String sql;
    setUp(() => sql = liveSql(_m0115));

    test('التوقيعُ والإرجاعُ والافتراضيُّ كما الحيّ حرفياً', () {
      expect(sql, contains('create or replace function public.fetch_entity_month'
          '( p_entity text, p_month text, p_limit integer default 5000 )'));
      expect(sql, contains('returns setof public.sync_rows'));
      expect(sql, contains('least(coalesce(p_limit, 5000), 20000)'));
    });

    test('🔴 INVOKER + auth.uid() + search_path مثبَّت', () {
      expect(sql, contains('security invoker'));
      expect(sql, isNot(contains('security definer')));
      expect(sql, contains('set search_path = public'));
      expect(RegExp(r's\.user_id = auth\.uid\(\)').allMatches(sql).length, 2,
          reason: 'كلا الفرعين يرشّح بالمستخدم');
      expect(RegExp(r's\._deleted = false').allMatches(sql).length, 2,
          reason: 'الدالةُ لا تعيد الشواهد — كما كانت');
    });

    test('🔴 النطاقُ فهرسيٌّ وLIKE باقٍ إعادةَ فحصٍ في الفرعين', () {
      expect(sql, contains("(s.payload ->> 'date') >= p_month"));
      expect(sql, contains("(s.payload ->> 'date') < v_hi"));
      expect(
          RegExp(r"\(s\.payload ->> 'date'\) like p_month \|\| '%'")
              .allMatches(sql)
              .length,
          2,
          reason: '🔴 حذفُ إعادة الفحص يغيّر المجموعة المعادة لقيمٍ شاذّة');
      expect(sql, contains("order by (s.payload ->> 'date'), s.id"));
    });

    test('الصيغةُ غير YYYY-MM ⇒ المسارُ القديم (لا خطأ تحويلِ تاريخ)', () {
      expect(sql, contains(r"p_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'"));
      expect(sql, contains("left(p_month, 4) <> '0000'"));
      expect(sql, contains("p_month <> '9999-12'"));
      expect(sql, contains(' else '));
    });

    test('🔴 المنحُ: authenticated وحدَه (الحيُّ اليوم ممنوحٌ لـ public/anon)',
        () {
      expect(sql, contains(
          'revoke all on function public.fetch_entity_month(text, text, integer) from public'));
      expect(sql, contains(
          'revoke all on function public.fetch_entity_month(text, text, integer) from anon'));
      expect(sql, contains(
          'grant execute on function public.fetch_entity_month(text, text, integer) to authenticated'));
      expect(sql, isNot(contains('to anon')));
    });
  });
}
