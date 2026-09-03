/// م331 — رفعُ أخطاء العميل إلى الخادم (نظيرُ `audit_push.dart` حرفاً).
///
/// 🔴 **الملفُّ هو الطابور**: `recordError` يعمل **قبل أن تُفتح القاعدة**
/// (فشلُ الإقلاع نفسُه)، فلا يصحّ أن يكون الطابورُ جدولاً. يُقرأ `errors.log`
/// (≤64 ك.ب) ويُحلَّل، وتُرسَل المُدخلاتُ الأحدثُ من علامةٍ في `sync_meta`،
/// والخادمُ يتجاهل المكرّرَ بالمعرّف — فقصُّ الملفِّ أو ضياعُ العلامة لا
/// يُكرّران شيئاً ولا يُفقدان شيئاً.
///
/// وكلُّ ما يُرفع **منقّىً أصلاً**: `recordError` يمرّر السياقَ والرسالةَ
/// على `redactPhi` قبل الكتابة على القرص.
library;

/// سقفُ ما يُرفع لكلِّ جهازٍ في اليوم — انهيارٌ متكرّرٌ لا يُغرق القاعدة.
const int kErrorDailyCap = 20;

/// أقصى ما يُرسَل في دفعةٍ واحدة (نظيرُ `kAuditBatch`).
const int kErrorBatch = 50;

/// مُدخلةُ خطأٍ محلَّلةٌ من `errors.log`.
class ErrorEntry {
  ErrorEntry({
    required this.at,
    required this.type,
    required this.context,
    required this.message,
    required this.stack,
  });

  final DateTime at;
  final String type;
  final String context;
  final String message;
  final String stack;

  /// معرّفٌ **ثابتٌ** لنفس المُدخلة عبر التشغيلات — شرطُ تجاهلِ المكرّر
  /// على الخادم. (تجزئةُ FNV-1a صريحةٌ لا `hashCode` غيرُ المضمون.)
  String get id => throw UnimplementedError('م331');
}

/// يحلّل نصَّ `errors.log` إلى مُدخلات. لا يرمي على نصٍّ مشوّهٍ أو مقصوص.
List<ErrorEntry> parseErrorLog(String text) => throw UnimplementedError('م331');

/// حمولةُ الرفع لمُدخلةٍ واحدة.
Map<String, Object?> uploadPayload(
  ErrorEntry e, {
  required String deviceId,
  required String version,
  required String platform,
}) => throw UnimplementedError('م331');

/// مفتاحُ الإبلاغ: **الغيابُ تشغيل** (تجربةٌ بلا إبلاغٍ عمياء)، و`false`
/// مخرجُ طوارئٍ فوريٌّ بلا تحديثِ نسخة، وأيُّ نوعٍ آخرَ ⇒ إطفاء (م288).
bool errorReportingEnabled(Map<String, Object?> config) =>
    throw UnimplementedError('م331');

/// ناقلُ الأخطاء — يُنفَّذ في `supabase_transport.dart`.
abstract interface class ErrorTransport {
  Future<int> pushClientErrors(List<Map<String, Object?>> rows);
}

/// يرفع دفعةً بعد كلِّ مزامنةٍ ناجحة — نفسُ تركيب `AuditPusher`.
class ErrorPusher {
  ErrorPusher({
    required this.logText,
    required this.transportOf,
    required this.markerOf,
    required this.saveMarker,
    required this.deviceId,
    required this.version,
    required this.platform,
    required this.enabled,
  });

  final String Function() logText;
  final ErrorTransport? Function() transportOf;
  final String Function() markerOf;
  final void Function(String) saveMarker;
  final String deviceId;
  final String version;
  final String platform;
  final bool Function() enabled;

  int lastPushed = 0;

  void onEngineStatus(Object status) => throw UnimplementedError('م331');

  Future<int> pushOnce() => throw UnimplementedError('م331');
}
