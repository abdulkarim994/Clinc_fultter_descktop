/// م344 — 🔴 **تاريخُ الإنشاء بجوار سطر التشخيص والملاحظة الطبية**
///
/// ## طلبُ المالك (2026-09-03)
///
/// «الملاحظات الطبية والتشخيص لازم يكتب جنبها تاريخ الإنشاء عند حفظه لو
/// أردنا الرجوع إليها مستقبلاً بسرعة».
///
/// ## القياسُ قبل التغيير
///
/// `_commitAdd` في `medical_info_dialog.dart` يضيف النصَّ **عارياً**
/// (`lines.add(v)`) ويُخزَّن `diagnosis`/`notes` نصّاً بأسطر. لا تاريخَ في
/// أيِّ موضع. ويقرأ النصَّ أربعةُ مستهلكين كما هو: الحوارُ · `reports.dart`
/// (موضعان) · `tooth_report_dialog.dart` (ينسخه إلى التقرير) · `home_logic`.
///
/// ## ما يحرسه هذا الملف
///
/// §أ الصيغةُ: ختمٌ داخلَ السطر، والقديمُ بلا ختمٍ يبقى كما هو (لا هجرة).
/// §ب الحوارُ يختم عند الإضافة ويعرض التاريخَ شارةً، ويحفظ السطرَ مختوماً.
/// §ج 🔴 المستهلكون لا يطبعون القوسَين: التقاريرُ وتقريرُ السنّ يمرّان على
///    المُجرِّد — وإلّا ظهر «⟨2026-09-03⟩» في ورقةٍ تُطبع للمريض.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/records/medical_info_dialog.dart';
import 'package:dental_clinic_flutter/features/records/medical_lines.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

String _live(String p) => File(p).readAsLinesSync().where((l) {
  final t = l.trimLeft();
  return !t.startsWith('//') && !t.startsWith('///');
}).join('\n');

