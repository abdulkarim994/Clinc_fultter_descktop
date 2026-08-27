/// م227 (مرحلة اثنين — الجزء الحسابي) — **تجميعٌ واحدٌ بالشهر.**
///
///  ## ما تغيّر
///
///  شاشةُ الأرشيف كانت تُنادي `monthData` لكلِّ شهر، وكلُّ نداءٍ يمرّ على
///  القوائم **كاملةً أربعَ مرات**. فأربعةُ أشهرٍ = 16 مروراً على 8,500 صف،
///  و24 شهراً = 96 مروراً. الآن: **مرورٌ واحدٌ للتجميع** ثم كلُّ شهرٍ على
///  دلوه.
///
///  ## الأثرُ المقيس — بلا تجميل
///
///  الجزءُ الحسابيُّ معزولاً: **17.0 ← 8.5 م.ث = 2.0× بالضبط** عند 20 ألف
///  صف (وثابتةٌ ‎~2× على كلِّ المقاييس).
///
///  **لكن** الجزءَ الحسابيَّ **8% فقط** من زمن الشاشة: 17 م.ث من 212.7.
///  و**92% قراءةٌ خالصة** (`getAll` + فكُّ ترميز مدوّنة JSON لكلِّ صف).
///  فالمكسبُ آخرَ الأمر **غيرُ محسوسٍ اليوم** — وأقولُه صريحاً.
///
///  وقيمتُه في المستقبل: الجزءُ الحسابيُّ ينمو **ضرباً بعددِ الأشهر** أمّا
///  التجميعُ فلا. عند 24 شهراً يصير الحسابُ ‎~102 م.ث قبل و‎~8.5 بعد.
///
///  ## وطريقٌ خاطئٌ سلكتُه ثم تراجعتُ — بالقياس
///
///  جرّبتُ أولاً **قراءةً محدودةً لكلِّ شهرٍ من SQL** (نطاقٌ مفهرسٌ ∪ شواذُّ
///  التاريخ). فكانت **أسوأ**: 210 ← 324 م.ث. والسببُ مقيسٌ لا مُخمَّن:
///  البياناتُ أربعةُ أشهرٍ ⇒ كلُّ شهرٍ **ربعُ الجدول**، و**مسحُ نطاقٍ
///  بالفهرس أبطأُ من المسح التسلسلي حين يعيد ربعَ الصفوف**. ولم يُنقذه
///  فهرسٌ جزئيٌّ للشواذّ. فأُلغي المسارُ كلُّه.
///
///  ## والخلاصةُ التي تقود المرحلةَ التالية
///
///  الأرشيفُ **92% قراءة**. فلا م226 ولا م227 يمسّان ذلك. والجوابُ الحقيقيُّ
///  هو **جدولُ المجاميع الشهرية المحفوظة** (مرحلة ثلاث) — كلفتُه عددُ
///  الأشهر لا عددُ الصفوف، فلا يقرأ صفاً أصلاً.
library;

import 'dart:convert';

import 'package:dental_clinic_flutter/features/archive/month_stats.dart'
    show groupByMonth, monthData, monthsOf;
import 'package:flutter_test/flutter_test.dart';

import 'perf/m222_data.dart' hide JMap;

typedef JMap = Map<String, Object?>;

/// المرجع: ما كان `_inMonth` يختاره — مطابقةُ بادئةٍ حرفياً.
List<JMap> refInMonth(List<JMap> rows, String m) =>
    [for (final r in rows) if ('${r['date'] ?? ''}'.startsWith(m)) r];

