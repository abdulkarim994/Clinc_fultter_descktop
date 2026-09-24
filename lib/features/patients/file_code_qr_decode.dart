/// ============================================================================
///  م385 — فكُّ ترميزِ QR من صورةٍ: نواةٌ نقيّةٌ **تُختبر بلا جهاز**
/// ============================================================================
///
///  مطلبُ المالك: «أكمل قارئَ USB وكاميرا الهاتف دون انتظار معلومات الطابعة.
///  **المسحُ يفتح الملفَّ الصحيح**».
///
///  ## لماذا مِلفٌّ نقيٌّ منفصلٌ عن شاشة الكاميرا
///
///  الكاميرا **لا تُختبر في الحاوية** — لا جهازَ ولا مُلحقَ منصّة. فلو سكن
///  فكُّ الترميز داخل الشاشة لصار البندُ كلُّه «غيرَ مُختبَر»، وشُحن للمالك
///  كودٌ لم يُجرَّب منه سطرٌ واحد.
///
///  ⇒ فُصلت **النواةُ** هنا: بايتاتُ صورةٍ ← نصٌّ. لا `BuildContext` ولا
///  مُلحقاتٌ ولا حالةُ ودجة. فتُختبر **دورةً كاملة**: نولّد QR بحزمة `qr`
///  الموجودة، نرسمه بحزمة `image`، ثمّ نفكُّه هنا ونقارن. وذاك اختبارٌ
///  حقيقيٌّ لا محاكاة.
///
///  والباقي على الجهاز — التقاطُ الإطار وإذنُ الكاميرا — **هو وحدَه** ما
///  يحتاج تجربةَ المالك.
///
///  ## 🔴 التصغيرُ قبل الفكِّ ضرورةٌ لا تحسين
///
///  ZXing هنا **Dart نقيّةٌ تعمل على معالج الواجهة**، ولقطةُ هاتفٍ حديثةٍ
///  12 ميغابكسل. فكُّ ترميزٍ على الحجم الكامل يُجمّد الشاشةَ ثوانيَ —
///  والموظّفةُ ستظنّ التطبيقَ معلَّقاً فتضغط مرّةً أخرى.
///  ⇒ تُصغَّر الصورةُ إلى [_maxEdge] على الضلع الأطول قبل أيِّ محاولة.
///  ورمزُ QR بمقاس اللاصقة يبقى مقروءاً تماماً عند هذا الحدّ.
///
///  ## 🔴 والنتيجةُ رقمُ ملفٍّ لا نصُّ QR
///
///  أمامَ الكاميرا قد يقع **أيُّ** رمزٍ: رابطٌ · رمزُ واتساب · بطاقةُ زيارةٍ.
///  فلا يكفي «وُجد رمزٌ» — يجب أن يكون محتواه **رقمَ ملفٍّ صحيحَ الصيغة**.
///  ولذلك تُمرَّر النتيجةُ على [normalizeFileCode]، ورمزٌ لا يعطي رقماً
///  صحيحاً يُعامَل كأنّه **لم يُقرأ** — فلا يُفتح ملفٌّ بناءً على رمزٍ غريب.
library;

import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

import '../../core/file_code.dart' show normalizeFileCode;

/// أطولُ ضلعٍ يُسمح به قبل الفكّ — انظر التعليقَ أعلاه.
const int _maxEdge = 1024;

/// أسبابُ تعذُّرِ القراءة — كلٌّ منها **رسالةٌ مختلفةٌ للمستخدم**.
///
/// 🔴 ولذلك ليست `bool`: «لم أجد رمزاً» و«وجدتُ رمزاً ليس رقمَ ملفّ» خطآن
/// مختلفا العلاج تماماً — الأوّلُ يُقرّب الكاميرا، والثاني يُخبر أنّ البطاقةَ
/// خاطئةٌ أصلاً. ورسالةٌ واحدةٌ لهما تُرسل المستخدمَ في الطريق الخطأ.
enum QrDecodeOutcome {
  /// قُرئ رمزٌ ومحتواه رقمُ ملفٍّ صحيح.
  ok,

  /// لا رمزَ في الصورة (بعيدٌ · مائلٌ · إضاءةٌ سيّئةٌ · خارج الإطار).
  noCode,

  /// قُرئ رمزٌ **لكنّ محتواه ليس رقمَ ملفّ** (رابطٌ أو رمزٌ آخر).
  notFileCode,

  /// البايتاتُ ليست صورةً يمكن فكُّها.
  badImage,
}

