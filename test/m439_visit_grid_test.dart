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

    expect(helper.contains('height: 46'), isTrue,
        reason: '🔴 بطاقات التبديل يجب أن تملك ارتفاعاً موحداً 46');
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
    final debt = src.indexOf("switchKey: const Key('rec-debt')");
    final teeth = src.indexOf("switchKey: const Key('rec-report-tgl')");
    final medical = src.indexOf("switchKey: const Key('rec-medical-tgl')");
    final analysis = src.indexOf("switchKey: const Key('rec-analysis-toggle')");
    expect(debt, greaterThan(0));
    expect(teeth, greaterThan(debt));
    expect(medical, greaterThan(teeth));
    expect(analysis, greaterThan(medical));

    expect(src.contains('if (widget.editEntry == null && triAnalysesEnabled(config))'),
        isTrue,
        reason: 'التحاليل تظهر فقط عند تفعيل الميزة كما كان');
    expect(src.contains("else\n                _formToggleCard(\n                  switchKey: const Key('rec-medical-tgl')"),
        isTrue,
        reason: '🔴 عند إيقاف التحاليل يجب أن تتمدد المعلومات الطبية بلا فراغ');
  });
}
