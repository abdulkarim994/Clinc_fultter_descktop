/// ============================================================================
///  م386 — بروتوكولاتُ الطابعات الحراريّة الصغيرة: **مُرمِّزٌ نقيٌّ يُختبر**
/// ============================================================================
///
///  مطلبُ المالك: «أكمل مرحلةَ الطباعة المباشرة **واجعله متوافقاً مع أنواعٍ
///  كثيرةٍ من الطابعات الصغيرة والمنتشرة**».
///
///  ## 🔴 الحقيقةُ التي تحدّد التصميمَ كلَّه
///
///  «الطابعةُ الحراريّةُ الصغيرة» **ليست جهازاً واحداً** — بل ثلاثُ عائلاتٍ
///  لا تفهم بعضَها، تُباع كلُّها بالشكل نفسِه وبأسماءٍ تسويقيةٍ متبادلة:
///
///   ① **ESC/POS** — مواصفةٌ منشورةٌ (Epson) وهي **الأوسعُ انتشاراً**:
///      معظمُ طابعاتِ الفواتير 58مم و80مم، وكثيرٌ من المحمولة.
///   ② **بروتوكولُ «القطّة» الخاصّ** — GB01/GB02/MX05/MX06/YT01 وما شابهها
///      (وهي فئةُ طابعةِ المالك): إطارٌ خاصٌّ بـCRC8 لا علاقةَ له بـESC/POS.
///   ③ بلوتوثٌ كلاسيكيٌّ SPP — نقلٌ مختلفٌ (لا BLE)، وحمولتُه عادةً ESC/POS.
///
///  🔴 **والاسمُ التجاريُّ لا يحدّد العائلة**: «C9» و«Mini Pocket Printer»
///  أسماءُ قوائمِ بيعٍ لا معرّفاتٌ يقرؤها التطبيق. والحاسمُ هو **الاسمُ الذي
///  تُعلنه الطابعةُ في البلوتوث** — انظر [detectPrinterFamily].
///
///  ## ولماذا مِلفٌّ نقيٌّ منفصلٌ عن النقل
///
///  النقلُ (BLE/SPP) **لا يُختبر في بيئة التطوير** — لا عتادَ ولا مكدَّسَ
///  بلوتوث. أمّا **ترميزُ البايتات** فهو موضعُ الخطأ الحقيقيّ: بايتُ طولٍ
///  مقلوبُ الترتيب أو CRC خاطئ أو ترتيبُ بتّاتٍ معكوسٌ يُخرج ورقاً أسودَ
///  أو فارغاً — ولا رسالةَ خطأٍ تقول السبب.
///
///  ⇒ كلُّ الترميزِ هنا **دالّاتٌ نقيّةٌ** تُختبر بايتاً ببايت.
///
///  ⚠️ **وحدٌّ صادقٌ لا أتجاوزه**: صحّةُ البايتات **ليست** تحقّقاً على عتاد.
///  ESC/POS من مواصفةٍ منشورة، وبروتوكولُ «القطّة» من هندسةٍ عكسيّةٍ عامّة.
///  ولم تُجرَّب أيُّ طابعةٍ حقيقية — **تحقّقٌ عند المالك**.
library;

import 'dart:typed_data';

import '../patients/file_code_label.dart' show ThermalRaster;

/// عائلاتُ البروتوكولات المدعومة.
enum PrinterFamily {
  /// ESC/POS — المواصفةُ المنشورةُ الأوسعُ انتشاراً.
  escPos,

  /// بروتوكولُ «القطّة» الخاصّ (GB01/GB02/MX05/MX06/YT01…).
  catBle,

  /// 🔴 غيرُ معروفة — **ولا يُخمَّن**.
  ///
  /// إرسالُ بايتاتِ عائلةٍ إلى طابعةِ عائلةٍ أخرى لا يُعطي خطأً مهذّباً: قد
  /// تُخرج **رولَ ورقٍ كاملاً أسودَ** أو تُعلَّق حتى تُطفأ. فالتخمينُ هنا
  /// أغلى من الامتناع، والمخرجُ الصحيحُ هو المشاركةُ/طباعةُ النظام.
  unknown,
}

/// أعرضُ عرضٍ شائعٍ بالنقاط: 58مم ⇒ 384 · 80مم ⇒ 576.
const int kDots58mm = 384;
const int kDots80mm = 576;

// ══════════════════════════════════════════════════════════════════════════
//  كشفُ العائلة من الاسم المُعلَن
// ══════════════════════════════════════════════════════════════════════════

