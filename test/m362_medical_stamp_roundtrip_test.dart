/// م362 — 🔴 **ختمُ تاريخِ الإنشاء لا يُمحى بضغطةِ «حفظ معلومات المريض»**
///
/// وُجد أثناء تنفيذ طلبِ المالك (2026-09-05): «أصلح اختبار m9_home وتحقّق من
/// قرّاء حقل التشخيص مع لاحقة التاريخ».
///
/// ## الجذرُ المقيس
/// حوارُ تقرير السنّ يجرّد التشخيصَ والملاحظاتِ عند الفتح — وهو **صواب**،
/// فالتقريرُ يُطبع للمريض ولا يجوز أن تظهر فيه `⟨2026-09-03⟩` (يحرسه م344/ج).
/// لكنّ زرَّ «حفظ معلومات المريض» في الحوار نفسِه كان يكتب ذلك **النصَّ
/// المجرَّدَ** فوق `config.patientMedical` ⇒ **تُمحى تواريخُ إنشاء كلِّ أسطر
/// التشخيص والملاحظات** لذلك المريض بضغطةٍ واحدة، وهي الميزةُ التي طلبها
/// المالكُ في م344 («لو أردنا الرجوع إليها مستقبلاً بسرعة»).
/// ولم يحرسها اختبارُ م344: حرَس الطباعةَ (تجريداً) والحوارَ الطبيَّ (ختماً)،
/// ولم يحرس **رحلةَ العودة** بينهما.
///
/// ## ما يحرسه هذا الملف
/// §أ [restampMedLines]: السطرُ الموجودُ يستعيد ختمَه الأصليَّ حرفياً · الجديدُ
///    والمعدَّلُ نصُّه يُختمان اليومَ · المحذوفُ لا يعود · القديمُ بلا ختمٍ يبقى
///    بلا ختم (لا هجرةَ بيانات) · الترتيبُ ترتيبُ المحرِّر · والتكرارُ منصف.
/// §ب 🔴 الشاهدُ السالب: الكتابةُ الخامّةُ (السلوكُ القديم) تمحو التواريخ.
/// §ج حارسُ مصدر: زرُّ الحفظ في حوار تقرير السنّ يمرُّ على المُعيد لا على
///    النصِّ المجرَّد.
library;

import 'dart:io';

import 'package:dental_clinic_flutter/features/records/medical_lines.dart';
import 'package:flutter_test/flutter_test.dart';

String _live(String path) => File(path)
    .readAsLinesSync()
    .where((l) => !l.trimLeft().startsWith('//'))
    .join('\n');

