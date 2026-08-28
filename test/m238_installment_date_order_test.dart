/// اختبارات م238 — ترقيمُ «دفعة N» يتبع **تاريخَ الدفعة** لا زمنَ الإدخال.
///
/// البلاغ (المالك 2026-08-28): «دفعات الدين… تاريخُ الدفعات غيرُ منطقيّ،
/// مثلاً الدفعة 2 أقدمُ من الدفعة 1؟».
///
/// الجذر: كان `createdAt` — زمنُ **الإدخال** — هو المفتاحَ الأولَ للفرز،
/// فيتبع الترقيمُ ترتيبَ الطباعة لا التواريخَ المعروضة. وكلُّ من أرَّخ
/// دفعةً بتاريخٍ سابقٍ بعد إدخالِ لاحقةٍ رأى ترقيماً يناقض قائمتَه.
///
/// ما تحرسه هذه الاختبارات:
///   • تواريخُ مبعثرةٌ مع `createdAt` رتيبٍ صعوداً ⇒ الترقيمُ بالتواريخ.
///   • دفعتان في اليوم نفسِه ⇒ زمنُ الإدخال يفصل بينهما (ثباتُ م29).
///   • تعادلٌ تامّ ⇒ المعرّف يفصل — حتميةٌ على كلِّ الأجهزة.
///   • قسطٌ بلا تاريخ ⇒ يرتدُّ لمفتاح الإدخال ولا يتقدّم بمفتاحٍ صفريّ.
///   • **الثباتُ الماليّ**: `seq` عرضيٌّ محضٌ — المبالغُ والمجموعُ والمتبقي
///     لا يتغيّر منها قرشٌ مهما تغيّر الترقيم.
library;

import 'package:dental_clinic_flutter/core/utils/js_compat.dart'
    show jsNumOr0;
import 'package:dental_clinic_flutter/features/finance/treasury_logic.dart'
    show activeInstallments, installmentsForDisplay, numberedInstallments;
import 'package:flutter_test/flutter_test.dart';

typedef JMap = Map<String, Object?>;

