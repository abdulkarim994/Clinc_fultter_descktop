/// ============================================================================
///  اختبارات م386 — بروتوكولاتُ الطابعات: **بايتاً ببايت**
/// ============================================================================
///
///  مطلبُ المالك: «أكمل مرحلةَ الطباعة المباشرة واجعله متوافقاً مع أنواعٍ
///  كثيرةٍ من الطابعات الصغيرة والمنتشرة».
///
///  ## لماذا الاختبارُ على البايتات لا على «هل طبعت؟»
///
///  الطابعةُ الحراريّةُ **لا تعطي أخطاءً مفهومة**. فبايتُ طولٍ مقلوبُ
///  الترتيب أو CRC خاطئٌ أو ترتيبُ بتّاتٍ معكوسٌ لا يُنتج رسالةَ خطأٍ — بل
///  **ورقاً أسودَ** أو **فارغاً** أو رمزاً مرآةً لا يقرؤه ماسح. ثمّ يقف
///  المالكُ أمام طابعةٍ صامتةٍ لا يعرف ما بها.
///
///  ⇒ فكلُّ بايتٍ حسّاسٍ هنا **محسوبٌ يدوياً** في الاختبار ومقارَنٌ حرفياً،
///  لا مأخوذٌ من مخرجِ الكود نفسِه (وإلا كان الاختبارُ يصدّق نفسَه).
///
///  ⚠️ **وحدٌّ صادقٌ**: صحّةُ البايتات **ليست** تحقّقاً على عتاد. ESC/POS من
///  مواصفةٍ منشورة، وبروتوكولُ «القطّة» من هندسةٍ عكسيّةٍ عامّة. ولم تُجرَّب
///  طابعةٌ حقيقيّةٌ — **تحقّقٌ عند المالك**.
library;

import 'dart:typed_data';

import 'package:dental_clinic_flutter/features/patients/file_code_label.dart';
import 'package:dental_clinic_flutter/features/printing/thermal_protocol.dart';
import 'package:flutter_test/flutter_test.dart';

/// صورةٌ صغيرةٌ معروفةُ المحتوى — تُسهّل الحسابَ اليدويّ.
ThermalRaster tiny({int w = 16, int h = 3, int fill = 0xAB}) => ThermalRaster(
      bits: Uint8List.fromList(List.filled(h * (w ~/ 8), fill)),
      widthDots: w,
      heightDots: h,
      bytesPerRow: w ~/ 8,
      moduleDots: 4,
    );

