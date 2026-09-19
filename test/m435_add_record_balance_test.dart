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
    // م436 — صوّب المالك م435: «داخل المربع بالوسط ويملأه بالكامل» — فلا
    // يجوز بقاءُ المحاذاة اليمنى التي فرضتها م435، ولا حذفُ الباراميتر
    // (FileCodeBox يقبله لمواضع أخرى). الافتراضي center محفوظ في تعريفه.
    expect(src.contains('textAlign: TextAlign.right'), isFalse,
        reason: '🔴 م436 — الرقم يتوسّط مربّعه ويملؤه (لا يمينَه)');
    final fc = File('lib/features/patients/file_code_field.dart')
        .readAsStringSync();
    expect(fc.contains('fontSize: 16, fontWeight: FontWeight.w800'), isTrue,
        reason: '🔴 م436 — الرقم يملأ مربّعه بخطٍّ أوضح (16/w800)');
    expect(src.contains("'تسجيل كدين'"), isTrue,
        reason: '🔴 م436 — مفتاح «تسجيل كدين» بدل «دين» (قرار المالك)');
    // نصُّ «دين» القصير القديم ممنوع في مربّع الخيارات (يبقى «دين» مقبولاً
    // في سياقات أخرى كقسم الدين نفسه) — نبحث النمط الدقيق: Text('دين').
    expect(RegExp(r"Text\(\s*'دين',").hasMatch(src), isFalse,
        reason: '🔴 م436 — نصّ «دين» القديم باقٍ في مربّع الخيارات');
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

    // م437 — بنية العمود الأيسر الموحّد: «تسجيل كدين» فوق «المعلومات
    // الطبية» مباشرةً في عمودٍ واحد، و«تحديد الأسنان» في العمود الأيمن.
    final debtIdx = src.indexOf("key: const Key('rec-debt')");
    final medIdx = src.indexOf("key: const Key('rec-medical-tgl')");
    final repIdx = src.indexOf("key: const Key('rec-report-tgl')");
    expect(debtIdx, greaterThan(0));
    expect(medIdx, greaterThan(debtIdx),
        reason: '🔴 م437 — «المعلومات الطبية» يجب أن تلي «تسجيل كدين» في العمود الأيسر');
    expect(repIdx, greaterThan(medIdx),
        reason: '🔴 م437 — «تحديد الأسنان» في العمود الأيمن بعد عمود اليسار');
    // والعمود الأيسر عمودٌ (Column) لا صفّ بجانب القيمة — فلا يتسع بعرضها.
    final amountIdx = src.indexOf("key: const Key('rec-amount')");
    expect(amountIdx, lessThan(debtIdx),
        reason: 'القيمة قبل عمود المفاتيح (الصف 4 ثم شبكة المفاتيح)');
    // و«تسجيل كدين» و«المعلومات الطبية» داخل Column واحد (نفس العمود).
    final between = src.substring(debtIdx, medIdx);
    expect(between.contains('SizedBox(height: 10)'), isTrue,
        reason: '🔴 م437 — بين المفتاحين مسافةُ شبكةٍ واحدة (10)');
    expect(between.contains('Expanded('), isFalse,
        reason: '🔴 م437 — المفتاحان في عمودٍ واحد لا صفَّين متجاورين');

    // م437 — التاريخ: «اليوم» يمين النص (prefixIcon) والدبوس أقصى اليسار
    // (suffixIcon) وحده — ولا يتجاوران في جهةٍ واحدة بعد الآن.
    // rec-date يظهر في الهاتف والمكتب — وكتلة الهاتف تبدأ بـ labeled(
    // 'التاريخ' قبل المفتاح. نرسي عليها فنلتقط prefixIcon داخلها.
    final labeledIdx = src.indexOf("labeled(\n                      'التاريخ',");
    expect(labeledIdx, greaterThan(0), reason: 'كتلة التاريخ غير موجودة');
    final dateStart = src.indexOf("key: const Key('rec-date')", labeledIdx);
    expect(dateStart, greaterThan(labeledIdx));
    final dateBlock = src.substring(labeledIdx, dateStart + 3000);
    final todayPos = dateBlock.indexOf("key: const Key('rec-today')");
    final pinPos = dateBlock.indexOf('_pinBtn(date: true)');
    expect(todayPos, greaterThan(0));
    expect(pinPos, greaterThan(0));
    expect(dateBlock.contains('prefixIcon: IconButton('), isTrue,
        reason: '🔴 م437 — «اليوم» يجب أن يكون prefixIcon (يمين النص)');
    expect(dateBlock.contains('suffixIcon: _pinBtn(date: true)'), isTrue,
        reason: '🔴 م437 — الدبوس suffixIcon وحده (أقصى اليسار)');
    expect(todayPos, lessThan(pinPos),
        reason: '🔴 م437 — «اليوم» (يمين) قبل الدبوس (يسار) في الكود');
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
