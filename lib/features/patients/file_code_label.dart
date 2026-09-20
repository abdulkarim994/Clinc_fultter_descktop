/// ============================================================================
///  م383 — لاصقةُ رقمِ الملفّ: رمزٌ مربّعٌ ورقمٌ مقروءٌ تحته
/// ============================================================================
///
///  ما تحمله اللاصقة (قرارُ المالك)
///  ───────────────────────────────
///  **الرمزُ المربّع (QR) والرقمُ مكتوباً نصاً تحته — لا اسمَ ولا هاتف.**
///
///  ولذلك سببٌ عمليّ: البطاقةُ تُفقد وتُنسى في الأماكن، فلا تحمل ما يدلّ على
///  صاحبها. والرقمُ وحدَه لا يعني شيئاً لمن يجده، بينما يفتح الملفَّ فوراً
///  في العيادة.
///
///  ولماذا يُكتب الرقمُ نصاً أيضاً
///  ─────────────────────────────
///  لأنّ الماسحَ يتعطّل والكاميرا تُرفض والحبرَ يبهت. فالرقمُ المقروءُ بالعين
///  هو **المخرجُ الأخير** الذي يُدخل يدوياً — ولولاه لصارت بطاقةٌ ممسوحةُ
///  الرمزِ ورقةً بلا قيمة.
///
///  🔴 حدُّ ما تُثبته اختباراتُ هذا الملفّ
///  ────────────────────────────────────
///  تُثبت **الأمانةَ البنيويّة**: أنّ كلَّ وحدةٍ سوداءَ في المصفوفة رُسمت
///  سوداءَ في الصورة، وأنّ المنطقةَ الهادئةَ بيضاءُ كاملة، وأنّ التباينَ
///  مطلق. وهذا هو ما يحدّد قابليّةَ القراءة عملياً.
///
///  ولا تُثبت **فكَّ الترميز بماسحٍ حقيقيّ** — فذاك يحتاج فاكَّ ترميزٍ
///  وطابعةً وورقاً، ويبقى تحقّقاً عند المالك.
library;

import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:qr/qr.dart';

import '../../core/file_code.dart';

/// حجمُ الوحدة الواحدة بالبكسل — 8 يعطي رمزاً ~200 بكسل، وهو مقاسٌ مريحٌ
/// لطابعةٍ حراريّةٍ بدقّة 203 نقطةً في البوصة على لاصقةٍ نحوَ 25 مليمتراً.
const int kLabelModulePx = 8;

/// دقّةُ الطابعات الحراريّة الجيبيّة — 203 نقطةً في البوصة (قياسٌ صناعيّ).
const int kThermalDpi = 203;

/// عرضُ الطباعة بالنقاط لورقِ 57/58 مليمتراً.
///
/// الورقُ 57مم لكنّ **المطبوعَ** منه نحوَ 48مم (هوامشُ الرأس الحراريّ)،
/// و48مم × 203 ÷ 25.4 = **384** — ولذلك صار 384 رقماً قياسياً في هذه الفئة.
const int kThermalWidthDots = 384;

/// أصغرُ وحدةٍ تقرؤها الماسحاتُ عملياً: **4 نقاطٍ ≈ 0.5 مليمتر**.
///
/// 🔴 وما دونها يُطبع رمزاً «موجوداً غيرَ مقروء» — وهو أسوأُ من الرفض، لأنّ
/// الموظّفةَ تُلصقه وتكتشف عطبَه أمام المريض.
const int kMinQrModuleDots = 4;

/// يحوّل المليمترات إلى نقاطِ طباعة.
int mmToDots(double mm, {int dpi = kThermalDpi}) => (mm / 25.4 * dpi).round();