void main() {
  // ══════════════════════════════════════════════════════════════════════
  group('م386/أ — كشفُ العائلة: **ولا تخمينَ عند الشكّ**', () {
    test('أسماءُ عائلةِ «القطّة» تُكشف — ومع لواحقِ المصانع', () {
      for (final n in const [
        'GB01', 'GB02', 'MX05', 'MX06', 'YT01',
        'GB02-1A2B', 'MX06_ABCD', 'PeriPage A6', 'Paperang P1',
      ]) {
        expect(detectPrinterFamily(n), PrinterFamily.catBle,
            reason: 'لم تُكشف «$n»');
      }
    });

    test('أسماءُ ESC/POS الشائعةُ تُكشف', () {
      for (final n in const [
        'ZJ-58', 'XP-P323B', 'GP-M322', 'MTP-II', 'RPP02N',
        'Bluetooth Printer', 'POS-58', 'BT-PRINTER', 'Thermal Printer',
      ]) {
        expect(detectPrinterFamily(n), PrinterFamily.escPos,
            reason: 'لم تُكشف «$n»');
      }
    });

    test('🔴 الخاصُّ يسبق العامَّ — «GN01 Printer» قطّةٌ لا ESC/POS', () {
      // اسمٌ يحوي كلمةَ `Printer` العامّةَ **ومعرّفَ عائلةٍ خاصّة**. ولو
      // فُحص العامُّ أوّلاً لصُنّف خطأً، فأُرسلت إليه بايتاتُ ESC/POS —
      // والنتيجةُ رولُ ورقٍ أسودُ لا رسالةُ خطأ.
      expect(detectPrinterFamily('GN01 Printer'), PrinterFamily.catBle);
    });

    test('🔴 اسمٌ مجهولٌ ⇒ unknown ولا يُخمَّن', () {
      for (final n in const ['', 'iPhone', 'Galaxy Buds', 'HC-05', null]) {
        expect(detectPrinterFamily(n), PrinterFamily.unknown,
            reason: '🔴 خُمِّنت عائلةٌ لـ«$n» ⇒ قد يُتلف رولُ ورقٍ كامل');
      }
    });

    test('🔴 والمجهولُ يُعطى مخرجاً يعمل مع أيِّ طابعة', () {
      final m = printerFamilyMessage(PrinterFamily.unknown, 'HC-05');
      expect(m, contains('تحديد النوع'), reason: 'لا مخرجَ يدويّ');
      expect(m, contains('مشاركة'), reason: 'لا بديلَ يعمل دائماً');
      expect(m, contains('طباعة النظام'));
    });

    test('ولا حالةَ تعيد رسالةً فارغة', () {
      for (final f in PrinterFamily.values) {
        expect(printerFamilyMessage(f, 'X').trim(), isNotEmpty);
      }
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ب — ESC/POS: بايتاتٌ محسوبةٌ يدوياً', () {
    test('🔴 الترويسةُ الكاملةُ مطابقةٌ حرفياً', () {
      // عرضٌ 16 نقطةً = **2 بايت** لكلِّ صفّ · 3 صفوف.
      // المنتظَر: 1B 40 | 1D 76 30 00 | 02 00 | 03 00 | البيانات | 1B 64 03
      final out = encodeEscPos(tiny(), feedLines: 3);

      expect(out.sublist(0, 2), [0x1B, 0x40], reason: 'لا تصفيرَ ابتدائيّ');
      expect(out.sublist(2, 5), [0x1D, 0x76, 0x30], reason: 'أمرُ الرسم خطأ');
      expect(out[5], 0x00, reason: 'النمطُ ليس العاديّ');
      expect(out.sublist(6, 8), [0x02, 0x00],
          reason: '🔴 عرضُ الصفِّ بالبايتات — الأدنى أوّلاً');
      expect(out.sublist(8, 10), [0x03, 0x00],
          reason: '🔴 عددُ الصفوف — الأدنى أوّلاً');
      expect(out.sublist(10, 16), List.filled(6, 0xAB),
          reason: 'البياناتُ لم تُنسخ كما هي');
      expect(out.sublist(out.length - 3), [0x1B, 0x64, 0x03],
          reason: 'لا تقديمَ ورقٍ ⇒ اللاصقةُ تبقى داخل الطابعة');
    });

    test('🔴 وبايتا الطولِ يُحملان القيمَ الكبيرةَ صحيحةً (little-endian)', () {
      // عرضٌ 384 نقطةً = 48 بايتاً ⇒ 30 00. وارتفاعُ 300 صفّاً يتجاوز
      // الشريحةَ فيُقسَّم — والشريحةُ الأولى 255 = FF 00، والثانية 45 = 2D 00.
      final r = ThermalRaster(
        bits: Uint8List(300 * 48),
        widthDots: 384,
        heightDots: 300,
        bytesPerRow: 48,
        moduleDots: 4,
      );
      final out = encodeEscPos(r);

      expect(out.sublist(6, 8), [0x30, 0x00], reason: '48 بايتاً ⇒ 30 00');
      expect(out.sublist(8, 10), [0xFF, 0x00], reason: 'الشريحةُ الأولى 255');
    });

    test('🔴 التقسيمُ إلى شرائحَ يقع فعلاً ولا يُفقد صفّاً واحداً', () {
      // ذاكرةُ الطابعات الرخيصةِ صغيرةٌ: أمرٌ واحدٌ بمئات الصفوف يُفقد
      // صفوفاً أو يُعلّقها. والمهمُّ ألّا يُفقد شيءٌ في التقسيم.
      const h = 600, bpr = 48;
      final r = ThermalRaster(
        bits: Uint8List.fromList(List.generate(h * bpr, (i) => i & 0xFF)),
        widthDots: 384,
        heightDots: h,
        bytesPerRow: bpr,
        moduleDots: 4,
      );
      final out = encodeEscPos(r, feedLines: 0);

      // ثلاثُ شرائح: 255 + 255 + 90.
      var cmds = 0;
      for (var i = 0; i + 2 < out.length; i++) {
        if (out[i] == 0x1D && out[i + 1] == 0x76 && out[i + 2] == 0x30) cmds++;
      }
      expect(cmds, 3, reason: 'عددُ أوامرِ الرسم لا يطابق الشرائح');

      // والحجمُ الكلّيّ محسوباً يدوياً:
      //   2 بايت  تصفير (`ESC @`)
      // + 3 × 8   ترويسات — و**الترويسةُ ثمانيةُ بايتاتٍ لا تسعة**:
      //           3 (`GS v 0`) + 1 (نمط) + 2 (عرضٌ بالبايتات) + 2 (صفوف).
      //           🔴 وحسبتُها تسعةً أوّلَ مرّةٍ فسقط الاختبارُ — والكودُ كان
      //           صحيحاً. فالخطأُ في حسابي لا في المُرمِّز، وهذا بعينه ما
      //           يُفترض أن يمسكه اختبارٌ ببايتاتٍ محسوبةٍ يدوياً.
      // + h×bpr   البيانات كاملةً
      expect(out.length, 2 + 3 * 8 + h * bpr,
          reason: '🔴 فُقدت بايتاتٌ أو تكرّرت في التقسيم');

      // ودليلٌ مباشرٌ أنّ **كلَّ** البيانات نُسخت بالترتيب: أوّلُ بايتٍ من
      // كلِّ شريحةٍ يطابق مصدرَه (0 · 255×48 · 510×48 من المولّد).
      expect(out[2 + 8], 0, reason: 'الشريحةُ الأولى تبدأ من أوّل البيانات');
      expect(out[2 + 8 + 255 * bpr + 8], (255 * bpr) & 0xFF,
          reason: '🔴 الشريحةُ الثانيةُ لا تبدأ من حيث انتهت الأولى');
    });

    test('البتُّ المضبوطُ يبقى مضبوطاً — ESC/POS يطلب الأعلى أوّلاً', () {
      // لا عكسَ بتّاتٍ في هذا المسار: `ThermalRaster` مخزَّنٌ بما يطلبه.
      final out = encodeEscPos(tiny(fill: 0x80), feedLines: 0);
      expect(out.sublist(10, 16), List.filled(6, 0x80));
    });

    test('feedLines = 0 ⇒ لا أمرَ تقديمٍ إطلاقاً', () {
      final out = encodeEscPos(tiny(), feedLines: 0);
      expect(out.sublist(out.length - 2), List.filled(2, 0xAB),
          reason: 'أُضيف أمرُ تقديمٍ لم يُطلب');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/ج — عكسُ البتّات و CRC8: محسوبان يدوياً', () {
    test('🔴 عكسُ البتّات صحيحٌ على قيمٍ معروفة', () {
      // 0x80 = 1000_0000 ⇒ 0000_0001 = 0x01
      expect(reverseBits(0x80), 0x01);
      expect(reverseBits(0x01), 0x80);
      // 0xAB = 1010_1011 ⇒ 1101_0101 = 0xD5
      expect(reverseBits(0xAB), 0xD5);
      expect(reverseBits(0x00), 0x00);
      expect(reverseBits(0xFF), 0xFF);
      // 0xF0 = 1111_0000 ⇒ 0000_1111 = 0x0F
      expect(reverseBits(0xF0), 0x0F);
    });

    test('والعكسُ دالّةٌ عاكسةٌ لنفسها (تطبيقُها مرّتين يُعيد الأصل)', () {
      for (var b = 0; b < 256; b++) {
        expect(reverseBits(reverseBits(b)), b, reason: 'فشل عند $b');
      }
    });

    test('🔴 CRC8 بمُقسِّم 0x07 — قيمٌ محسوبةٌ يدوياً', () {
      // بايتٌ صفرٌ واحد: crc = 0 ⇒ ثمانيةُ إزاحاتٍ على صفرٍ ⇒ 0.
      expect(crc8(const [0x00]), 0x00);
      // 0x01: crc=0x01 → إزاحاتٌ متتالية ⇒ 0x07 (القيمةُ القياسيّة).
      expect(crc8(const [0x01]), 0x07);
      expect(crc8(const []), 0x00, reason: 'حمولةٌ فارغةٌ ⇒ صفر');
      // القيمةُ في المجال [0,255] دائماً.
      for (final d in const [
        [0xFF],
        [0xFF, 0xFF],
        [0x51, 0x78, 0xA2],
        [1, 2, 3, 4, 5, 6, 7, 8, 9]
      ]) {
        final c = crc8(d);
        expect(c, inInclusiveRange(0, 255));
      }
    });

    test('و CRC يتغيّر بتغيُّرِ بايتٍ واحد (وإلا فهو لا يحرس شيئاً)', () {
      expect(crc8(const [0x10, 0x20]), isNot(crc8(const [0x10, 0x21])));
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/د — عائلةُ «القطّة»: الإطارُ والحمولة', () {
    test('🔴 إطارُ الأمرِ مطابقٌ حرفياً: 51 78 cmd 00 lenL lenH … crc FF', () {
      final f = catFrame(0xA2, const [0x01, 0x02, 0x03]);

      expect(f.sublist(0, 2), [0x51, 0x78], reason: 'بادئةُ الإطار خطأ');
      expect(f[2], 0xA2, reason: 'بايتُ الأمرِ خطأ');
      expect(f[3], 0x00);
      expect(f.sublist(4, 6), [0x03, 0x00],
          reason: '🔴 طولُ الحمولة — الأدنى أوّلاً');
      expect(f.sublist(6, 9), [0x01, 0x02, 0x03]);
      expect(f[9], crc8(const [0x01, 0x02, 0x03]),
          reason: '🔴 CRC على **الحمولة وحدَها** لا على الإطار');
      expect(f[10], 0xFF, reason: 'لا بايتَ إنهاء ⇒ يُهمَل الأمرُ بصمت');
      expect(f.length, 11);
    });

    test('🔴 و CRC ليس محسوباً على الإطار كلِّه (خطأٌ شائعٌ يُصمّت الطابعة)', () {
      final payload = [0x11, 0x22];
      final f = catFrame(0xA1, payload);
      final wholeFrame = f.sublist(0, 8); // البادئةُ + الطولُ + الحمولة
      expect(f[8], crc8(payload));
      expect(f[8], isNot(crc8(wholeFrame)),
          reason: 'لو تساويا لما كان الاختبارُ يميّز الصحيحَ من الخطأ');
    });

    test('طولُ حمولةٍ كبيرٍ يُحمل على بايتين صحيحاً', () {
      final f = catFrame(0xA2, List.filled(300, 0));
      expect(f.sublist(4, 6), [0x2C, 0x01], reason: '300 = 0x012C');
    });

    test('🔴 بتّاتُ الصورةِ **تُعكس** لهذه العائلة', () {
      // بلا العكسِ يخرج الرمزُ مرآةً غيرَ مقروءةٍ للماسح — ولا رسالةَ خطأ.
      final out = encodeCatBle(tiny(w: 8, h: 1, fill: 0xAB), feedDots: 0);

      // نبحث عن إطارِ الرسم (0xA2) ونقرأ حمولتَه.
      var i = 0;
      int? drawPayloadByte;
      while (i + 6 < out.length) {
        if (out[i] == 0x51 && out[i + 1] == 0x78 && out[i + 2] == 0xA2) {
          drawPayloadByte = out[i + 6];
          break;
        }
        i++;
      }
      expect(drawPayloadByte, isNotNull, reason: 'لا إطارَ رسمٍ في المخرج');
      expect(drawPayloadByte, 0xD5,
          reason: '🔴 0xAB معكوسةً = 0xD5 — البتّاتُ لم تُعكس');
    });

    test('🔴 والتهيئةُ والإنهاءُ موجودان (وإلا بقيت الطابعةُ في وضع الرسم)', () {
      final out = encodeCatBle(tiny());
      var lattice = 0, energy = 0, feed = 0;
      for (var i = 0; i + 2 < out.length; i++) {
        if (out[i] == 0x51 && out[i + 1] == 0x78) {
          if (out[i + 2] == 0xA6) lattice++;
          if (out[i + 2] == 0xAF) energy++;
          if (out[i + 2] == 0xA1) feed++;
        }
      }
      expect(lattice, 2, reason: '🔴 تهيئةٌ أو إنهاءٌ ناقص');
      expect(energy, 1, reason: 'لا ضبطَ كثافةٍ ⇒ مطبوعٌ باهتٌ أو محروق');
      expect(feed, 1, reason: 'لا تقديمَ ورقٍ ⇒ اللاصقةُ داخل الطابعة');
    });

    test('صفٌّ لكلِّ سطرٍ — عددُ أوامرِ الرسم = عددُ الصفوف', () {
      final out = encodeCatBle(tiny(w: 8, h: 5));
      var draws = 0;
      for (var i = 0; i + 2 < out.length; i++) {
        if (out[i] == 0x51 && out[i + 1] == 0x78 && out[i + 2] == 0xA2) draws++;
      }
      expect(draws, 5, reason: 'فُقدت صفوفٌ أو تكرّرت');
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/هـ — المدخلُ الموحَّد وتقسيمُ BLE', () {
    test('🔴 المجهولُ يعيد null — ولا بايتَ يُرسل على الشكّ', () {
      expect(encodeForFamily(PrinterFamily.unknown, tiny()), isNull,
          reason: '🔴 خُمِّن بروتوكولٌ ⇒ قد يُتلف رولُ ورقٍ كامل');
    });

    test('والمعروفتان تعيدان بايتاتٍ غيرَ فارغةٍ ومختلفتين', () {
      final a = encodeForFamily(PrinterFamily.escPos, tiny())!;
      final b = encodeForFamily(PrinterFamily.catBle, tiny())!;
      expect(a, isNotEmpty);
      expect(b, isNotEmpty);
      expect(a, isNot(b), reason: 'العائلتان تُنتجان البايتاتِ نفسَها؟');
    });

    test('🔴 تقسيمُ BLE لا يُفقد بايتاً ولا يتجاوز الحدَّ', () {
      // حدُّ الكتابةِ الواحدةِ في BLE صغيرٌ؛ ودفعةٌ أكبرُ تُقطَّع صامتةً
      // ⇒ صورةٌ ناقصةٌ بلا أيِّ رسالة.
      final data = Uint8List.fromList(List.generate(207, (i) => i & 0xFF));
      final chunks = chunkForBle(data, chunk: 20);

      expect(chunks.length, 11, reason: '207 ÷ 20 = 10 قطعٍ وبقيّة');
      for (final c in chunks) {
        expect(c.length, lessThanOrEqualTo(20));
      }
      expect(chunks.last.length, 7, reason: 'البقيّةُ 7 بايتات');
      final joined = <int>[for (final c in chunks) ...c];
      expect(joined, data, reason: '🔴 فُقدت بايتاتٌ أو تبدّل ترتيبُها');
    });

    test('بياناتٌ أصغرُ من القطعة ⇒ قطعةٌ واحدةٌ كاملة', () {
      final chunks = chunkForBle(Uint8List.fromList([1, 2, 3]));
      expect(chunks.length, 1);
      expect(chunks.single, [1, 2, 3]);
    });

    test('بياناتٌ فارغةٌ ⇒ صفرُ قطعٍ لا انفجار', () {
      expect(chunkForBle(Uint8List(0)), isEmpty);
    });
  });

  // ══════════════════════════════════════════════════════════════════════
  group('م386/و — تكاملٌ مع اللاصقةِ الحقيقيّة', () {
    test('🔴 لاصقةٌ حقيقيّةٌ تُرمَّز للعائلتين بلا انفجارٍ وبأحجامٍ معقولة', () {
      final r = renderFileCodeThermal('102AB');

      final esc = encodeEscPos(r);
      final cat = encodeCatBle(r);

      // ESC/POS: تصفيرٌ + ترويساتٌ + البيانات + تقديم.
      expect(esc.length, greaterThan(r.bits.length),
          reason: 'المخرجُ أصغرُ من البيانات؟');
      // «القطّة»: إطارٌ لكلِّ صفٍّ ⇒ أكبرُ بكثير.
      expect(cat.length, greaterThan(esc.length),
          reason: 'إطارٌ لكلِّ صفٍّ يجب أن يكون أكبر');
      // ولا شيءَ فارغ.
      expect(esc, isNotEmpty);
      expect(cat, isNotEmpty);
    });

    test('والعرضان الشائعان (58مم و80مم) يُرمَّزان بعرضِ بايتاتٍ صحيح', () {
      for (final entry in const {kDots58mm: 48, kDots80mm: 72}.entries) {
        final r = renderFileCodeThermal('102AB', widthDots: entry.key);
        expect(r.bytesPerRow, entry.value,
            reason: 'عرضُ ${entry.key} نقطةً ⇒ ${entry.value} بايتاً');
        final esc = encodeEscPos(r);
        expect(esc.sublist(6, 8), [entry.value, 0x00],
            reason: '🔴 ترويسةُ ESC/POS لا تحمل العرضَ الصحيح');
      }
    });
  });
}