/// أسماءٌ (أو بادئاتٌ) تُعلنها طابعاتُ عائلةِ «القطّة» في البلوتوث.
///
/// مأخوذةٌ من الأسماء الشائعةِ لهذه الفئة. والمطابقةُ **بالاحتواء بعد
/// التطبيع** لأنّ المصانعَ تُلحق لاحقاتٍ (`GB02-1A2B`).
const List<String> kCatBleNames = [
  'GB01', 'GB02', 'GB03', 'GT01',
  'MX05', 'MX06', 'MX08', 'MX09', 'MX10',
  'YT01', 'AI01', 'GN01',
  'PERIPAGE', 'PAPERANG',
];

/// أسماءٌ تُعلنها طابعاتُ ESC/POS الشائعة.
const List<String> kEscPosNames = [
  'PRINTER', 'POS', 'BLUETOOTH PRINTER', 'THERMAL',
  'MTP', 'MPT', 'ZJ-', 'XP-', 'GP-', 'RPP', 'HM-A', 'PT-2',
  'SPP-R', 'BT-', 'JX-', 'QR20', 'PANDA',
];

/// يكشف عائلةَ البروتوكول من **الاسمِ الذي تُعلنه الطابعةُ في البلوتوث**.
///
/// 🔴 **ولا يُخمَّن عند الشكّ**: يُعاد [PrinterFamily.unknown] فيُعرض على
/// المستخدمِ اختيارٌ صريحٌ بدل إرسالِ بايتاتٍ قد تُتلف رولَ ورقٍ كاملاً.
///
/// و«القطّة» تُفحص **أوّلاً** لأنّ بعض أسمائها تحوي كلمةً عامّةً قد يطابقها
/// جدولُ ESC/POS (مثل `PeriPage` لا يحوي شيئاً، لكن `GN01 Printer` يحوي
/// `PRINTER`) — والخاصُّ يسبق العامَّ دائماً وإلا صُنّف خطأً.
PrinterFamily detectPrinterFamily(String? advertisedName) {
  final n = (advertisedName ?? '').toUpperCase().replaceAll('_', '-').trim();
  if (n.isEmpty) return PrinterFamily.unknown;
  for (final k in kCatBleNames) {
    if (n.contains(k)) return PrinterFamily.catBle;
  }
  for (final k in kEscPosNames) {
    if (n.contains(k)) return PrinterFamily.escPos;
  }
  return PrinterFamily.unknown;
}

/// شرحٌ للمستخدم عن العائلة المكتشفة — **بمخرجٍ في كلِّ حالة**.
String printerFamilyMessage(PrinterFamily f, String name) {
  switch (f) {
    case PrinterFamily.escPos:
      return 'الطابعة «$name» من النوع الشائع (ESC/POS) — الطباعة المباشرة '
          'مدعومة';
    case PrinterFamily.catBle:
      return 'الطابعة «$name» من نوع الطابعات الصغيرة الخاصة — الطباعة '
          'المباشرة مدعومة';
    case PrinterFamily.unknown:
      return 'لم أتعرّف على نوع الطابعة «$name». يمكنك تحديد النوع بنفسك، '
          'أو استخدام «مشاركة إلى تطبيق الطابعة» أو «طباعة النظام» — '
          'وكلاهما يعمل مع أي طابعة';
  }
}

// ══════════════════════════════════════════════════════════════════════════
//  أدواتٌ مشتركة
// ══════════════════════════════════════════════════════════════════════════

/// يعكس ترتيبَ بتّاتِ بايت (MSB ⇄ LSB).
///
/// 🔴 لازمٌ لا تحسين: [ThermalRaster] يخزّن **الأعلى قيمةً أوّلاً** (وهو ما
/// يطلبه ESC/POS)، وبعضُ أجهزةِ عائلةِ «القطّة» تتوقّع العكس. وبايتٌ معكوسُ
/// البتّات يُخرج رمزاً **مرآةً غيرَ مقروء** — لا خطأً يُعلَن.
int reverseBits(int b) {
  var v = b & 0xFF;
  v = ((v & 0xF0) >> 4) | ((v & 0x0F) << 4);
  v = ((v & 0xCC) >> 2) | ((v & 0x33) << 2);
  v = ((v & 0xAA) >> 1) | ((v & 0x55) << 1);
  return v;
}

