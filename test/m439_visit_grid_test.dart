/// م439 — Grid احترافي لمفاتيح «زيارة جديدة».
///
/// يحرس أن كل بطاقات التبديل تمر بمكوّن واحد ذي ارتفاع وحشوة وحدود موحدة،
/// والنص لا يُقصّ بنقاط عند تكبير الخط؛ وأن التحاليل تملأ الخلية الثانية
/// عند تفعيلها، وتتمدد المعلومات الطبية بعرض كامل عند إيقافها بدل فراغ.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('م439 — مفاتيح الورقة شبكة موحدة ولا نص مقصوص', () {
    final src =
        File('lib/features/records/add_record_screen.dart').readAsStringSync();
    final helperAt = src.indexOf('Widget _formToggleCard(');
    expect(helperAt, greaterThan(0));
    final helper = src.substring(helperAt, helperAt + 2800);

    // م441 — minHeight لا height ثابت: البطاقة تمتدّ مع جارتها في الصف
    // (بجانب القيمة الممدودة) ويبقى 46 أدنى.
    expect(helper.contains('BoxConstraints(minHeight: 46)'), isTrue,
        reason: '🔴 بطاقات التبديل يجب أن تملك حداً أدنى موحداً 46');
    expect(helper.contains('padding: const EdgeInsetsDirectional.only'), isTrue,
        reason: 'الحشوة يجب أن تكون Directional كي يبقى RTL صحيحاً');
    expect(helper.contains('textDirection: TextDirection.rtl'), isTrue,
        reason: '🔴 النص وSwitch يحتاجان RTL حقيقياً لا ترتيباً معكوساً يدوياً');
    expect(helper.contains('FittedBox('), isTrue,
        reason: '🔴 النص الطويل يجب أن ينكمش لا يُقصّ');
    expect(helper.contains('TextOverflow.ellipsis'), isFalse,
        reason: '🔴 لا ellipsis داخل بطاقة التبديل الموحدة');
    expect(helper.contains('_miniSwitch('), isTrue,
        reason: '🔴 كل البطاقات تستخدم Switch الموحد نفسه');

    // البطاقات الأربع تمر عبر المكوّن الواحد. وجودها بهذا الترتيب يحرس
    // صف الدين/الأسنان ثم صف الطبية/التحاليل عند تفعيلها.
    // م440 — «تسجيل كدين» انتقل بجانب القيمة (قرار المالك): فيسبقها في
    // المصدر، والأسنان أول خليةِ الشبكة بعدها، ثم الطبية فالتحاليل.
    final debt = src.indexOf("switchKey: const Key('rec-debt')");
    final teeth = src.indexOf("switchKey: const Key('rec-report-tgl')");
    final medical = src.indexOf("switchKey: const Key('rec-medical-tgl')");
    final analysis = src.indexOf("switchKey: const Key('rec-analysis-toggle')");
    expect(debt, greaterThan(0));
    expect(teeth, greaterThan(debt),
        reason: '🔴 م440 — الأسنان تلي «تسجيل كدين» (بجانب القيمة) في الشبكة');
    expect(medical, greaterThan(teeth));
    expect(analysis, greaterThan(medical));
    // والقيمة بجانب الدين: خلية الدين تسبق نهاية صف القيمة في المصدر.
    final amount = src.indexOf("key: const Key('rec-amount')");
    expect(amount, greaterThan(0));
    expect(debt, greaterThan(amount),
        reason: '🔴 م440 — «تسجيل كدين» يجب أن يجاور القيمة (بعدها في الصف)');
    // والمسافة بين القيمة وشبكة المفاتيح محروسة (بلاغ المالك: مافي هامش).
    final gridComment = src.indexOf('// ── م439 — شبكة التبديلات');
    // نقيس فقط ما بين نهاية قسم الدين وقسم التركيبات وبين تعليق الشبكة —
    // فالدفعة الأولى تحمل SizedBox خاصاً بها فلا يُحسب مسافةً للشبكة.
    final gapAnchor = src.lastIndexOf('],', gridComment);
    final gapBlock = src.substring(gapAnchor, gridComment);
    expect(gapBlock.contains('SizedBox(height: 10)'), isTrue,
        reason: '🔴 م440 — مسافة 10 بين القيمة وشبكة المفاتيح أُسقطت');

    expect(src.contains('if (widget.editEntry == null && triAnalysesEnabled(config))'),
        isTrue,
        reason: 'التحاليل تظهر فقط عند تفعيل الميزة كما كان');
    expect(src.contains("else\n                _formToggleCard(\n                  switchKey: const Key('rec-medical-tgl')"),
        isTrue,
        reason: '🔴 عند إيقاف التحاليل يجب أن تتمدد المعلومات الطبية بلا فراغ');

    // م441 — توازن الصفوف (لقطة المالك: كل مربع بحجم مختلف): dec يفرض
    // ارتفاعاً داخلياً موحداً 46 على النصوص والقوائم معاً (isDense كان
    // يجعل القوائم أقصر)، وlabeled يجعل الحقل يملأ عرض خليته، ولا stretch
    // داخل القائمة المتمرّرة (يكسرها بارتفاع لانهائي — شاهد م341).
    // نقيس داخل كتلة dec نفسها لا في الملف كله — فالنص قد يوجد في
    // labeled أو غيره فيمرّ الحارس زوراً (وقع فعلاً: الكسر مرّ).
    final decStart = src.indexOf('InputDecoration dec(String hint)');
    expect(decStart, greaterThan(0));
    final decBlock = src.substring(decStart, decStart + 700);
    expect(decBlock.contains('constraints: const BoxConstraints(minHeight: 46),'),
        isTrue,
        reason: '🔴 م441 — dec بلا ارتفاع موحّد: القوائم تقصر عن النصوص');
    expect(
        src.contains(
            'const BoxConstraints(\n              minHeight: 46, minWidth: double.infinity)'),
        isTrue,
        reason: '🔴 م441 — الحقل يجب أن يملأ عرض خليته (minWidth infinity)');
    expect(
        RegExp(r'Row\(\s*\n\s*//[^\n]*\n\s*crossAxisAlignment: CrossAxisAlignment\.stretch,')
            .hasMatch(src),
        isFalse,
        reason: '🔴 م441 — stretch داخل قائمة متمرّرة يكسرها (درس م341)');
  });
}
