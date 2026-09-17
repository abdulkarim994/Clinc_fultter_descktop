/// ============================================================================
///  م386 — نقلُ الطابعة الحراريّة: عقدٌ نقيٌّ ومنظِّمٌ يُختبر
/// ============================================================================
///
///  ## لماذا عقدٌ منفصلٌ عن أيِّ حزمةِ بلوتوث
///
///  البلوتوثُ **لا يُختبر في بيئة التطوير** — لا عتادَ ولا مكدَّس. فلو سكن
///  منطقُ الإرسال داخل كودِ الحزمة لصار البندُ كلُّه «غيرَ مُختبَر».
///
///  والمنطقُ هنا ليس تفصيلاً: **ترتيبُ الأوامرِ وتقسيمُ القطعِ والمهلُ
///  ورسائلُ الفشل** هي ما يحدّد أن تخرج لاصقةٌ سليمةٌ أو ورقةٌ نصفُ مطبوعةٍ
///  بلا خبر. ⇒ يُفصل العقدُ، ويُختبر المنظِّمُ بنقلٍ مزيَّفٍ يسجّل ما وصله.
///
///  🔴 **وأخطرُ ما يُحرَس هنا: مطبوعٌ ناقصٌ يُعلَن نجاحاً.** BLE يكتب قطعاً
///  صغيرةً متتالية؛ فلو انقطع الاتصالُ في القطعةِ العاشرةِ من ثلاثين وقيل
///  «تمّت الطباعة» لبقيت في يد المالك **بطاقةٌ نصفُ رمزٍ** يقرؤها الماسحُ
///  خطأً أو لا يقرؤها — وهو أسوأُ من فشلٍ صريح.
library;

import 'dart:async';
import 'dart:typed_data';

import '../patients/file_code_label.dart' show ThermalRaster;
import 'thermal_protocol.dart';

/// جهازٌ مكتشَفٌ — ما يعرضه التطبيقُ على المستخدم ليختار.
class ThermalDevice {
  const ThermalDevice({
    required this.id,
    required this.name,
    this.rssi,
  });

  /// معرّفُ الجهاز عند طبقةِ النقل (عنوانٌ أو UUID).
  final String id;

  /// 🔴 **الاسمُ المُعلَنُ في البلوتوث** — وهو المصدرُ الوحيدُ الموثوقُ
  /// لكشفِ عائلةِ البروتوكول (الاسمُ التجاريُّ على العلبة لا يفيد).
  final String name;

  /// قوّةُ الإشارة — تُرتَّب بها القائمةُ فالأقربُ أوّلاً.
  final int? rssi;

  /// العائلةُ المستنتَجةُ من الاسم.
  PrinterFamily get family => detectPrinterFamily(name);
}

/// عقدُ النقلِ إلى طابعةٍ حراريّة.
///
/// ⚠️ **لا يُنفَّذ في بيئة التطوير** — يُنفَّذ على الجهاز بحزمةِ بلوتوث،
/// ويُنفَّذ في الاختبار بمزيَّفٍ يسجّل البايتات.
abstract interface class ThermalTransport {
  /// هل النقلُ متاحٌ على هذه المنصّة أصلاً؟
  ///
  /// 🔴 لازمٌ لا تحسين: تطبيقُ المكتب يعمل على ويندوز حيث قد لا يوجد بلوتوثٌ
  /// منخفضُ الطاقة. و«زرٌّ يُضغط فلا يحدث شيء» ممنوعٌ بقاعدةِ المشروع ⇒
  /// يُخفى الزرُّ أو يُشرح سببُ تعطيله.
  bool get isSupported;

  /// يبحث عن الأجهزة القريبةَ حتى [timeout].
  Future<List<ThermalDevice>> scan({Duration timeout});

  /// م426 — الأجهزة **المقترنة/المعروفة** فقط (لا كلّ ما حولك). يميّزها
  /// الإعداداتُ لاختيار الطابعة: فالبحثُ الحرّ يُظهر سماعاتٍ وتلفازاتٍ
  /// وأجهزةَ الجيران، بينما المقترنةُ هي ما سبق أن وثق به الجهازُ فعلاً.
  /// الافتراضي فارغٌ — التنفيذُ الحقيقيّ يملؤه من مكدَّس البلوتوث.
  Future<List<ThermalDevice>> bondedDevices() => Future.value(const []);

  /// يفتح اتصالاً بجهازٍ ويُرجع دالّةَ كتابةٍ وقطعِ اتصال.
  Future<ThermalLink> connect(String deviceId, {Duration timeout});
}

/// اتصالٌ مفتوحٌ بطابعة.
abstract interface class ThermalLink {
  /// يكتب قطعةً واحدة. **يرمي** عند الفشل (ولا يصمت).
  Future<void> write(Uint8List chunk);

  /// يقطع الاتصال — يُنادى دائماً في `finally`.
  Future<void> close();
}

/// نتيجةُ محاولةِ طباعة.
enum PrintOutcome {
  /// أُرسلت كلُّ القطعِ بنجاح.
  sent,

  /// النقلُ غيرُ مدعومٍ على هذه المنصّة.
  unsupported,

  /// عائلةُ البروتوكول مجهولةٌ ⇒ **لا يُخمَّن**.
  unknownFamily,

  /// تعذّر الاتصالُ بالجهاز.
  connectFailed,

  /// 🔴 انقطع الإرسالُ في **منتصفِه** ⇒ مطبوعٌ ناقص.
  partial,
}

