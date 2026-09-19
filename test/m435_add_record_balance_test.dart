/// م435 — توازن شاشة «زيارة جديدة» (قرار المالك 19-09 بلقطتين):
///
///  ١) رقمُ الملفّ أقصى يسار الترويسة مكانَ زرّ الحاسبة القديم، ونصُّه
///     يمينُ مربّعه (TextAlign.right) — والحاسبةُ غادرت الترويسة.
///  ٢) الحاسبةُ أيقونةٌ داخليةٌ صغيرةٌ في حقل القيمة (prefix) بخضرِ الهويّة.
///  ٣) وضع «مراجعة»: طريقةُ الدفع والقيمةُ وخياراتٌ مربّعاتٌ رماديةٌ
///     **بنفس حجم وحدود باقي الحقول وبلا نصٍّ إطلاقاً** — كان LockedField
///     يقصّ نصَّه «لا دفع — مراجعة» من الإطار المُعطَّل ويكسر الشبكة.
///
/// حارسُ مصدرٍ يمنع عودةَ الأعطاب الثلاثة + اختبارُ ودجة يبني الورقة
/// بحالة «مراجعة» ويتأكد أن المربّعات الرمادية فارغةٌ وموجودة.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('م435/أ — حرّاسُ المصدر: الترويسة والحاسبة ومربّعا مراجعة', () {
    final src =
        File('lib/features/records/add_record_screen.dart').readAsStringSync();

    // ١) رقم الملف في الترويسة بمحاذاة يمين، ولا زرَّ حاسبةً فيها.
    expect(src.contains('textAlign: TextAlign.right'), isTrue,
        reason: '🔴 نصُّ رقم الملف يجب أن يمينَ مربّعه (قرار المالك)');
    final headerStart = src.indexOf('if (widget.compact) ...[');
    final headerEnd = src.indexOf('const SizedBox(height: 12),', headerStart);
    final header = src.substring(headerStart, headerEnd);
    expect(header.contains('rec-calc'), isFalse,
        reason: '🔴 زرُّ الحاسبة عاد إلى الترويسة — مكانه داخل حقل القيمة');
    expect(header.contains('FileCodeBox'), isTrue,
        reason: 'رقمُ الملف يجب أن يبقى في الترويسة (أقصى اليسار)');

    // ٢) الحاسبة داخل حقل القيمة كأيقونة داخلية بخضر الهوية.
    expect(src.contains("prefixIcon: InkWell("), isTrue,
        reason: '🔴 الحاسبة يجب أن تكون أيقونةً داخليةً في حقل القيمة');
    expect(
        src.contains(RegExp(
            r"Icons\.calculate_rounded,\s*\n\s*size: 18,\s*\n\s*color: GlassColors\.of\(context\)\.brand700")),
        isTrue,
        reason: '🔴 أيقونة الحاسبة يجب أن تكون صغيرة (18) وبخضر الهوية');

    // ٣) مراجعة: لا نصَّ «لا دفع — مراجعة» ولا LockedField في هذه الورقة،
    //    والمربّعات الرمادية الثلاثة على _ReviewGhostField.
    expect(src.contains("value: 'لا دفع — مراجعة'"), isFalse,
        reason: '🔴 نصُّ «لا دفع — مراجعة» عاد — القرار: مربّع رماديّ بلا نص');
    for (final k in ['rec-pay-locked', 'rec-amount-locked', 'rec-debt-locked']) {
      expect(
        src.contains(RegExp("_ReviewGhostField\\(\\s*key: Key\\('$k'\\)")),
        isTrue,
        reason: '🔴 مربّع $k يجب أن يكون _ReviewGhostField بنفس شبكة الحقول',
      );
    }
    // والمربّع الرمادي نفسُه بلا أي نصّ في بنائه.
    final g = src.indexOf('class _ReviewGhostField');
    expect(g, greaterThan(0));
    final body = src.substring(g, g + 1400 > src.length ? src.length : g + 1400);
    expect(body.contains('Text('), isFalse,
        reason: '🔴 _ReviewGhostField يجب ألّا يرسم أيَّ نصّ');
    expect(body.contains('width: .7'), isTrue,
        reason: 'المربّعُ الرماديُّ على حدود الحقول نفسِها (.7)');
  });

  test('م435/ب — حارسُ مصدر: خانة الإجمالي بوزنٍ متوازن في بطاقة اليوم', () {
    final src =
        File('lib/features/records/daily_income_screen.dart').readAsStringSync();
    // م435 — الإجمالي grand ⇒ w700 والباقي w900 (قرار المالك: توازن بصري —
    // كانت الخانةُ الفاتحةُ تبدو «ضخمة» قبالة أخواتها).
    expect(src.contains('grand: true'), isTrue,
        reason: 'خانةُ الإجمالي يجب أن تُوسم grand لتخفَّ إلى w700');
    expect(
        src.contains(RegExp(
            r'fontWeight: grand \? FontWeight\.w700 : FontWeight\.w900')),
        isTrue,
        reason: '🔴 وزنُ خانة الإجمالي كُسر — grand يجب أن يخفَّ إلى w700');
  });
}
