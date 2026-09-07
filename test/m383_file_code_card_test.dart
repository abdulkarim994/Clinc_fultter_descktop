/// م383 — بطاقةُ الملفّ: تُفتح فعلاً وفيها **ثلاثةُ مسالكَ ظاهرة**.
///
/// ولماذا اختبارُ واجهةٍ لا حارسُ مصدر: حارسُ المصدر يمرّ على كودٍ لا يُبنى
/// إطلاقاً. وهذا يبني الشاشةَ حقيقةً ويقرأ ما يراه المستخدم.
///
/// والشاشةُ **مشتركةٌ بين المنصّتين**: المكتبُ يضمّن `PatientProfileScreen`
/// نفسَها، فما يُفتح من ترويسته هو هذه البطاقةُ حرفياً.
library;

import 'package:dental_clinic_flutter/features/patients/file_code_card_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> open(WidgetTester t, String code) async {
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () => showFileCodeCard(ctx, code),
              child: const Text('افتح'),
            ),
          ),
        ),
      ),
    ));
    await t.tap(find.text('افتح'));
    await t.pumpAndSettle();
  }

  testWidgets('البطاقةُ تُفتح وتُظهر الرقم', (t) async {
    await open(t, '102AB');
    expect(find.text('بطاقة ملف 102AB'), findsOneWidget);
  });

  testWidgets('🔴 المسالكُ الثلاثةُ ظاهرةٌ كلُّها', (t) async {
    await open(t, '102AB');
    for (final k in ['fc-save', 'fc-share', 'fc-print']) {
      expect(find.byKey(Key(k)), findsOneWidget, reason: k);
    }
  });

  testWidgets('كلُّ مسلكٍ يشرح لماذا يُستعمَل — لا أزرارٌ صامتة', (t) async {
    await open(t, '102AB');
    expect(find.text('ثم اطبعها من تطبيق الطابعة'), findsOneWidget);
    expect(find.text('أرسلها إلى تطبيق الطابعة مباشرة'), findsOneWidget);
    expect(find.text('لطابعة مسجَّلة في الجهاز'), findsOneWidget);
  });

  testWidgets('🔴 المعاينةُ حاضرة — المستخدمُ يرى ما سيُطبع', (t) async {
    await open(t, '102AB');
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('يُذكَر صريحاً أنّ البطاقةَ بلا اسمٍ ولا هاتف', (t) async {
    await open(t, '102AB');
    expect(find.text('الرمز والرقم فقط — بلا اسم ولا هاتف'), findsOneWidget);
  });

  testWidgets('🔴 رقمٌ فاسدٌ لا يفتح بطاقةً فارغة — يُخبر ويعطي مخرجاً',
      (t) async {
    await open(t, 'هراء');
    expect(find.textContaining('بطاقة ملف'), findsNothing);
    expect(find.textContaining('غير صالح'), findsOneWidget);
    expect(find.textContaining('أعد منحه'), findsOneWidget,
        reason: 'الرسالةُ يجب أن تقول ما العمل');
  });

  testWidgets('المسالكُ تعمل بأرقامٍ مختلفة', (t) async {
    await open(t, '347KM');
    expect(find.text('بطاقة ملف 347KM'), findsOneWidget);
  });
}
