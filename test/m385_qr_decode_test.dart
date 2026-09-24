/// ============================================================================
///  اختبارات م385 — فكُّ ترميزِ QR: **دورةٌ حقيقيّةٌ كاملةٌ بلا جهاز**
/// ============================================================================
///
///  مطلبُ المالك: «أكمل كاميرا الهاتف ... **المسحُ يفتح الملفَّ الصحيح**»،
///  و«ميّز بين الاختبارات الآلية وتجربة الأجهزة الفعلية».
///
///  ## 🔴 وهذا أقوى اختبارٍ ممكنٍ لهذا البند — وليس محاكاة
///
///  اللاصقةُ التي **يطبعها التطبيقُ فعلاً** (`renderFileCodeLabel` من م383)
///  تُمرَّر على فاكِّ الترميز الذي **يشحنه التطبيقُ فعلاً**
///  (`decodeFileCodeFromImageBytes`). فالحلقةُ مغلقةٌ من طرفَيها بكودِ
///  الإنتاج نفسِه: لو صار الرمزُ المطبوعُ غيرَ مقروءٍ يوماً — بتغيير مقاسٍ أو
///  مستوى تصحيحٍ أو بادئةِ حمولة — **سقط هذا الاختبار**.
///
///  وهذا ما يجعل «كاميرا الهاتف» بنداً مُختبَراً آلياً لا وعداً: الباقي على
///  الجهاز هو **التقاطُ الإطار وإذنُ الكاميرا** وحدَهما، وقد صُرِّح بذلك.
///
///  ⚠️ **وحدٌّ صادقٌ**: لقطةُ كاميرا حقيقيةٍ ليست PNG نظيفاً — فيها ضجيجٌ
///  وميلٌ وانعكاسُ ضوء. فنجاحُ هذه الاختبارات **لا يضمن** قراءةَ كلِّ لقطةٍ
///  في العيادة. ولذلك تُختبر أدناه أيضاً صورٌ **مشوَّهةٌ عمداً** (مصغَّرةٌ ·
///  مقلوبةُ التباين · مُحاطةٌ بخلفيةٍ داكنة) — وهي أقربُ ما يمكن بلا جهاز.
library;

import 'dart:typed_data';

import 'package:dental_clinic_flutter/core/file_code.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_label.dart';
import 'package:dental_clinic_flutter/features/patients/file_code_qr_decode.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:qr/qr.dart';

/// يلفُّ صورةً ببرواز خلفيةٍ داكنةٍ — يحاكي بطاقةً على طاولةٍ داكنة.
///
/// 🔴 وهذه ليست زخرفةَ اختبار: `GlobalHistogramBinarizer` يحسب حدَّ السوادِ
/// من الصورة **كلِّها**، فخلفيةٌ داكنةٌ واسعةٌ تُفسد الحدَّ فيذوب الرمز.
/// وهي الحالةُ التي من أجلها وُجدت محاولةُ **قصِّ القلب** في فاكِّ الترميز.
Uint8List _onDarkTable(Uint8List png, {int pad = 220}) {
  final src = img.decodePng(png)!;
  final canvas = img.Image(
    width: src.width + pad * 2,
    height: src.height + pad * 2,
    numChannels: 4,
  );
  img.fill(canvas, color: img.ColorRgba8(24, 24, 24, 255));
  img.compositeImage(canvas, src, dstX: pad, dstY: pad);
  return Uint8List.fromList(img.encodePng(canvas));
}

/// يصغّر صورةً — يحاكي كاميرا بعيدةً أو لقطةً منخفضةَ الدقّة.
Uint8List _shrunk(Uint8List png, int width) {
  final src = img.decodePng(png)!;
  return Uint8List.fromList(
      img.encodePng(img.copyResize(src, width: width)));
}

/// يبني لقطةً كبيرةً جداً — يحاكي هاتفاً حديثاً (لاختبار مسار التصغير).
Uint8List _upscaled(Uint8List png, int width) {
  final src = img.decodePng(png)!;
  return Uint8List.fromList(img.encodePng(img.copyResize(src,
      width: width, interpolation: img.Interpolation.nearest)));
}

