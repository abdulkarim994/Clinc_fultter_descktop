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