/// صورةٌ أحاديّةُ البتّ جاهزةٌ لرأسٍ حراريّ.
///
/// ## لماذا هذه الصيغةُ تحديداً
///
/// كلُّ طابعةٍ حراريّةٍ — **مهما كان بروتوكولُها** — تستقبل في النهاية صفوفَ
/// بتّاتٍ: بتٌّ لكلِّ نقطة، والمضبوطُ يُحرق. فهذا التحويلُ **مشترَكٌ بين كلِّ
/// المسارات**: الإرسالُ المباشرُ بالبلوتوث، أو تطبيقُ الطابعة نفسِه، أو
/// طباعةُ النظام. ⇒ بناؤه **لا ينتظر معرفةَ البروتوكول**.
class ThermalRaster {
  const ThermalRaster({
    required this.bits,
    required this.widthDots,
    required this.heightDots,
    required this.bytesPerRow,
    required this.moduleDots,
  });

  /// صفوفٌ متراصّة: بتٌّ لكلِّ نقطة، **الأعلى قيمةً أوّلاً** (MSB first)،
  /// و**البتُّ المضبوط = نقطةٌ سوداءُ تُحرق**.
  final Uint8List bits;

  final int widthDots;
  final int heightDots;
  final int bytesPerRow;

  /// حجمُ وحدةِ QR المستعمَلةُ فعلاً — يُخبر كم الرمزُ مريحٌ للماسح.
  final int moduleDots;

  /// عرضُ المطبوع بالمليمترات (للعرض على المستخدم).
  double get widthMm => widthDots / kThermalDpi * 25.4;

  /// ارتفاعُ المطبوع بالمليمترات.
  double get heightMm => heightDots / kThermalDpi * 25.4;
}

/// المنطقةُ الهادئةُ بالوحدات — **أربعُ وحداتٍ حدٌّ أدنى في المواصفة**،
/// وبدونها يفشل كثيرٌ من الماسحات في تحديد حدود الرمز.
const int kLabelQuietModules = 4;

/// نتيجةُ رسمِ اللاصقة.
class FileCodeLabel {
  const FileCodeLabel({
    required this.png,
    required this.width,
    required this.height,
    required this.qrOrigin,
    required this.qrPixels,
    required this.moduleCount,
  });

  /// بايتاتُ PNG جاهزةٌ للحفظ أو المشاركة أو الطباعة.
  final Uint8List png;

  final int width;
  final int height;

  /// إحداثيّاتُ أوّلِ وحدةٍ من الرمز (بعد المنطقة الهادئة).
  final int qrOrigin;

  /// طولُ ضلعِ الرمز بالبكسل (بلا المنطقة الهادئة).
  final int qrPixels;

  /// عددُ الوحدات على الضلع.
  final int moduleCount;
}

/// يبني مصفوفةَ الرمز لرقمِ ملفّ.
///
/// مستوى التصحيح **M** (‏15%): كافٍ لبطاقةٍ في جيبٍ تُخدش، وأخفُّ كثافةً من
/// المستويات الأعلى فتقرؤه الماسحاتُ الرخيصةُ أسهل.
QrImage buildFileCodeQr(String code) => QrImage(
      QrCode.fromData(
        data: fileCodeQrPayload(code),
        errorCorrectLevel: QrErrorCorrectLevel.M,
      ),
    );

/// يرسم QR وحده مع المنطقة الهادئة (بلا رقم نصي تحته).
///
/// م446 — يستعمله PDF ملف المريض في ترويسة الورقة: QR نفسه المستخدم
/// لبطاقة المريض، لكن بلا شريط الرقم كي يملأ المساحة بين أعلى الورقة والخط.
Uint8List renderFileCodeQrPng(
  String code, {
  int modulePx = kLabelModulePx,
  int quietModules = kLabelQuietModules,
}) {
  final normalized = normalizeFileCode(code);
  if (normalized == null) {
    throw ArgumentError.value(code, 'code', 'رقمُ ملفٍّ غيرُ صالح');
  }
  final qr = buildFileCodeQr(normalized);
  final n = qr.moduleCount;
  final qrPixels = n * modulePx;
  final quietPx = quietModules * modulePx;
  final side = qrPixels + quietPx * 2;
  final image = img.Image(width: side, height: side, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  final black = img.ColorRgb8(0, 0, 0);
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      if (!qr.isDark(r, c)) continue;
      img.fillRect(
        image,
        x1: quietPx + c * modulePx,
        y1: quietPx + r * modulePx,
        x2: quietPx + c * modulePx + modulePx - 1,
        y2: quietPx + r * modulePx + modulePx - 1,
        color: black,
      );
    }
  }
  return img.encodePng(image);
}

