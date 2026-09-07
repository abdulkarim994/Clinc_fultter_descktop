/// م383 — لاصقةُ رقمِ الملفّ: أمانةُ الرسم.
///
/// 🔴 **حدُّ ما يُثبَت هنا**: كلُّ وحدةٍ سوداءَ في مصفوفة QR رُسمت سوداءَ في
/// الصورة، والمنطقةُ الهادئةُ بيضاءُ كاملة، والتباينُ مطلق. وهذه هي العواملُ
/// التي تحدّد قابليّةَ القراءة عملياً.
///
/// ولا يُثبَت هنا **فكُّ الترميز بماسحٍ حقيقيّ** ولا **الطباعةُ على ورق** —
/// وكلاهما تحقّقٌ عند المالك بعتادِه.
library;

import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_label.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:qr/qr.dart';

void main() {
  const code = '102AB';

  group('م383 — حمولةُ الرمز', () {
    test('الحمولةُ هي رقمُ الملفِّ ببادئته لا شيءَ سواه', () {
      final qr = buildFileCodeQr(code);
      expect(qr.moduleCount, greaterThan(0));
      // دورةٌ مغلقة: ما نضعه في الرمز يُقرأ رقمَ ملفٍّ صحيحاً.
      expect(normalizeFileCode(fileCodeQrPayload(code)), code);
    });

    test('🔴 لا اسمَ ولا هاتفَ في الحمولة — البطاقةُ تُفقد', () {
      final payload = fileCodeQrPayload(code);
      expect(payload, '${kFileCodeQrPrefix}102AB');
      expect(payload.length, lessThan(24), reason: 'حمولةٌ قصيرةٌ ⇒ رمزٌ خفيف');
    });
  });

  group('م383 — رسمُ اللاصقة', () {
    test('رقمٌ فاسدٌ يرمي بدل أن يطبع لاصقةً خاطئة', () {
      expect(() => renderFileCodeLabel('هراء'), throwsArgumentError);
      expect(() => renderFileCodeLabel('102'), throwsArgumentError);
      expect(() => renderFileCodeLabel(''), throwsArgumentError);
    });

    test('يقبل المدخلَ غيرَ المطبَّع ويطبّعه', () {
      expect(() => renderFileCodeLabel(' 102-ab '), returnsNormally);
      expect(() => renderFileCodeLabel('DENT:102AB'), returnsNormally);
    });

    test('الناتجُ PNG صالحٌ بأبعادٍ متّسقة', () {
      final label = renderFileCodeLabel(code);
      final decoded = img.decodePng(label.png);
      expect(decoded, isNotNull);
      expect(decoded!.width, label.width);
      expect(decoded.height, label.height);
      // أعرضُ من الرمز وحدَه (منطقةٌ هادئة) وأطولُ منه (شريطُ الرقم).
      expect(label.width, greaterThan(label.qrPixels));
      expect(label.height, greaterThan(label.width));
    });

    test('🔴 كلُّ وحدةٍ سوداءَ رُسمت سوداء وكلُّ بيضاءَ بيضاء', () {
      final label = renderFileCodeLabel(code);
      final im = img.decodePng(label.png)!;
      final qr = buildFileCodeQr(code);
      final m = label.qrPixels ~/ label.moduleCount;

      var checked = 0;
      for (var r = 0; r < label.moduleCount; r++) {
        for (var c = 0; c < label.moduleCount; c++) {
          // نعاين مركزَ الوحدة لا حافّتَها.
          final px = im.getPixel(
            label.qrOrigin + c * m + m ~/ 2,
            label.qrOrigin + r * m + m ~/ 2,
          );
          final isBlack = px.r < 128;
          expect(isBlack, qr.isDark(r, c),
              reason: 'الوحدة ($r,$c) رُسمت بعكس المصفوفة');
          checked++;
        }
      }
      expect(checked, label.moduleCount * label.moduleCount);
    });

    test('🔴 المنطقةُ الهادئةُ بيضاءُ كاملةً — بدونها تفشل الماسحات', () {
      final label = renderFileCodeLabel(code);
      final im = img.decodePng(label.png)!;
      bool white(int x, int y) => im.getPixel(x, y).r > 200;

      for (var x = 0; x < label.width; x++) {
        for (var y = 0; y < label.qrOrigin; y++) {
          expect(white(x, y), isTrue, reason: 'الهامشُ العلويّ ($x,$y)');
        }
      }
      for (var y = 0; y < label.qrOrigin + label.qrPixels; y++) {
        for (var x = 0; x < label.qrOrigin; x++) {
          expect(white(x, y), isTrue, reason: 'الهامشُ الأيسر ($x,$y)');
          expect(white(label.width - 1 - x, y), isTrue,
              reason: 'الهامشُ الأيمن');
        }
      }
    });

    // 🔴 تصحيحُ ادّعاء: ادّعيتُ أوّلاً «تباينٌ مطلقٌ في الصورة كلِّها»
    //  فسقط الاختبار. والقياس: **صفرُ رماديٍّ داخل منطقة الرمز**، و698
    //  بكسلاً رمادياً **كلُّها في شريط النصّ** — من تنعيمِ حوافِّ الخطّ.
    //  ⇒ صُحّح الادّعاء: الماسحُ يقرأ **منطقةَ الرمز** وحدَها، فالتباينُ
    //  المطلقُ مطلوبٌ فيها. وتنعيمُ حروفِ الرقم يخدم **العينَ** ولا يضرّ.
    test('🔴 التباينُ مطلقٌ داخل منطقة الرمز — وهي ما يقرؤه الماسح', () {
      final label = renderFileCodeLabel(code);
      final im = img.decodePng(label.png)!;
      final qrEnd = label.qrOrigin + label.qrPixels;
      var grey = 0;
      for (var y = 0; y < qrEnd; y++) {
        for (var x = 0; x < im.width; x++) {
          final v = im.getPixel(x, y).r;
          if (v != 0 && v != 255) grey++;
        }
      }
      expect(grey, 0, reason: 'رماديٌّ داخل منطقة الرمز يربك الماسح');
    });

    test('🔴 شريطُ الرقم ليس فارغاً — الرقمُ مكتوبٌ فعلاً', () {
      final label = renderFileCodeLabel(code);
      final im = img.decodePng(label.png)!;
      var dark = 0;
      for (var y = label.qrOrigin + label.qrPixels; y < im.height; y++) {
        for (var x = 0; x < im.width; x++) {
          if (im.getPixel(x, y).r < 128) dark++;
        }
      }
      expect(dark, greaterThan(50),
          reason: 'شريطُ الرقم أبيضُ ⇒ لم يُكتب الرقمُ نصاً، '
              'فتضيع قيمةُ البطاقة حين يتعذّر المسح');
    });

    test('رمزان لرقمين مختلفين يختلفان فعلاً', () {
      final a = renderFileCodeLabel('102AB');
      final b = renderFileCodeLabel('103AB');
      expect(a.png, isNot(b.png));
    });

    test('الرسمُ ثابت: الرقمُ نفسُه يعطي البايتاتِ نفسَها', () {
      expect(renderFileCodeLabel(code).png, renderFileCodeLabel(code).png);
    });

    test('حجمُ الوحدة يكبّر الرمزَ خطّياً', () {
      final small = renderFileCodeLabel(code, modulePx: 4);
      final big = renderFileCodeLabel(code, modulePx: 8);
      expect(big.qrPixels, small.qrPixels * 2);
    });

    test('مستوى التصحيح M — موازنةٌ بين المتانة وسهولةِ المسح', () {
      final qr = buildFileCodeQr(code);
      final expected = QrImage(QrCode.fromData(
        data: fileCodeQrPayload(code),
        errorCorrectLevel: QrErrorCorrectLevel.M,
      ));
      expect(qr.moduleCount, expected.moduleCount);
    });
  });
}