String _today() {
  final d = DateTime.now();
  return '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}

void main() {
  group('م344/أ — الصيغة', () {
    test('🔴 الختمُ يُلحق التاريخَ ويُستخرج ويُجرَّد', () {
      final s = stampMedLine('التهابُ لثةٍ مزمن', date: '2026-09-03');
      expect(medLineDate(s), '2026-09-03');
      expect(medLineText(s), 'التهابُ لثةٍ مزمن');
      expect(s.contains('2026-09-03'), isTrue);
    });

    test('🔴 السطرُ القديمُ بلا ختمٍ يبقى كما هو — لا هجرةَ بيانات', () {
      expect(medLineText('تسوّسٌ في الضرس السادس'), 'تسوّسٌ في الضرس السادس');
      expect(medLineDate('تسوّسٌ في الضرس السادس'), '');
    });

    test('ولا يُختم فارغٌ ولا يُكرَّر ختمٌ موجود', () {
      expect(stampMedLine('   '), '');
      final once = stampMedLine('ألم', date: '2026-01-01');
      final twice = stampMedLine(once, date: '2026-09-03');
      expect(medLineDate(twice), '2026-01-01',
          reason: '🔴 إعادةُ الختم تُزوّر تاريخَ الإنشاء');
      expect(medLineText(twice), 'ألم');
    });

    test('والافتراضيُّ تاريخُ اليوم', () {
      expect(medLineDate(stampMedLine('x')), _today());
    });

    test('🔴 medLinesPlain تُجرّد كلَّ الأسطر للطباعة', () {
      final multi = '${stampMedLine('أ', date: '2026-01-01')}\n'
          'ب\n'
          '${stampMedLine('ج', date: '2026-02-02')}';
      expect(medLinesPlain(multi), ['أ', 'ب', 'ج']);
      expect(medLinesPlain(null), isEmpty);
      expect(medLinesPlain(''), isEmpty);
    });
  });

  group('م344/ب — الحوارُ يختم ويعرض ويحفظ', () {
    testWidgets('🔴 إضافةُ تشخيصٍ تحفظه مختوماً بتاريخ اليوم وتعرض التاريخ',
        (t) async {
      Map<String, Object?>? saved;
      await t.pumpWidget(MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                key: const Key('open'),
                onPressed: () async {
                  saved = await showMedicalInfoDialog(ctx,
                      patientName: 'مريض تجريبي');
                },
                child: const Text('افتح'),
              ),
            ),
          ),
        ),
      ));
      await t.tap(find.byKey(const Key('open')));
      await t.pumpAndSettle();

      await t.enterText(
          find.byKey(const Key('med-dx-add')), 'التهابُ لثةٍ مزمن');
      await t.tap(find.byKey(const Key('med-dx-add-btn')));
      await t.pumpAndSettle();

      // الشارةُ ظاهرةٌ بجوار السطر.
      expect(find.text(_today()), findsWidgets,
          reason: '🔴 لا تاريخَ بجوار السطر المُضاف');

      await t.tap(find.byKey(const Key('med-save')));
      await t.pumpAndSettle();
      expect(saved, isNotNull);
      final diag = '${saved!['diagnosis']}';
      expect(medLineDate(diag), _today(),
          reason: '🔴 السطرُ حُفظ عارياً بلا تاريخ إنشاء');
      expect(medLineText(diag), 'التهابُ لثةٍ مزمن');
    });

    testWidgets('وسطرٌ قديمٌ بلا تاريخٍ يُعرض كما هو ويبقى كما هو بعد الحفظ',
        (t) async {
      Map<String, Object?>? saved;
      await t.pumpWidget(MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Builder(
            builder: (ctx) => Center(
              child: ElevatedButton(
                key: const Key('open'),
                onPressed: () async {
                  saved = await showMedicalInfoDialog(ctx,
                      patientName: 'مريض',
                      initial: const {
                        'diagnosis': 'تسوّسٌ قديم',
                        'notes': 'ملاحظةٌ قديمة',
                      });
                },
                child: const Text('افتح'),
              ),
            ),
          ),
        ),
      ));
      await t.tap(find.byKey(const Key('open')));
      await t.pumpAndSettle();
      // الحوارُ يفتح في وضع العرض حين توجد بيانات — ننتقل للتحرير.
      final edit = find.byKey(const Key('med-edit'));
      if (edit.evaluate().isNotEmpty) {
        await t.tap(edit.first);
        await t.pumpAndSettle();
      }
      expect(find.text('تسوّسٌ قديم'), findsWidgets);
      await t.tap(find.byKey(const Key('med-save')));
      await t.pumpAndSettle();
      expect('${saved!['diagnosis']}', 'تسوّسٌ قديم',
          reason: '🔴 الحفظُ زوّر سطراً قديماً بختمٍ جديد');
      expect('${saved!['notes']}', 'ملاحظةٌ قديمة');
    });
  });

  group('م344/ج — 🔴 المستهلكون يُجرّدون قبل الطباعة', () {
    test('🔴 reports.dart وtooth_report_dialog.dart يمرّان على المُجرِّد', () {
      for (final f in const [
        'lib/features/print/reports.dart',
        'lib/features/records/tooth_report_dialog.dart',
      ]) {
        final live = _live(f);
        expect(
          live.contains('medLinesPlain') || live.contains('medLineText'),
          isTrue,
          reason:
              '🔴 $f يقرأ diagnosis/notes خاماً ⇒ يطبع «⟨2026-09-03⟩» '
              'في ورقةٍ تُسلَّم للمريض',
        );
      }
    });

    test('فحصٌ مضادّ: الفاصلُ لا يظهر في نصٍّ طبّيٍّ عاديّ', () {
      // لو كان الفاصلُ حرفاً شائعاً لالتُقط نصُّ المريض تاريخاً كاذباً.
      expect(kMedDateOpen, isNot(anyOf('(', '[', '{', '-', '/', ':')));
      expect(medLineDate('ألمٌ منذ 2026-09-03'), '',
          reason: 'تاريخٌ في وسط النصِّ ليس ختماً');
    });
  });
}