void main() {
  group('م227/١ — الدلوُ يساوي `_inMonth` بالضبط', () {
    test('الحالاتُ الحدّية للتواريخ', () {
      final rows = <JMap>[
        {'id': 'a', 'date': '2026-08-01'}, // أولُ الشهر
        {'id': 'b', 'date': '2026-08-31'}, // آخرُه
        {'id': 'c', 'date': '2026-07-31'}, // الشهرُ السابق
        {'id': 'd', 'date': '2026-09-01'}, // التالي
        {'id': 'e', 'date': '2026-08'}, // **شاذٌّ: سبعةُ محارف**
        {'id': 'f', 'date': '2026-8'}, // شاذٌّ لا ينتمي لشهر
        {'id': 'g', 'date': '2026-'}, // أقصرُ من سبعة
        {'id': 'h', 'date': ''}, // فارغ
        {'id': 'i'}, // بلا مفتاحِ تاريخ
        {'id': 'j', 'date': '2026-08-0'}, // تسعةُ محارف
      ];
      final g = groupByMonth(rows);
      // **القيدُ المعلَن:** التكافؤُ لمفاتيحِ شهرٍ **بسبعةِ محارف** — وهي
      // الوحيدةُ التي يستعملها التطبيق (`monthsOf` تُنتجها، و`detailMonth`
      // واحدٌ منها). أمّا مفتاحٌ بستةٍ (`'2026-8'`) فليس شهراً في هذا النظام،
      // ولا يُسأل عنه أبداً — وسؤالٌ عنه يعطي دلواً فارغاً بدل مطابقةِ بادئة.
      for (final m in ['2026-07', '2026-08', '2026-09', '2026-12']) {
        expect(m.length, 7, reason: 'القيدُ نفسُه مُختبَر');
        final got = (g[m] ?? const <JMap>[]).map((r) => r['id']).toList();
        final want = refInMonth(rows, m).map((r) => r['id']).toList();
        expect(got, want, reason: 'الشهر $m — الدلوُ يجب أن يساوي المرجع');
      }
      // وتوثيقُ الحدِّ صراحةً: مفتاحٌ أقصرُ من سبعةٍ ليس شهراً.
      expect(g['2026-8'], isNull);
      expect(g['2026-'], isNull);
      // والصفُّ الشاذُّ بسبعةِ محارف **داخلٌ** في شهره — وهو الفخُّ الذي
      // كان سيُسقطه نطاقُ SQL (`'2026-08' < '2026-08-01'`).
      expect(g['2026-08']!.map((r) => r['id']), containsAll(['a', 'b', 'e']));
      // وصفٌّ بلا تاريخٍ صالحٍ لا ينتمي لأيِّ شهرٍ في الحالتين.
      final all = g.values.expand((v) => v).map((r) => r['id']).toSet();
      expect(all.contains('h'), isFalse);
      expect(all.contains('i'), isFalse);
    });

    test('الترتيبُ داخل الدلو هو ترتيبُ القائمة الأصلية', () {
      final rows = <JMap>[
        for (var i = 0; i < 20; i++)
          {'id': 'r$i', 'date': '2026-08-${(i % 28 + 1).toString().padLeft(2, '0')}'},
      ];
      expect(groupByMonth(rows)['2026-08']!.map((r) => r['id']).toList(),
          refInMonth(rows, '2026-08').map((r) => r['id']).toList());
    });

    test('قائمةٌ فارغة ⇒ خريطةٌ فارغة', () {
      expect(groupByMonth(const <JMap>[]), isEmpty);
    });
  });

  group('م227/٢ — على بيانات م222: نفسُ النتيجة لكلِّ شهرٍ ولكلِّ حقل', () {
    late List<JMap> records;
    late List<JMap> prosthetics;
    late List<JMap> debts;

    setUpAll(() {
      final gen = M222Generator(total: 20000).build();
      List<JMap> flat(String e) => [
            for (final row in gen.rows[e]!)
              {
                ...row,
                ...(jsonDecode('${row['data']}') as Map<String, Object?>),
              }
          ];
      records = flat('records');
      prosthetics = flat('prosthetics');
      debts = flat('debts');
    });

    test('الدلاءُ تساوي المرجعَ لكلِّ شهرٍ موجود', () {
      final months = monthsOf(records, prosthetics);
      expect(months.length, greaterThanOrEqualTo(4));
      final rb = groupByMonth(records);
      final pb = groupByMonth(prosthetics);
      for (final m in months) {
        expect(m.length, 7, reason: '`monthsOf` تُنتج مفاتيحَ سبعةٍ دائماً');
        expect((rb[m] ?? const <JMap>[]).map((r) => r['id']).toList(),
            refInMonth(records, m).map((r) => r['id']).toList(),
            reason: 'سجلاتُ $m');
        expect((pb[m] ?? const <JMap>[]).map((r) => r['id']).toList(),
            refInMonth(prosthetics, m).map((r) => r['id']).toList(),
            reason: 'تركيباتُ $m');
      }
      // ولا صفَّ ضائع: مجموعُ الدلاءِ = كلُّ صفٍّ له تاريخٌ بسبعةِ محارفَ أو أكثر.
      final bucketed = rb.values.fold<int>(0, (s, v) => s + v.length);
      final eligible = records
          .where((r) => '${r['date'] ?? ''}'.length >= 7)
          .length;
      expect(bucketed, eligible, reason: 'لا صفَّ يسقط من التجميع');
    });

    test('`monthData` يعطي **نفسَ كلِّ حقلٍ** بالدلو أو بالقائمة الكاملة', () {
      final months = monthsOf(records, prosthetics);
      final rb = groupByMonth(records);
      final pb = groupByMonth(prosthetics);
      const empty = <JMap>[];
      var checked = 0;
      for (final m in months) {
        final full = monthData(m,
            records: records, prosthetics: prosthetics, debts: debts);
        final bucketed = monthData(m,
            records: rb[m] ?? empty,
            prosthetics: pb[m] ?? empty,
            debts: debts);
        // مقارنةٌ حقلاً بحقل — لا «كلاهما غيرُ فارغ».
        expect(bucketed.cash, full.cash, reason: '$m كاش');
        expect(bucketed.xfer, full.xfer, reason: '$m تحويل');
        expect(bucketed.total, full.total, reason: '$m إجمالي');
        expect(bucketed.prosTotal, full.prosTotal, reason: '$m تركيبات');
        expect(bucketed.prosDoc, full.prosDoc, reason: '\$m حصةُ الطبيب');
        expect(bucketed.inMem, full.inMem, reason: '\$m وجودُ بيانات');
        checked++;
      }
      expect(checked, months.length);
      // وبالإيجاب: الأرقامُ غيرُ صفريةٍ فعلاً وإلا كانت المقارنةُ بلا معنى.
      final any = monthData(months.first,
          records: rb[months.first] ?? empty,
          prosthetics: pb[months.first] ?? empty,
          debts: debts);
      expect(any.total, greaterThan(0));
    });
  });
}