/// يرسم اللاصقة: الرمزُ في الأعلى والرقمُ نصاً تحته.
///
/// يرمي [ArgumentError] إن لم يكن [code] رقمَ ملفٍّ صحيحاً — فلاصقةٌ برقمٍ
/// فاسدٍ أسوأُ من لا لاصقة.
FileCodeLabel renderFileCodeLabel(
  String code, {
  int modulePx = kLabelModulePx,
  int quietModules = kLabelQuietModules,
}) {
  final normalized = normalizeFileCode(code);
  if (normalized == null) {
    throw ArgumentError.value(code, 'code', 'رقمُ ملفٍّ غيرُ صالح');
  }

  final qr = buildFileCodeQr(normalized);
  final n = qr.moduleCount;
  final qrPixels = n * modulePx;
  final quietPx = quietModules * modulePx;

  final font = img.arial48;
  // ارتفاعُ شريطِ النصّ: سطرُ الخطّ وحولَه فراغٌ يفصله عن الرمز والحافّة.
  final textBand = font.lineHeight + modulePx * 2;

  final width = qrPixels + quietPx * 2;
  final height = qrPixels + quietPx * 2 + textBand;

  final image = img.Image(width: width, height: height, numChannels: 3);
  // خلفيّةٌ بيضاءُ كاملة — والمنطقةُ الهادئةُ جزءٌ منها.
  img.fill(image, color: img.ColorRgb8(255, 255, 255));

  final black = img.ColorRgb8(0, 0, 0);
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      if (!qr.isDark(r, c)) continue;
      img.fillRect(
        image,
        x1: quietPx + c * modulePx,
        y1: quietPx + r * modulePx,
        x2: quietPx + c * modulePx + modulePx - 1,
        y2: quietPx + r * modulePx + modulePx - 1,
        color: black,
      );
    }
  }

  // الرقمُ نصاً — موسَّطٌ أفقياً تحت الرمز.
  var textWidth = 0;
  for (final unit in normalized.codeUnits) {
    final ch = font.characters[unit];
    if (ch != null) textWidth += ch.xAdvance;
  }
  img.drawString(
    image,
    normalized,
    font: font,
    x: ((width - textWidth) / 2).round().clamp(0, width),
    y: qrPixels + quietPx * 2 - modulePx,
    color: black,
  );

  return FileCodeLabel(
    png: img.encodePng(image),
    width: width,
    height: height,
    qrOrigin: quietPx,
    qrPixels: qrPixels,
    moduleCount: n,
  );
}