/// نتيجةُ فكِّ الترميز.
class QrDecodeResult {
  const QrDecodeResult(this.outcome, {this.code, this.rawText});

  final QrDecodeOutcome outcome;

  /// رقمُ الملفِّ المطبَّع — غيرُ فارغٍ **فقط** عند [QrDecodeOutcome.ok].
  final String? code;

  /// نصُّ الرمز كما قُرئ — يُستعمل في الرسالة عند [notFileCode].
  ///
  /// ⚠️ ولا يُطبع خامّاً بطوله: رمزٌ غريبٌ قد يحمل نصّاً طويلاً أو مُربكاً،
  /// فتقتطعه الواجهةُ (انظر [rawPreview]).
  final String? rawText;

  /// مقتطفٌ آمنٌ من نصِّ الرمز للعرض (٤٠ محرفاً بحدٍّ أقصى).
  String get rawPreview {
    final t = (rawText ?? '').trim();
    if (t.isEmpty) return '';
    return t.length <= 40 ? t : '${t.substring(0, 40)}…';
  }
}

/// يفكُّ رمزَ QR من بايتاتِ صورةٍ (JPEG أو PNG) ويعيد **رقمَ ملفٍّ** مطبَّعاً.
///
/// 🔴 **لا ترمي أبداً**: ZXing يرمي `NotFoundException` حين لا يجد رمزاً —
/// وهي **الحالةُ الطبيعيّةُ** لكلِّ إطارٍ لا رمزَ فيه، لا خطأٌ استثنائيّ.
/// فتركُها تصعد يعني انفجارَ الشاشة على أوّلِ لقطةٍ فاشلة.
QrDecodeResult decodeFileCodeFromImageBytes(Uint8List bytes) {
  img.Image? decoded;
  try {
    decoded = img.decodeImage(bytes);
  } catch (_) {
    return const QrDecodeResult(QrDecodeOutcome.badImage);
  }
  if (decoded == null) {
    return const QrDecodeResult(QrDecodeOutcome.badImage);
  }

  final prepared = _shrink(decoded);
  // اقرأ الإطار الأوسط أولاً كي يطابق منطقة التوجيه ويقلّل اختيار رمز
  // جانبي، ثم جرّب الإطار كاملاً كاحتياط.
  return _decodeSourceCandidates(RGBLuminanceSource(
    prepared.width,
    prepared.height,
    prepared
        .convert(numChannels: 4)
        .getBytes(order: img.ChannelOrder.abgr)
        .buffer
        .asInt32List(),
  ));
}

/// يفك رمز QR مباشرةً من مستوى الإضاءة في CameraImage؛ لا ينشئ ملف صورة.
/// YUV420 يستخدم مستوى Y وBGRA يحسب الإضاءة من القنوات الملونة.
QrDecodeResult decodeFileCodeFromLuminancePlane(
  Uint8List bytes, {
  required int width,
  required int height,
  required int bytesPerRow,
  int? bytesPerPixel,
  bool bgra8888 = false,
}) {
  if (width <= 0 || height <= 0 || width * height > 4 * 1024 * 1024) {
    return const QrDecodeResult(QrDecodeOutcome.badImage);
  }
  final stride = bgra8888 ? 4 : (bytesPerPixel ?? 1);
  // كثيرٌ من CameraImage planes لا يتضمن padding للصف الأخير؛ يكفي وجود
  // آخر بكسل مقروء لا rowStride*height حرفياً.
  final minimumBytes = (height - 1) * bytesPerRow + width * stride;
  if (stride <= 0 || bytesPerRow < width * stride ||
      bytes.length < minimumBytes) {
    return const QrDecodeResult(QrDecodeOutcome.badImage);
  }
  final luminance = Int8List(width * height);
  for (var y = 0; y < height; y++) {
    final row = y * bytesPerRow;
    final output = y * width;
    for (var x = 0; x < width; x++) {
      final offset = row + x * stride;
      if (bgra8888) {
        final b = bytes[offset];
        final g = bytes[offset + 1];
        final r = bytes[offset + 2];
        luminance[output + x] = ((r * 299 + g * 587 + b * 114) ~/ 1000);
      } else {
        luminance[output + x] = bytes[offset];
      }
    }
  }
  LuminanceSource source = _PackedLuminanceSource(luminance, width, height);
  for (var rotation = 0; rotation < 4; rotation++) {
    final result = _decodeSourceCandidates(source);
    if (result.outcome != QrDecodeOutcome.noCode) return result;
    source = source.rotateCounterClockwise();
  }
  return const QrDecodeResult(QrDecodeOutcome.noCode);
}