void main() {
  /// قسطٌ بتاريخِ دفعةٍ و«زمنِ إدخالٍ» مستقلَّين — وهي الحالةُ التي كشفت
  /// العلّة: الإدخالُ رتيبٌ صعوداً والتواريخُ مبعثرة.
  JMap inst({
    required String id,
    required String date,
    required int createdAt,
    num amount = 100,
  }) => {
        'id': id,
        'date': date,
        'createdAt': createdAt,
        'amount': amount,
        'payment': 'كاش',
      };

  JMap debtOf(List<JMap> insts) => {
        'id': 'd1',
        'name': 'خديجة',
        'installments': insts,
      };

  List<String> seqOrder(JMap debt) => [
        for (final x in numberedInstallments(debt, const []))
          '${x['id']}:${jsNumOr0(x['seq']).toInt()}',
      ];

  group('م238 — التاريخُ يقود الترقيم', () {
    test('تواريخُ مبعثرةٌ وإدخالٌ رتيبٌ ⇒ الترقيمُ بالتواريخ لا بالإدخال', () {
      // حالةُ المالك حرفياً: أُدخلت «ب» أولاً وتاريخُها لاحقٌ لتاريخ «ج».
      final debt = debtOf([
        inst(id: 'ج', date: '2026-06-29', createdAt: 3000),
        inst(id: 'ب', date: '2026-07-08', createdAt: 1000),
        inst(id: 'أ', date: '2026-08-27', createdAt: 2000),
      ]);
      expect(
        seqOrder(debt),
        ['ج:1', 'ب:2', 'أ:3'],
        reason: 'الأقدمُ تاريخاً دفعةٌ 1 — كان الإدخالُ يقلبها فتصير ب:1',
      );
    });

    test('اليومُ نفسُه ⇒ زمنُ الإدخال يفصل (ثباتُ م29 محفوظ)', () {
      final debt = debtOf([
        inst(id: 'x', date: '2026-07-27', createdAt: 5000),
        inst(id: 'y', date: '2026-07-27', createdAt: 2000),
        inst(id: 'z', date: '2026-07-27', createdAt: 9000),
      ]);
      expect(seqOrder(debt), ['y:1', 'x:2', 'z:3']);
    });

    test('تعادلٌ تامٌّ ⇒ المعرّف يفصل — حتميةٌ على كلِّ الأجهزة', () {
      final debt = debtOf([
        inst(id: 'b', date: '2026-07-27', createdAt: 100),
        inst(id: 'a', date: '2026-07-27', createdAt: 100),
      ]);
      expect(seqOrder(debt), ['a:1', 'b:2']);
    });

    test('قسطٌ بلا تاريخ ⇒ يرتدُّ لمفتاح الإدخال ولا يتصدّر بصفر', () {
      final debt = debtOf([
        inst(id: 'قديم', date: '2026-06-01', createdAt: 1000),
        {
          'id': 'بلا-تاريخ',
          'createdAt': DateTime.parse('2026-08-01').millisecondsSinceEpoch,
          'amount': 100,
        },
      ]);
      expect(
        seqOrder(debt),
        ['قديم:1', 'بلا-تاريخ:2'],
        reason: 'مفتاحٌ صفريٌّ كان سيرفعه إلى دفعة 1 ظلماً',
      );
    });

    test('العرضُ يقلب الترتيبَ ويحفظ لكلِّ دفعةٍ رقمَها', () {
      final debt = debtOf([
        inst(id: 'ج', date: '2026-06-29', createdAt: 3000),
        inst(id: 'ب', date: '2026-07-08', createdAt: 1000),
        inst(id: 'أ', date: '2026-08-27', createdAt: 2000),
      ]);
      final shown = [
        for (final x in installmentsForDisplay(debt, const []))
          '${x['id']}:${jsNumOr0(x['seq']).toInt()}',
      ];
      expect(
        shown,
        ['أ:3', 'ب:2', 'ج:1'],
        reason: 'الأحدثُ أعلى القائمة ورقمُه الكرونولوجيُّ ملازمٌ له',
      );
    });

    test('الحذفُ لا يُبقي فجوةً — الترقيمُ على النشطة وحدَها (عقدٌ قائم)', () {
      final debt = debtOf([
        inst(id: 'ج', date: '2026-06-29', createdAt: 3000),
        {...inst(id: 'ب', date: '2026-07-08', createdAt: 1000), '_deleted': 1},
        inst(id: 'أ', date: '2026-08-27', createdAt: 2000),
      ]);
      expect(seqOrder(debt), ['ج:1', 'أ:2']);
    });
  });

  group('م238 — الثباتُ الماليّ: لا قرشَ يتغيّر', () {
    // نفسُ الأقساط بترتيبَي إدخالٍ مختلفَين تماماً — النيّةُ المرجعية
    // واحدة، فالأرقامُ يجب أن تتطابق **حقلاً بحقل**.
    final scattered = [
      inst(id: 'ج', date: '2026-06-29', createdAt: 3000, amount: 574.58),
      inst(id: 'ب', date: '2026-07-08', createdAt: 1000, amount: 455),
      inst(id: 'أ', date: '2026-08-27', createdAt: 2000, amount: 260),
    ];
    final entryOrdered = [
      inst(id: 'ب', date: '2026-07-08', createdAt: 1000, amount: 455),
      inst(id: 'أ', date: '2026-08-27', createdAt: 2000, amount: 260),
      inst(id: 'ج', date: '2026-06-29', createdAt: 3000, amount: 574.58),
    ];

    num sumOf(List<JMap> insts) => numberedInstallments(debtOf(insts), const [])
        .fold<num>(0, (a, e) => a + jsNumOr0(e['amount']));

    test('مجموعُ المدفوع لا يتأثر بالترتيب ولا بالترقيم', () {
      expect(sumOf(scattered), 1289.58);
      expect(sumOf(entryOrdered), 1289.58);
      expect(sumOf(scattered), sumOf(entryOrdered));
    });

    test('المتبقي لا يتأثر — إجمالي 2060 ناقص المدفوع', () {
      const total = 2060;
      expect(total - sumOf(scattered), closeTo(770.42, 0.001));
      expect(total - sumOf(entryOrdered), closeTo(770.42, 0.001));
    });

    test('مبلغُ كلِّ قسطٍ بعينه محفوظٌ — تطابقٌ حقلاً بحقل', () {
      final byId = {
        for (final x in numberedInstallments(debtOf(scattered), const []))
          '${x['id']}': x,
      };
      expect(jsNumOr0(byId['أ']!['amount']), 260);
      expect(jsNumOr0(byId['ب']!['amount']), 455);
      expect(jsNumOr0(byId['ج']!['amount']), 574.58);
      // الترقيمُ تغيّر، والمبالغُ لم تتغيّر — وهو بيتُ القصيد.
      expect(jsNumOr0(byId['ج']!['seq']).toInt(), 1);
      expect(jsNumOr0(byId['أ']!['seq']).toInt(), 3);
    });

    test('الترقيمُ لا يُضيف ولا يُسقط قسطاً واحداً', () {
      expect(
        numberedInstallments(debtOf(scattered), const []).length,
        activeInstallments(debtOf(scattered)).length,
      );
    });

    test('طرقُ الدفع محفوظةٌ لكلِّ قسطٍ بعد إعادة الترقيم', () {
      for (final x in numberedInstallments(debtOf(scattered), const [])) {
        expect('${x['payment']}', 'كاش');
      }
    });
  });
}