void main() {
  group('م362/أ — إعادةُ الختم بعد رحلةِ التجريد', () {
    test('🔴 السطرُ الموجودُ يستعيد تاريخَ إنشائه لا تاريخَ اليوم', () {
      final source = '${stampMedLine('التهابُ لثة', date: '2026-01-05')}\n'
          '${stampMedLine('تسوّسٌ عميق', date: '2026-03-11')}';
      // ما يعود من الحوار: مجرَّدٌ تماماً (هكذا يعرضه ويحفظه اليوم).
      const plain = 'التهابُ لثة\nتسوّسٌ عميق';
      final out = restampMedLines(plain, source, date: '2026-09-05');
      expect(out, source, reason: '🔴 التواريخُ الأصليةُ لم تُستعد حرفياً');
      expect(medLineDate(out.split('\n').first), '2026-01-05');
      expect(medLineDate(out.split('\n').last), '2026-03-11');
    });

    test('الجديدُ يُختم اليومَ، والمحذوفُ لا يعود، والترتيبُ ترتيبُ المحرِّر',
        () {
      final source = '${stampMedLine('أ', date: '2026-01-01')}\n'
          '${stampMedLine('ب', date: '2026-02-02')}';
      final out = restampMedLines('ب\nج', source, date: '2026-09-05');
      final lines = out.split('\n');
      expect(lines.length, 2, reason: 'المحذوفُ «أ» لا يعود');
      expect(medLineText(lines[0]), 'ب');
      expect(medLineDate(lines[0]), '2026-02-02', reason: 'ختمُه الأصلي');
      expect(medLineText(lines[1]), 'ج');
      expect(medLineDate(lines[1]), '2026-09-05', reason: 'جديدٌ ⇒ اليوم');
    });

    test('🔴 تعديلُ نصِّ سطرٍ ⇒ سطرٌ جديدٌ بختمِ اليوم (لا تزويرَ تاريخٍ قديم)',
        () {
      final source = stampMedLine('التهابُ لثة', date: '2026-01-05');
      final out =
          restampMedLines('التهابُ لثةٍ مزمن', source, date: '2026-09-05');
      expect(medLineText(out), 'التهابُ لثةٍ مزمن');
      expect(medLineDate(out), '2026-09-05');
    });

    test('القديمُ بلا ختمٍ يبقى بلا ختم — لا هجرةَ بيانات (م344)', () {
      final out = restampMedLines('سطرٌ قديم', 'سطرٌ قديم', date: '2026-09-05');
      expect(out, 'سطرٌ قديم');
      expect(medLineDate(out), isEmpty);
    });

    test('الفراغُ والأسطرُ الفارغةُ لا تُنتج شيئاً', () {
      expect(restampMedLines('', 'أيُّ شيء'), '');
      expect(restampMedLines(null, null), '');
      expect(restampMedLines('  \n \n ', 'أ'), '');
    });

    test('نصٌّ مكرَّرٌ يستهلك ختماً لكلِّ سطرٍ لا يُعيد الأوّلَ مرّتين', () {
      final source = '${stampMedLine('ألم', date: '2026-01-01')}\n'
          '${stampMedLine('ألم', date: '2026-05-05')}';
      final out = restampMedLines('ألم\nألم\nألم', source, date: '2026-09-05');
      final dates = [for (final l in out.split('\n')) medLineDate(l)];
      expect(dates, ['2026-01-01', '2026-05-05', '2026-09-05']);
    });

    test('ولا مصدرَ إطلاقاً ⇒ كلُّ الأسطر تُختم اليوم', () {
      final out = restampMedLines('أ\nب', null, date: '2026-09-05');
      expect([for (final l in out.split('\n')) medLineDate(l)],
          ['2026-09-05', '2026-09-05']);
    });
  });

  group('م362/ب — 🔴 الشاهدُ السالب', () {
    test('🔴 الكتابةُ الخامّة (السلوكُ القديم) تمحو تواريخَ الإنشاء', () {
      final source = '${stampMedLine('التهابُ لثة', date: '2026-01-05')}\n'
          '${stampMedLine('تسوّسٌ عميق', date: '2026-03-11')}';
      // ما كان يُكتب حرفياً: `jsOr(m['diagnosis'], '')` أي المجرَّد.
      final naive = medLinesPlain(source).join('\n');
      expect(naive.contains(kMedDateOpen), isFalse);
      expect(
        [for (final l in naive.split('\n')) medLineDate(l)],
        ['', ''],
        reason: '🔴 لو حمل المجرَّدُ تواريخَ فالعطبُ الموصوفُ غيرُ موجود '
            'والاختبارُ لا يحرس شيئاً',
      );
      // والمُعيدُ يفرق فعلاً.
      expect(restampMedLines(naive, source), source);
    });
  });

  group('م362/ج — حارسُ مصدر', () {
    test('🔴 زرُّ «حفظ معلومات المريض» يمرُّ على المُعيد لا على المجرَّد', () {
      final live = _live('lib/features/records/tooth_report_dialog.dart');
      expect(live, contains('restampMedLines('),
          reason: '🔴 عاد يكتب النصَّ المجرَّدَ فوق البطاقة الطبية');
      for (final f in ['diagnosis', 'notes']) {
        expect(
          live.contains("'$f': restampMedLines("),
          isTrue,
          reason: '🔴 الحقل $f يُكتب خامّاً ⇒ تُمحى تواريخُ إنشائه',
        );
      }
      // والتجريدُ عند الفتح يبقى (م344/ج): التقريرُ يُطبع للمريض.
      expect(live, contains('medLinesPlain('));
    });
  });
}
