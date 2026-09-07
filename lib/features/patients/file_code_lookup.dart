/// ============================================================================
///  م383 — البحثُ برقمِ الملفّ: مفردةٌ واحدةٌ تخدم المنصّتين
/// ============================================================================
///
///  لماذا لا يكفي أن يمرّ الرقمُ في مرشِّح الأسماء
///  ─────────────────────────────────────────────
///  البحثُ الحاليُّ **تقريبيّ** (`fuzzyMatch`) على الاسم — يطابق البادئةَ
///  والمقطعَ ومسافةَ التحرير. وذاك صحيحٌ للأسماء وخطأٌ قاتلٌ للأرقام:
///  «102AB» قد يقارَب على «1102AB» فيُفتح **ملفُّ مريضٍ آخر**.
///
///  ⇒ رقمُ الملفِّ يُبحث **مطابقةً تامّةً** في عمودٍ مفهرس، ثمّ يُترجَم إلى
///  اسمِ المريض فيسلك بقيّةَ الطريق المعتاد.
///
///  🔴 التعارضُ يُعرض ولا يُحسم تلقائياً
///  ───────────────────────────────────
///  لاحقةُ الجهاز تُقلّل التصادمَ ولا تُلغيه. فحين يطابق الرقمُ **أكثرَ من
///  مريض** لا يُفتح أحدُهما — تُعرض القائمةُ ليختار المستخدم. وفتحُ «الأوّل»
///  في تلك الحالة هو بعينه العطبُ الذي تُمنع الميزةُ من ارتكابه.
///
///  ولا **دمجَ** للملفّات المتصادمة إطلاقاً: دمجُ ملفَّي مريضَين خطرٌ لا
///  يُحتمل على بياناتٍ حقيقية، وهو خارج نطاق هذه الميزة تماماً.
///
///  حدُّ «المحليُّ أوّلاً ثمّ السحابة»
///  ────────────────────────────────
///  المطبَّقُ هنا **محليٌّ فقط**. والسببُ مقيس: لا توجد على الخادم مفردةُ
///  بحثٍ برقمِ الملفّ (لا RPC لها)، وإضافتُها **تغييرٌ خادميّ** لم يُؤذَن به.
///
///  ولذلك أثرٌ محدود عملياً: صفوفُ المرضى **تُزامَن إلى كلِّ الأجهزة**، فمريضٌ
///  أُنشئ على جهازٍ آخرَ يصل هنا بالمزامنة. فالنقصُ الحقيقيُّ حالةٌ واحدة:
///  **جهازٌ لم يُزامن بعد**. ⇒ ولذلك تُميَّز «لا مطابق» عن «لعلّه لم يصل»
///  في الرسالة، ولا يُقال للمستخدم «لا يوجد» ونحن لا نعلم.
library;

import '../../core/file_code.dart';
import '../../data/db/local_db.dart' show Row;
import '../../data/repositories/patients_repository.dart';

/// أنواعُ نتيجةِ البحث برقمِ الملفّ.
enum FileCodeLookupKind {
  /// ما كُتب ليس رقمَ ملفٍّ أصلاً ⇒ يُترك لبحث الأسماء المعتاد.
  notACode,

  /// رقمٌ صحيحُ الصيغة ولا يطابق أحداً محلياً.
  none,

  /// مريضٌ واحدٌ — الحالةُ الطبيعيّة.
  one,

  /// 🔴 أكثرُ من مريض ⇒ تعارضٌ يُعرض ولا يُحسم.
  many,
}

/// نتيجةُ البحث برقمِ الملفّ.
class FileCodeLookupResult {
  const FileCodeLookupResult(this.kind, {this.code, this.rows = const []});

  final FileCodeLookupKind kind;

  /// الرقمُ المطبَّع (فارغٌ حين [kind] هو [FileCodeLookupKind.notACode]).
  final String? code;

  /// صفوفُ المرضى المطابقة.
  final List<Row> rows;

  /// أسماءُ المرضى المطابقين — وهي ما تحتاجه شاشاتُ البحث.
  List<String> get names =>
      [for (final r in rows) '${r['name'] ?? ''}'.trim()]
          .where((n) => n.isNotEmpty)
          .toList();

  /// اسمُ المريض الوحيد، أو `null` في كلِّ حالةٍ أخرى.
  ///
  /// 🔴 يعيد `null` عند التعارض عمداً — فلا يستطيع مستدعٍ أن يفتح «الأوّل»
  /// بالخطأ، ولو أراد ذلك.
  String? get soleName =>
      kind == FileCodeLookupKind.one && names.length == 1 ? names.single : null;
}

/// يبحث برقمِ الملفِّ محلياً بمطابقةٍ تامّة.
///
/// [query] ما كتبه المستخدمُ أو قرأه الماسحُ — يُطبَّع داخلياً (أرقامٌ عربيةٌ
/// وشرطاتٌ وبادئةُ QR).
FileCodeLookupResult lookupFileCode(
  PatientsRepository patients,
  String? query,
) {
  final code = normalizeFileCode(query);
  if (code == null) return const FileCodeLookupResult(FileCodeLookupKind.notACode);

  final rows = patients.byFileCode(code);
  if (rows.isEmpty) {
    return FileCodeLookupResult(FileCodeLookupKind.none, code: code);
  }
  if (rows.length == 1) {
    return FileCodeLookupResult(FileCodeLookupKind.one, code: code, rows: rows);
  }
  return FileCodeLookupResult(FileCodeLookupKind.many, code: code, rows: rows);
}

/// رسالةٌ للمستخدم تشرح النتيجةَ **وتعطي مخرجاً** في كلِّ حالة.
///
/// 🔴 لا حالةَ تعيد نصّاً فارغاً أو غامضاً: «لا يوجد» بلا سببٍ تجعل الموظّفةَ
/// تظنّ الملفَّ ضائعاً، وهو قد يكون على جهازٍ لم يُزامن بعد.
String fileCodeLookupMessage(FileCodeLookupResult r) {
  switch (r.kind) {
    case FileCodeLookupKind.notACode:
      return 'هذا ليس رقم ملف — اكتب الرقم كما هو على البطاقة (مثل 102AB)';
    case FileCodeLookupKind.none:
      return 'لا يوجد مريض بالرقم ${r.code} على هذا الجهاز. '
          'إن كان الملف أُنشئ على جهاز آخر فتأكد من اكتمال المزامنة، '
          'أو أنشئ مريضاً جديداً بهذا الرقم';
    case FileCodeLookupKind.one:
      return 'الرقم ${r.code}: ${r.soleName}';
    case FileCodeLookupKind.many:
      return 'تنبيه: الرقم ${r.code} مسجَّل لأكثر من مريض '
          '(${r.rows.length}) — اختر الملف الصحيح بنفسك، ولا تعتمد الرقم '
          'وحده حتى يُصحَّح';
  }
}