/// تقريرُ الطباعة.
class PrintReport {
  const PrintReport(
    this.outcome, {
    this.chunksSent = 0,
    this.chunksTotal = 0,
    this.deviceName = '',
  });

  final PrintOutcome outcome;
  final int chunksSent;
  final int chunksTotal;
  final String deviceName;

  bool get ok => outcome == PrintOutcome.sent;
}

/// 🔴 يُرسل [raster] إلى الطابعة — **والصدقُ في التقرير هو جوهرُ هذه الدالّة**.
///
/// ## ما تحرسه
///
///  ① **لا تخمينَ للبروتوكول**: عائلةٌ مجهولةٌ ⇒ [PrintOutcome.unknownFamily]
///     ولا بايتَ واحدٌ يُرسل. فبايتاتُ عائلةٍ إلى عائلةٍ أخرى قد تُخرج رولَ
///     ورقٍ أسودَ كاملاً أو تُعلّق الطابعةَ حتى تُطفأ.
///  ② **الانقطاعُ في المنتصفِ يُعلَن `partial` لا `sent`** — ومع عددِ ما
///     أُرسل من كم. فالمالكُ يعرف أنّ البطاقةَ في يده ناقصةٌ ويُعيد، بدل أن
///     يلصقها على ملفٍّ فلا تُقرأ يومَ يحتاجها.
///  ③ **الاتصالُ يُقطع دائماً** (`finally`) — فطابعةٌ محجوزةٌ باتصالٍ معلَّقٍ
///     لا تستجيب لمحاولةٍ ثانيةٍ حتى تُطفأ.
Future<PrintReport> printRaster({
  required ThermalTransport transport,
  required ThermalDevice device,
  required ThermalRaster raster,
  PrinterFamily? overrideFamily,
  Duration connectTimeout = const Duration(seconds: 12),
  Duration betweenChunks = const Duration(milliseconds: 8),
}) async {
  if (!transport.isSupported) {
    return PrintReport(PrintOutcome.unsupported, deviceName: device.name);
  }

  // العائلةُ: ما اختاره المستخدمُ صريحاً يسبق الكشفَ الآليّ — فهو يرى
  // العلبةَ ونحن نرى اسماً فقط.
  final family = overrideFamily ?? device.family;
  final bytes = encodeForFamily(family, raster);
  if (bytes == null) {
    return PrintReport(PrintOutcome.unknownFamily, deviceName: device.name);
  }

  final chunks = chunkForBle(bytes);

  ThermalLink? link;
  try {
    link = await transport.connect(device.id, timeout: connectTimeout);
  } catch (_) {
    return PrintReport(
      PrintOutcome.connectFailed,
      chunksTotal: chunks.length,
      deviceName: device.name,
    );
  }

  var sent = 0;
  try {
    for (final c in chunks) {
      await link.write(c);
      sent++;
      // مهلةٌ صغيرةٌ بين القطع: الطابعاتُ الرخيصةُ تُهمل الكتابةَ التالية
      // إن وصلت قبل أن تفرغ من الأولى — بلا أيِّ إشعار.
      if (betweenChunks > Duration.zero) await Future<void>.delayed(betweenChunks);
    }
  } catch (_) {
    return PrintReport(
      PrintOutcome.partial,
      chunksSent: sent,
      chunksTotal: chunks.length,
      deviceName: device.name,
    );
  } finally {
    try {
      await link.close();
    } catch (_) {
      /* الإغلاقُ أفضلُ جهدٍ — فشلُه لا يُغيّر نتيجةَ الطباعة */
    }
  }

  return PrintReport(
    PrintOutcome.sent,
    chunksSent: sent,
    chunksTotal: chunks.length,
    deviceName: device.name,
  );
}

/// رسالةٌ للمستخدم **بمخرجٍ** لكلِّ نتيجة.
///
/// 🔴 ولا حالةَ تقول «فشلت الطباعة» وتسكت: البدائلُ (المشاركةُ إلى تطبيق
/// الطابعة · طباعةُ النظام) **تعمل مع أيِّ طابعةٍ دائماً**، فذكرُها في كلِّ
/// فشلٍ يمنع الطريقَ المسدود.
String printReportMessage(PrintReport r) {
  switch (r.outcome) {
    case PrintOutcome.sent:
      return 'أُرسلت اللاصقة إلى «${r.deviceName}» — تأكّد من خروج الورق';
    case PrintOutcome.unsupported:
      return 'الطباعة المباشرة غير متاحة على هذا الجهاز — استخدم «مشاركة إلى '
          'تطبيق الطابعة» أو «طباعة النظام»';
    case PrintOutcome.unknownFamily:
      return 'لم أتعرّف على نوع «${r.deviceName}» فلم أرسل شيئاً — إرسال '
          'أوامر خاطئة قد يُخرج ورقاً أسود. حدّد النوع بنفسك، أو استخدم '
          'المشاركة أو طباعة النظام';
    case PrintOutcome.connectFailed:
      return 'تعذّر الاتصال بـ«${r.deviceName}» — تأكّد أنها مشغَّلة وقريبة '
          'وغير مرتبطة بتطبيق آخر، ثم أعد المحاولة. أو استخدم المشاركة';
    case PrintOutcome.partial:
      return 'انقطع الإرسال بعد ${r.chunksSent} من ${r.chunksTotal} — '
          '🔴 اللاصقة الخارجة ناقصة فلا تستخدمها. قرّب الطابعة وأعد '
          'المحاولة، أو استخدم المشاركة';
  }
}