/// CRC8 بمُقسِّمِ `0x07` — الذي تستعمله عائلةُ «القطّة».
int crc8(List<int> data) {
  var crc = 0;
  for (final byte in data) {
    crc ^= byte & 0xFF;
    for (var i = 0; i < 8; i++) {
      crc = (crc & 0x80) != 0 ? ((crc << 1) ^ 0x07) & 0xFF : (crc << 1) & 0xFF;
    }
  }
  return crc & 0xFF;
}

// ══════════════════════════════════════════════════════════════════════════
//  ESC/POS
// ══════════════════════════════════════════════════════════════════════════

/// أقصى عددِ صفوفٍ في أمرِ رسمٍ واحد.
///
/// 🔴 التقسيمُ إلى شرائحَ **ضرورةٌ لا تحسين**: كثيرٌ من الطابعات الرخيصةِ
/// ذاكرتُها صغيرةٌ جداً، فأمرٌ واحدٌ بمئاتِ الصفوف يُفقدها بعضَ الصفوف أو
/// يُعلّقها. و255 حدٌّ متحفّظٌ يمرّ على الجميع.
const int kEscPosBandRows = 255;

/// يُرمِّز [raster] بأوامرِ ESC/POS جاهزةً للإرسال.
///
/// ## الأوامرُ المستعملةُ ولماذا هي بالضبط
///
///  * `ESC @` (`1B 40`) — **تصفيرٌ ابتدائيّ**. بلا هذا ترث الطابعةُ حالةَ
///    مهمّةٍ سابقةٍ (كثافةٌ أو محاذاةٌ) فيخرج المطبوعُ مختلفاً بين مرّةٍ
///    وأخرى بلا سببٍ ظاهر.
///  * `GS v 0` (`1D 76 30`) — رسمُ صورةٍ نقطيّةٍ، وهو أوسعُ أمرٍ مدعوم.
///    وبعده: النمطُ · عرضُ الصفِّ **بالبايتات** (بايتان، الأدنى أوّلاً) ·
///    عددُ الصفوف (بايتان، الأدنى أوّلاً) · ثمّ البايتات.
///  * `ESC d n` (`1B 64 n`) — تقديمُ الورق **بعد** الطباعة، وإلا بقيت
///    اللاصقةُ داخلَ الطابعة فلا تُقتطع.
///
/// 🔴 **وترتيبُ بايتَي الطول هو أكثرُ ما يُخطأ فيه**: مقلوباً تطبع الطابعةُ
/// عرضاً خاطئاً فيخرج ورقٌ أسودُ أو مشوَّه. ويحرسه اختبارٌ ببايتاتٍ محسوبةٍ
/// يدوياً.
Uint8List encodeEscPos(ThermalRaster raster, {int feedLines = 3}) {
  final out = BytesBuilder(copy: false);
  out.add(const [0x1B, 0x40]); // ESC @ — تصفير

  final bpr = raster.bytesPerRow;
  var row = 0;
  while (row < raster.heightDots) {
    final rows = (raster.heightDots - row) < kEscPosBandRows
        ? raster.heightDots - row
        : kEscPosBandRows;

    out.add([
      0x1D, 0x76, 0x30, // GS v 0
      0x00, // النمطُ العاديّ (بلا مضاعفةِ حجم)
      bpr & 0xFF, (bpr >> 8) & 0xFF, // العرضُ بالبايتات — الأدنى أوّلاً
      rows & 0xFF, (rows >> 8) & 0xFF, // عددُ الصفوف — الأدنى أوّلاً
    ]);
    out.add(Uint8List.sublistView(
      raster.bits,
      row * bpr,
      (row + rows) * bpr,
    ));
    row += rows;
  }

  if (feedLines > 0) {
    out.add([0x1B, 0x64, feedLines & 0xFF]); // ESC d n
  }
  return out.toBytes();
}

// ══════════════════════════════════════════════════════════════════════════
//  عائلةُ «القطّة» (BLE خاصّ)
// ══════════════════════════════════════════════════════════════════════════

/// أوامرُ عائلةِ «القطّة» المستعملة.
const int _catCmdLattice = 0xA6;
const int _catCmdSetQuality = 0xA4;
const int _catCmdDrawBitmap = 0xA2;
const int _catCmdFeedPaper = 0xA1;
const int _catCmdSetEnergy = 0xAF;