QrDecodeResult _decodeSourceCandidates(LuminanceSource source) {
  final shortest = source.width < source.height ? source.width : source.height;
  final side = (shortest * 0.7).round();
  final candidates = <LuminanceSource>[
    if (side >= 40 && source.isCropSupported)
      source.crop((source.width - side) ~/ 2, (source.height - side) ~/ 2,
          side, side),
    source,
  ];
  for (final candidate in candidates) {
    final text = _tryDecodeSource(candidate);
    if (text == null) continue;
    final code = normalizeFileCode(text);
    if (code != null) {
      return QrDecodeResult(QrDecodeOutcome.ok, code: code, rawText: text);
    }
    return QrDecodeResult(QrDecodeOutcome.notFileCode, rawText: text);
  }
  return const QrDecodeResult(QrDecodeOutcome.noCode);
}

/// يصغّر الصورةَ إلى [_maxEdge] على الضلع الأطول (ولا يكبّر الصغيرةَ).
img.Image _shrink(img.Image src) {
  final longest = src.width > src.height ? src.width : src.height;
  if (longest <= _maxEdge) return src;
  return src.width >= src.height
      ? img.copyResize(src, width: _maxEdge)
      : img.copyResize(src, height: _maxEdge);
}

String? _tryDecodeSource(LuminanceSource source) {
  try {
    final result =
        QRCodeReader().decode(BinaryBitmap(GlobalHistogramBinarizer(source)));
    final text = result.text.trim();
    return text.isEmpty ? null : text;
  } catch (_) {
    return null; // لا رمزٍ في الإطار الحالي حالةٌ طبيعية في المسح الحي.
  }
}

/// مستوى إضاءة مع قصّ/دوران صريحين؛ CameraImage لا يحمل توجيه QR جاهزاً.
class _PackedLuminanceSource extends LuminanceSource {
  _PackedLuminanceSource(this._data, super.width, super.height);

  final Int8List _data;

  @override
  Int8List getRow(int y, Int8List? row) {
    if (y < 0 || y >= height) throw RangeError.index(y, this, 'y');
    final output = row == null || row.length < width ? Int8List(width) : row;
    output.setRange(0, width, _data, y * width);
    return output;
  }

  @override
  Int8List getMatrix() => _data;

  @override
  bool get isCropSupported => true;

  @override
  LuminanceSource crop(int left, int top, int width, int height) {
    if (left < 0 || top < 0 || left + width > this.width ||
        top + height > this.height || width <= 0 || height <= 0) {
      throw ArgumentError('Crop rectangle does not fit within image data.');
    }
    final cropped = Int8List(width * height);
    for (var y = 0; y < height; y++) {
      cropped.setRange(y * width, (y + 1) * width, _data,
          (top + y) * this.width + left);
    }
    return _PackedLuminanceSource(cropped, width, height);
  }

  @override
  bool get isRotateSupported => true;

  @override
  LuminanceSource rotateCounterClockwise() {
    final rotated = Int8List(width * height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final newX = y;
        final newY = width - 1 - x;
        rotated[newY * height + newX] = _data[y * width + x];
      }
    }
    return _PackedLuminanceSource(rotated, height, width);
  }
}
/// رسالةٌ للمستخدم **بمخرجٍ** لكلِّ سببِ فشل.
///
/// 🔴 ولا حالةَ تقول «فشل المسح» وتسكت: المستخدمُ يحتاج أن يعرف **ما يفعل**
/// الآن — يُقرّب الكاميرا؟ أم البطاقةُ خاطئة؟ أم يكتب الرقمَ بيده؟
String qrDecodeMessage(QrDecodeResult r) {
  switch (r.outcome) {
    case QrDecodeOutcome.ok:
      return 'الرقم ${r.code}';
    case QrDecodeOutcome.noCode:
      return 'لم أتمكن من قراءة الرمز — قرّب الكاميرا واجعل الرمز داخل '
          'الإطار في ضوء كافٍ، أو اكتب الرقم بيدك';
    case QrDecodeOutcome.notFileCode:
      return 'هذا الرمز ليس رقم ملف من التطبيق'
          '${r.rawPreview.isEmpty ? '' : ' (${r.rawPreview})'} — '
          'تأكد أنك تمسح بطاقة المريض، أو اكتب الرقم بيدك';
    case QrDecodeOutcome.badImage:
      return 'تعذّر قراءة الصورة — أعد المحاولة، أو اكتب الرقم بيدك';
  }
}