/// يبني صورةً حراريّةً أحاديّةَ البتّ لرقمِ ملفّ.
///
/// [widthDots] عرضُ رأسِ الطابعة (384 لورق 57/58مم).
/// [maxHeightDots] سقفُ الارتفاع — يُمرَّر حين تكون اللواصقُ **مقطوعةً
/// مسبقاً** بمقاسٍ ثابت، ويُترك `null` مع **الورق المتّصل** فيأخذ الرمزُ
/// راحتَه ويصير أوضحَ للماسح.
///
/// 🔴 **يرمي [StateError] برسالةٍ فيها مخرجٌ** إن تعذّر رسمُ رمزٍ مقروءٍ في
/// الارتفاع المسموح، بدل أن يطبع رمزاً صغيراً لا يُقرأ.
ThermalRaster renderFileCodeThermal(
  String code, {
  int widthDots = kThermalWidthDots,
  int? maxHeightDots,
}) {
  final normalized = normalizeFileCode(code);
  if (normalized == null) {
    throw ArgumentError.value(code, 'code', 'رقمُ ملفٍّ غيرُ صالح');
  }

  final qr = buildFileCodeQr(normalized);
  final n = qr.moduleCount;
  final totalModules = n + kLabelQuietModules * 2;
  final font = img.arial24;
  final textBand = font.lineHeight + 6;

  // أكبرُ وحدةٍ تتّسع عرضاً — ثمّ تُقلَّص إن ضاق الارتفاع.
  var moduleDots = widthDots ~/ totalModules;
  if (maxHeightDots != null) {
    while (moduleDots > kMinQrModuleDots &&
        totalModules * moduleDots + textBand > maxHeightDots) {
      moduleDots--;
    }
    if (totalModules * moduleDots + textBand > maxHeightDots) {
      final needMm =
          (totalModules * kMinQrModuleDots + textBand) / kThermalDpi * 25.4;
      throw StateError(
        'اللاصقة أقصر من أن تحمل رمزاً مقروءاً — '
        'تحتاج ${needMm.ceil()} مليمتراً على الأقل. '
        'استعمل ورقاً متّصلاً أو لواصقَ أطول',
      );
    }
  }
  if (moduleDots < kMinQrModuleDots) {
    throw StateError(
      'عرضُ الطابعة أصغر من أن يحمل رمزاً مقروءاً — تحقّق من مقاس الورق',
    );
  }

  final qrSide = n * moduleDots;
  final quiet = kLabelQuietModules * moduleDots;
  final heightDots = maxHeightDots ?? (qrSide + quiet * 2 + textBand);

  // نرسم على لوحٍ بعرض الرأس كاملاً — الرمزُ موسَّطٌ والباقي أبيضُ لا يُحرق.
  final image = img.Image(width: widthDots, height: heightDots, numChannels: 3);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));

  final xOff = ((widthDots - qrSide) / 2).round();
  final black = img.ColorRgb8(0, 0, 0);
  for (var r = 0; r < n; r++) {
    for (var c = 0; c < n; c++) {
      if (!qr.isDark(r, c)) continue;
      img.fillRect(
        image,
        x1: xOff + c * moduleDots,
        y1: quiet + r * moduleDots,
        x2: xOff + c * moduleDots + moduleDots - 1,
        y2: quiet + r * moduleDots + moduleDots - 1,
        color: black,
      );
    }
  }

  var textWidth = 0;
  for (final unit in normalized.codeUnits) {
    final ch = font.characters[unit];
    if (ch != null) textWidth += ch.xAdvance;
  }
  img.drawString(
    image,
    normalized,
    font: font,
    x: ((widthDots - textWidth) / 2).round().clamp(0, widthDots),
    y: (quiet + qrSide + 2).clamp(0, heightDots - font.lineHeight),
    color: black,
  );

  // ── الحزمُ إلى بتّات ────────────────────────────────────────────────────
  //  عتبةٌ عند 128: ما دون منتصفِ الرمادي يُحرق. وتنعيمُ حروفِ الرقم يصير
  //  بذلك أسودَ أو أبيضَ — والرأسُ الحراريُّ لا يعرف رمادياً أصلاً.
  final bytesPerRow = (widthDots + 7) ~/ 8;
  final bits = Uint8List(bytesPerRow * heightDots);
  for (var y = 0; y < heightDots; y++) {
    for (var x = 0; x < widthDots; x++) {
      if (image.getPixel(x, y).r >= 128) continue; // أبيض ⇒ لا يُحرق
      bits[y * bytesPerRow + (x >> 3)] |= 0x80 >> (x & 7);
    }
  }

  return ThermalRaster(
    bits: bits,
    widthDots: widthDots,
    heightDots: heightDots,
    bytesPerRow: bytesPerRow,
    moduleDots: moduleDots,
  );
}