/// يبني إطارَ أمرٍ واحدٍ بصيغةِ عائلةِ «القطّة».
///
/// الإطار: `51 78 <cmd> 00 <lenL> <lenH> <payload…> <crc8> FF`
///
/// 🔴 و`crc8` يُحسب على **الحمولة وحدَها** لا على الإطار — وحسابُه على
/// الإطار كلِّه يجعل الطابعةَ تُهمل كلَّ أمرٍ بصمتٍ تامّ: لا طباعةَ ولا خطأ.
Uint8List catFrame(int cmd, List<int> payload) {
  final len = payload.length;
  final b = BytesBuilder(copy: false);
  b.add([0x51, 0x78, cmd & 0xFF, 0x00, len & 0xFF, (len >> 8) & 0xFF]);
  b.add(payload);
  b.add([crc8(payload), 0xFF]);
  return b.toBytes();
}

/// يُرمِّز [raster] بأوامرِ عائلةِ «القطّة».
///
/// 🔴 **وبتّاتُ كلِّ بايتٍ تُعكس**: هذه العائلةُ تتوقّع الأدنى قيمةً أوّلاً،
/// و[ThermalRaster] يخزّن الأعلى أوّلاً (لأنّ ESC/POS يطلبه). وبلا العكس
/// يخرج الرمزُ **مرآةً غيرَ مقروءةٍ للماسح** — ولا رسالةَ خطأٍ تقول ذلك.
///
/// و`energy` كثافةُ الحرق: القيمةُ الأعلى أوضحُ وأبطأُ وأسخنُ للرأس.
Uint8List encodeCatBle(
  ThermalRaster raster, {
  int energy = 0x2EE0,
  int feedDots = 40,
}) {
  final out = BytesBuilder(copy: false);
  // تهيئةٌ: شبكيّةُ البدء · الجودةُ · الكثافة.
  out.add(catFrame(_catCmdLattice, const [
    0xAA, 0x55, 0x17, 0x38, 0x44, 0x5F, 0x5F, 0x5F, 0x44, 0x38, 0x2C,
  ]));
  out.add(catFrame(_catCmdSetQuality, const [0x33]));
  out.add(catFrame(_catCmdSetEnergy, [energy & 0xFF, (energy >> 8) & 0xFF]));

  final bpr = raster.bytesPerRow;
  for (var row = 0; row < raster.heightDots; row++) {
    final line = <int>[
      for (var i = 0; i < bpr; i++) reverseBits(raster.bits[row * bpr + i]),
    ];
    out.add(catFrame(_catCmdDrawBitmap, line));
  }

  out.add(catFrame(_catCmdFeedPaper, [feedDots & 0xFF, (feedDots >> 8) & 0xFF]));
  // شبكيّةُ الإنهاء — بلا الإنهاءِ تبقى الطابعةُ في وضع الرسم فتُهمل الأمرَ
  // التالي أو تُخرج سطوراً سوداء.
  out.add(catFrame(_catCmdLattice, const [
    0xAA, 0x55, 0x17, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x17,
  ]));
  return out.toBytes();
}

// ══════════════════════════════════════════════════════════════════════════
//  المدخلُ الموحَّد
// ══════════════════════════════════════════════════════════════════════════

/// يُرمِّز [raster] بحسب [family].
///
/// 🔴 يعيد `null` عند [PrinterFamily.unknown] — **ولا يُخمَّن** (انظر تعليقَ
/// العائلة). والمستدعي يعرض المخرجَ: تحديدُ النوعِ يدوياً أو المشاركة.
Uint8List? encodeForFamily(PrinterFamily family, ThermalRaster raster) {
  switch (family) {
    case PrinterFamily.escPos:
      return encodeEscPos(raster);
    case PrinterFamily.catBle:
      return encodeCatBle(raster);
    case PrinterFamily.unknown:
      return null;
  }
}

/// حجمُ القطعةِ الواحدةِ للإرسال على BLE.
///
/// 🔴 وهو حدٌّ عمليٌّ لا اختيارٌ: أقصى حمولةٍ في كتابةِ BLE واحدةٍ صغيرةٌ
/// (20 بايتاً افتراضياً قبل التفاوض على MTU أكبر). وإرسالُ دفعةٍ أكبرَ
/// يُقطَّع صامتاً أو يُهمَل ⇒ صورةٌ ناقصةٌ بلا أيِّ رسالة.
const int kBleChunkBytes = 20;

/// يقسّم [data] إلى قطعٍ بحجم [chunk] — جاهزةً للإرسال المتتالي.
List<Uint8List> chunkForBle(Uint8List data, {int chunk = kBleChunkBytes}) {
  if (chunk <= 0) return [data];
  final out = <Uint8List>[];
  for (var i = 0; i < data.length; i += chunk) {
    final end = (i + chunk) > data.length ? data.length : i + chunk;
    out.add(Uint8List.sublistView(data, i, end));
  }
  return out;
}
