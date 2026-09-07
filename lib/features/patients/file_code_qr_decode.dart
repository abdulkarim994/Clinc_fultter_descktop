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

  // محاولتان بترتيبٍ **مقصودٍ ومقيس**: قلبُ الإطار أوّلاً، ثمّ الإطارُ كاملاً.
  //
  // 🔴 **ولماذا القلبُ أوّلاً — عطبٌ مقيسٌ لا نظرية**
  //
  //  قِيس بلوحٍ فيه **بطاقتان**: المقصودةُ في وسط الإطار وأخرى في الحاشية.
  //  فأعاد الفكُّ من الإطار الكامل **رقمَ بطاقةِ الحاشية** — أي فتحَ ملفَّ
  //  مريضٍ آخر. و`QRCodeReader` يقرأ **رمزاً واحداً** ولا يضمن أيَّها، فترتيبُ
  //  المحاولات هو ما يحدّد النتيجةَ فعلاً.
  //
  //  ومشهدُه واقعيٌّ تماماً: بطاقتان على مكتب الاستقبال. والنتيجةُ أسوأُ ما
  //  يمكن — لا رسالةَ خطأٍ ولا شكّ، بل **ملفٌّ خاطئٌ يُفتح بثقة**.
  //
  //  ⇒ يُجرَّب أوّلاً ما **داخلَ إطارِ التوجيه** الذي يراه المستخدمُ على
  //  الشاشة (٧٠٪ من الضلع الأقصر — والنسبةُ نفسُها هناك حرفياً). فالوعدُ
  //  البصريُّ «ضع الرمزَ هنا» يصير وعداً منطقياً محروساً.
  //
  //  والإطارُ الكاملُ يبقى **احتياطاً**: بطاقةٌ خارجَ المربّعِ قليلاً تُقرأ
  //  ولا يُطلب من المستخدم تكرارُ المحاولة بلا سبب.
  //
  // ⚠️ **وتصحيحُ ادّعاءٍ**: كان هذا الموضعُ يبرّر القصَّ بأنّ
  //  `GlobalHistogramBinarizer` يحسب حدَّ السواد من الصورة كلِّها فتُفسده
  //  خلفيةٌ داكنة. والقياسُ **كذّب ذلك**: بطاقةٌ على خلفيةٍ سوداءَ بأربعة
  //  أضعافِ مقاسها قُرئت من الإطار الكامل بلا قصّ. وما يفشل فعلاً عند
  //  التأطير الواسعِ جداً هو **الدقّةُ** (الرمزُ يصير أصغرَ من ثلاثة بكسلاتٍ
  //  للوحدة بعد التصغير) — وذاك لا يُصلحه قصٌّ بل تقريبُ الكاميرا.
  for (final candidate in [_centerCrop(prepared), prepared]) {
    final text = _tryDecode(candidate);
    if (text == null) continue;
    final code = normalizeFileCode(text);
    if (code != null) {
      return QrDecodeResult(QrDecodeOutcome.ok, code: code, rawText: text);
    }
    // رمزٌ قُرئ لكنّه ليس رقمَ ملفّ ⇒ لا فائدةَ من محاولةٍ أخرى: المحتوى
    // نفسُه خاطئٌ لا الصورة.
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

/// يقصّ المربّعَ الأوسطَ (٧٠٪ من الضلع الأقصر) — مطابقٌ لإطارِ التوجيه.
img.Image _centerCrop(img.Image src) {
  final shortest = src.width < src.height ? src.width : src.height;
  final side = (shortest * 0.7).round();
  if (side < 40) return src; // أصغرُ من أن يُقصّ
  return img.copyCrop(
    src,
    x: (src.width - side) ~/ 2,
    y: (src.height - side) ~/ 2,
    width: side,
    height: side,
  );
}

/// محاولةُ فكٍّ واحدة — تعيد نصَّ الرمز أو `null`.
String? _tryDecode(img.Image image) {
  try {
    final LuminanceSource source = RGBLuminanceSource(
      image.width,
      image.height,
      image
          .convert(numChannels: 4)
          .getBytes(order: img.ChannelOrder.abgr)
          .buffer
          .asInt32List(),
    );
    final result =
        QRCodeReader().decode(BinaryBitmap(GlobalHistogramBinarizer(source)));
    final t = result.text.trim();
    return t.isEmpty ? null : t;
  } catch (_) {
    // `NotFoundException` وأخواتُها = «لا رمزَ هنا»، وهي الحالةُ الطبيعيّة.
    return null;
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