void main() {
  // ══════════════════════════════════════════════════════════════════════
  group('م458 — فكّ إطار الكاميرا الحي دون JPEG', () {
    test('YUV luma يدعم bytesPerRow مع padding', () {
      final frame = img.decodeImage(renderFileCodeLabel('102AB').png)!;
      final rowStride = frame.width + 13;
      final yPlane = Uint8List((frame.height - 1) * rowStride + frame.width);
      for (var y = 0; y < frame.height; y++) {
        for (var x = 0; x < frame.width; x++) {
          final p = frame.getPixel(x, y);
          yPlane[y * rowStride + x] =
              ((p.r.toInt() * 299 + p.g.toInt() * 587 + p.b.toInt() * 114) ~/ 1000);
        }
      }
      final result = decodeFileCodeFromLuminancePlane(
        yPlane,
        width: frame.width,
        height: frame.height,
        bytesPerRow: rowStride,
      );
      expect(result.outcome, QrDecodeOutcome.ok);
      expect(result.code, '102AB');
    });

    test('BGRA camera plane يفكّ الرمز نفسه', () {
      final frame = img.decodeImage(renderFileCodeLabel('102AB').png)!;
      final rowStride = frame.width * 4 + 16;
      final bgra = Uint8List((frame.height - 1) * rowStride + frame.width * 4);
      for (var y = 0; y < frame.height; y++) {
        for (var x = 0; x < frame.width; x++) {
          final p = frame.getPixel(x, y);
          final i = y * rowStride + x * 4;
          bgra[i] = p.b.toInt();
          bgra[i + 1] = p.g.toInt();
          bgra[i + 2] = p.r.toInt();
          bgra[i + 3] = 255;
        }
      }
      final result = decodeFileCodeFromLuminancePlane(
        bgra,
        width: frame.width,
        height: frame.height,
        bytesPerRow: rowStride,
        bgra8888: true,
      );
      expect(result.outcome, QrDecodeOutcome.ok);
      expect(result.code, '102AB');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م385/أ — 🔴 الدورةُ الكاملة: ما يطبعه التطبيقُ يفكُّه ماسحُه', () {
    test('🔴 لاصقةٌ حقيقيةٌ تُفكُّ ويُستخرج رقمُها', () {
      final label = renderFileCodeLabel('102AB');

      final r = decodeFileCodeFromImageBytes(label.png);

      expect(r.outcome, QrDecodeOutcome.ok,
          reason: '🔴 اللاصقةُ التي يطبعها التطبيقُ غيرُ مقروءةٍ بماسحه');
      expect(r.code, '102AB');
    });

    test('عشرةُ أرقامٍ مختلفةٍ كلُّها تُفكُّ صحيحةً', () {
      // رقمٌ واحدٌ قد ينجح بالحظّ؛ والعشرةُ تختبر أطوالاً ولاحقاتٍ مختلفة.
      for (final code in const [
        '100AA', '105KL', '150MN', '199ZZ', '200BC',
        '1000AB', '2500RS', '9999XY', '100EE', '345TU',
      ]) {
        final r = decodeFileCodeFromImageBytes(renderFileCodeLabel(code).png);
        expect(r.outcome, QrDecodeOutcome.ok, reason: 'فشل الرقم $code');
        expect(r.code, code, reason: 'الرقم $code فُكَّ خطأً إلى ${r.code}');
      }
    });

    test('🔴 وبادئةُ الحمولة تُنزع — الرمزُ يحمل DENT: والنتيجةُ رقمٌ نظيف', () {
      // لو نُسي نزعُ البادئة لعاد `DENT:102AB` فلا يطابق عموداً في القاعدة.
      final payload = fileCodeQrPayload('102AB');
      expect(payload, startsWith(kFileCodeQrPrefix),
          reason: 'الحمولةُ لا تحمل البادئةَ ⇒ رمزُ العيادة لا يُميَّز');

      final r = decodeFileCodeFromImageBytes(renderFileCodeLabel('102AB').png);
      expect(r.code, '102AB', reason: 'البادئةُ لم تُنزع من النتيجة');
      expect(r.rawText, payload, reason: 'النصُّ الخامُّ يُحفظ كما قُرئ');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م385/ب — صورٌ مشوَّهةٌ عمداً (أقربُ ما يمكن بلا جهاز)', () {
    test('بطاقةٌ على طاولةٍ داكنةٍ تُقرأ', () {
      // ⚠️ **تصحيحُ ادّعاء**: كُتب هذا الاختبارُ أوّلاً بوصفِ «سببِ وجودِ
      //  محاولةِ القصّ» — والشاهدُ السالبُ (نزعُ القصّ) **لم يسقط**. فالقياس:
      //  الخلفيةُ الداكنةُ لا تُفسد القراءةَ أصلاً، والقصُّ لا علاقةَ له بها.
      //  ⇒ بقي الاختبارُ **حارسَ متانةٍ** بلا ادّعاءٍ كاذبٍ عن سببه.
      final r = decodeFileCodeFromImageBytes(
          _onDarkTable(renderFileCodeLabel('107CD').png));

      expect(r.outcome, QrDecodeOutcome.ok);
      expect(r.code, '107CD');
    });

    test('🔴 بطاقتان في الإطار ⇒ تُقرأ **التي قصدها المستخدمُ** في الوسط', () {
      // 🔴 **عطبٌ حقيقيٌّ قِيس وأُصلح**: قبل ترتيبِ المحاولات كان الفكُّ من
      //  الإطار الكامل يعيد رقمَ بطاقةِ **الحاشية** — أي يفتح ملفَّ مريضٍ
      //  آخرَ **بلا أيِّ رسالةِ خطأٍ أو شكّ**. ومشهدُه واقعيّ: بطاقتان على
      //  مكتب الاستقبال. وهو أخطرُ صنفٍ من العطب: نتيجةٌ خاطئةٌ تبدو صحيحة.
      //
      //  والحارسُ يثبّت **الوعدَ البصريّ**: ما داخلَ إطارِ التوجيه هو ما
      //  يُقرأ. ولو انقلب ترتيبُ المحاولات يوماً لسقط هذا الاختبار.
      final aimed = img.decodePng(renderFileCodeLabel('102AB').png)!;
      final other = img.decodePng(renderFileCodeLabel('999ZZ').png)!;
      final w = aimed.width * 4, h = aimed.height * 2;
      final canvas = img.Image(width: w, height: h, numChannels: 4);
      img.fill(canvas, color: img.ColorRgba8(255, 255, 255, 255));
      img.compositeImage(canvas, other,
          dstX: 10, dstY: (h - other.height) ~/ 2);
      img.compositeImage(canvas, aimed,
          dstX: (w - aimed.width) ~/ 2, dstY: (h - aimed.height) ~/ 2);

      final r = decodeFileCodeFromImageBytes(
          Uint8List.fromList(img.encodePng(canvas)));

      expect(r.outcome, QrDecodeOutcome.ok);
      expect(r.code, '102AB',
          reason: '🔴 فُتح ملفُّ بطاقةٍ لم يقصدها المستخدمُ — وهذا أسوأُ '
              'عطبٍ ممكنٍ: نتيجةٌ خاطئةٌ بلا شكّ');
    });

    test('وبطاقةٌ خارجَ المربّعِ قليلاً تُقرأ (الإطارُ الكاملُ احتياط)', () {
      // القصُّ أوّلاً لا يعني رفضَ ما خرج عن المربّع: من لم يُحسن التأطير
      // تُقرأ بطاقتُه من الإطار الكامل ولا يُطلب منه تكرارٌ بلا سبب.
      final label = img.decodePng(renderFileCodeLabel('115VW').png)!;
      final canvas = img.Image(
          width: label.width * 3, height: label.height * 3, numChannels: 4);
      img.fill(canvas, color: img.ColorRgba8(255, 255, 255, 255));
      // في الزاوية العلوية اليسرى — خارجَ مربّعِ الوسط تماماً.
      img.compositeImage(canvas, label, dstX: 2, dstY: 2);

      final r = decodeFileCodeFromImageBytes(
          Uint8List.fromList(img.encodePng(canvas)));

      expect(r.outcome, QrDecodeOutcome.ok, reason: 'الاحتياطُ لا يعمل');
      expect(r.code, '115VW');
    });

    test('لقطةٌ ضخمةٌ (٣٠٠٠ بكسل) تُقرأ — مسارُ التصغير يعمل', () {
      // كاميرا الهاتف تُخرج آلافَ البكسلات؛ ولو لم تُصغَّر لتجمّدت الشاشة.
      final r = decodeFileCodeFromImageBytes(
          _upscaled(renderFileCodeLabel('108KL').png, 3000));

      expect(r.outcome, QrDecodeOutcome.ok);
      expect(r.code, '108KL');
    });

    test('صورةٌ صغيرةٌ جداً ⇒ noCode لا انفجار', () {
      // لقطةٌ من بعيدٍ: الرمزُ أصغرُ من أن يُقرأ. والمطلوبُ **رسالةٌ** لا خطأ.
      final r = decodeFileCodeFromImageBytes(
          _shrunk(renderFileCodeLabel('109MN').png, 24));

      expect(r.outcome, QrDecodeOutcome.noCode);
      expect(r.code, isNull);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م385/ج — 🔴 لا يُفتح ملفٌّ بناءً على رمزٍ غريب', () {
    /// يرسم QR بمحتوى حرٍّ — أيَّ رمزٍ قد يقع أمام الكاميرا.
    Uint8List arbitraryQr(String data) {
      final label = renderFileCodeLabel('100AA'); // للمقاسات نفسِها
      final code = QrCode.fromData(
          data: data, errorCorrectLevel: QrErrorCorrectLevel.M);
      final qr = QrImage(code);
      const scale = 8;
      const quiet = 4;
      final n = qr.moduleCount;
      final side = (n + quiet * 2) * scale;
      final image = img.Image(width: side, height: side, numChannels: 4);
      img.fill(image, color: img.ColorRgba8(255, 255, 255, 255));
      for (var x = 0; x < n; x++) {
        for (var y = 0; y < n; y++) {
          if (qr.isDark(y, x)) {
            img.fillRect(image,
                x1: (x + quiet) * scale,
                y1: (y + quiet) * scale,
                x2: (x + quiet) * scale + scale - 1,
                y2: (y + quiet) * scale + scale - 1,
                color: img.ColorRgba8(0, 0, 0, 255));
          }
        }
      }
      expect(label.png, isNotEmpty); // تثبيتُ أنّ المرجعَ بُني
      return Uint8List.fromList(img.encodePng(image));
    }

    test('🔴 رمزُ رابطٍ ⇒ notFileCode لا ok', () {
      // لو عُومل كرقمٍ لفُتح ملفٌّ عشوائيٌّ — أو أسوأُ: لأُنشئ ملفٌّ باسمٍ فاسد.
      final r =
          decodeFileCodeFromImageBytes(arbitraryQr('https://example.com/x'));

      expect(r.outcome, QrDecodeOutcome.notFileCode,
          reason: '🔴 رمزٌ غريبٌ عُومل كرقمِ ملفّ');
      expect(r.code, isNull);
    });

    test('🔴 رمزٌ برقمٍ بلا لاحقةٍ ⇒ notFileCode', () {
      // `102` وحدَه ليس رقمَ ملفّ: التسلسلُ بلا لاحقةِ جهازٍ يتكرّر بين
      // الأجهزة، فقبولُه يفتح ملفَّ مريضٍ آخر.
      final r = decodeFileCodeFromImageBytes(arbitraryQr('DENT:102'));
      expect(r.outcome, QrDecodeOutcome.notFileCode);
    });

    test('🔴 ورمزٌ بحرفٍ ملتبسٍ (Q) ⇒ notFileCode', () {
      final r = decodeFileCodeFromImageBytes(arbitraryQr('DENT:110PQ'));
      expect(r.outcome, QrDecodeOutcome.notFileCode);
    });

    test('ورمزٌ بلا بادئةٍ لكنّه رقمٌ صحيحٌ ⇒ يُقبل (بطاقةٌ قديمة)', () {
      // تسامحٌ مقصود: لو طُبعت بطاقاتٌ بلا بادئةٍ يوماً فما زالت تعمل.
      final r = decodeFileCodeFromImageBytes(arbitraryQr('115VW'));
      expect(r.outcome, QrDecodeOutcome.ok);
      expect(r.code, '115VW');
    });

    test('بايتاتٌ ليست صورةً ⇒ badImage لا انفجار', () {
      final r = decodeFileCodeFromImageBytes(
          Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]));
      expect(r.outcome, QrDecodeOutcome.badImage);
    });

    test('بايتاتٌ فارغةٌ ⇒ badImage', () {
      expect(decodeFileCodeFromImageBytes(Uint8List(0)).outcome,
          QrDecodeOutcome.badImage);
    });

    test('صورةٌ بيضاءُ بلا رمزٍ ⇒ noCode', () {
      final blank = img.Image(width: 400, height: 400, numChannels: 4);
      img.fill(blank, color: img.ColorRgba8(255, 255, 255, 255));
      final r = decodeFileCodeFromImageBytes(
          Uint8List.fromList(img.encodePng(blank)));
      expect(r.outcome, QrDecodeOutcome.noCode);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م385/د — الرسائلُ: لكلِّ سببِ فشلٍ **مخرجٌ مختلف**', () {
    test('🔴 «لم أجد رمزاً» و«ليس رقمَ ملفّ» رسالتان مختلفتان', () {
      // خطآن مختلفا العلاج: الأوّلُ يُقرّب الكاميرا، والثاني يُخبر أنّ
      // البطاقةَ خاطئةٌ أصلاً. ورسالةٌ واحدةٌ لهما تُرسل المستخدمَ في الطريق
      // الخطأ فيُقرّب الكاميرا من رمزٍ لن يعمل أبداً.
      final a = qrDecodeMessage(const QrDecodeResult(QrDecodeOutcome.noCode));
      final b = qrDecodeMessage(const QrDecodeResult(
          QrDecodeOutcome.notFileCode,
          rawText: 'https://x.com'));

      expect(a, isNot(b));
      expect(a, contains('قرّب'), reason: 'مخرجُ «لا رمز» = قرّب الكاميرا');
      expect(b, contains('بطاقة المريض'),
          reason: 'مخرجُ «رمزٌ غريب» = تأكّد من البطاقة');
    });

    test('🔴 وكلُّ رسالةِ فشلٍ تذكر الإدخالَ اليدويَّ بديلاً', () {
      // مطلبُ المالك: «وفّر الإدخالَ اليدويَّ بديلاً عند تعذُّر المسح».
      for (final o in const [
        QrDecodeOutcome.noCode,
        QrDecodeOutcome.notFileCode,
        QrDecodeOutcome.badImage,
      ]) {
        expect(qrDecodeMessage(QrDecodeResult(o)), contains('بيدك'),
            reason: '🔴 الحالة $o بلا بديلٍ ⇒ طريقٌ مسدود');
      }
    });

    test('ولا حالةَ تعيد نصّاً فارغاً', () {
      for (final o in QrDecodeOutcome.values) {
        expect(qrDecodeMessage(QrDecodeResult(o, code: '100AA')).trim(),
            isNotEmpty);
      }
    });

    test('نصُّ رمزٍ طويلٍ يُقتطع في العرض ولا يُطبع بطوله', () {
      final long = 'x' * 500;
      final r = QrDecodeResult(QrDecodeOutcome.notFileCode, rawText: long);
      expect(r.rawPreview.length, lessThanOrEqualTo(41));
      expect(qrDecodeMessage(r).length, lessThan(200),
          reason: 'رسالةٌ بطول 500 محرفٍ تغطّي الشاشة');
    });
  });
}
