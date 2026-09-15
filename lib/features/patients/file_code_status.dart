/// م414 — نموذج حالة رقم الملف الموحّد: مصدرٌ واحد للحقيقة.
///
/// الجذر الذي يعالجه: «بلا رقم» كان `trim().isEmpty` في شاشة الإعدادات،
/// بينما العرض يتطلب `normalizeFileCode` صالحاً، والتوليد يقرأ NULL/`''`.
/// فوقعت المسافات والأرقام القديمة بين التعريفات: الإعدادات تقول «مرقّم»
/// والعرض يخفيه. هنا تعريفٌ واحدٌ تشترك فيه كل الأسطح.
library;

import '../../core/file_code.dart' show normalizeFileCode;

/// حالة رقم ملف واحد — ثلاث حالات لا تلتبس:
enum FileCodeState {
  /// فارغٌ صرف: NULL أو '' أو مسافاتٌ/علاماتُ تحكم فقط. يُرقَّم عند الطلب.
  empty,

  /// رقم ملف صالح حسب قواعد التطبيق (normalizeFileCode يقبله).
  valid,

  /// 🔴 غير فارغٍ لكنه ليس رقم ملف صالحاً (قديم/ملتبس). يُحفظ ويُعرض
  /// للمراجعة — لا يُحسب فارغاً فيُرقَّم فوقه، ولا صالحاً فيُحسب مرقّماً.
  legacy,
}

/// يصنّف قيمة `file_code` خام. التعريف الوحيد — لا نسخة ثانية في سطحٍ آخر.
FileCodeState classifyFileCode(Object? raw) {
  final s = '${raw ?? ''}'.trim();
  if (s.isEmpty) return FileCodeState.empty;
  return normalizeFileCode(s) != null
      ? FileCodeState.valid
      : FileCodeState.legacy;
}

/// حصيلة تصنيف قائمة صفوف — تفرّق الحالات الثلاث.
typedef FileCodeTally = ({int valid, int empty, int legacy});

FileCodeTally tallyFileCodes(List<Map<String, Object?>> rows) {
  var valid = 0, empty = 0, legacy = 0;
  for (final r in rows) {
    switch (classifyFileCode(r['file_code'])) {
      case FileCodeState.valid:
        valid++;
      case FileCodeState.empty:
        empty++;
      case FileCodeState.legacy:
        legacy++;
    }
  }
  return (valid: valid, empty: empty, legacy: legacy);
}

/// نوع تقرير الإعدادات — لا «صفر» مبهماً:
enum FileCodeReportKind {
  /// يجري القياس.
  loading,

  /// نجح القياس — والحصيلة حاضرة حتى لو كلُّ الملفات مرقّمة.
  data,

  /// 🔴 تعذّرت القراءة — حالةٌ معلنة، لا «كل الملفات لها أرقام» كاذبة.
  error,
}

/// تقرير حالة أرقام الملفات لشاشة الإعدادات.
typedef FileCodeReport = ({FileCodeReportKind kind, FileCodeTally? tally});

/// يبني التقرير من صفوفٍ أو من فشل قراءة. `failWith` للاختبار: يحاكي
/// استثناء القراءة ليثبت أنّ الحالة المعلنة error لا صفر.
FileCodeReport fileCodeReport({
  List<Map<String, Object?>>? rows,
  bool failWith = false,
}) {
  if (failWith) {
    return (kind: FileCodeReportKind.error, tally: null);
  }
  final list = rows ?? const <Map<String, Object?>>[];
  return (kind: FileCodeReportKind.data, tally: tallyFileCodes(list));
}
