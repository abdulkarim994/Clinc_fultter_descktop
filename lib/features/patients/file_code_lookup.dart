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
///  ⇒ رقمُ الملفِّ يُبحث **مطابقةً تامّةً** في عمودٍ مفهرس، ثم يُفتح صفُّ
///  المريض بمعرّفه الدقيق؛ الاسم للعرض لا لاختيار هدف الكتابة.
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
import '../../data/sync/transport.dart' show FileCodeSearchTransport;

/// أنواعُ نتيجةِ البحث برقمِ الملفّ.
enum FileCodeLookupKind {
  /// ما كُتب ليس رقمَ ملفٍّ أصلاً ⇒ يُترك لبحث الأسماء المعتاد.
  notACode,

  /// رقمٌ صحيحُ الصيغة ولا يطابق أحداً محلياً.
  none,

  /// م384 — 🔴 **مطابقٌ على الخادم لا على هذا الجهاز**.
  ///
  /// حالةٌ حقيقيةٌ لا نظرية: ملفٌّ أُنشئ على جهازٍ آخر ولم تكتمل مزامنتُه
  /// هنا · أو صفٌّ أُرشف بارداً قبل أن يصل هذا الجهاز. والمستخدمُ يُخبَر
  /// أنّ الملفَّ **موجودٌ** وأنّ عليه إكمالَ المزامنة — لا أنّه غيرُ موجود.
  onServer,

  /// م384 — 🔴 **لم أستطع سؤالَ الخادم** (شبكةٌ أو خطأُ نداء).
  ///
  /// مطلبُ المالك حرفياً: «تعذُّرُ الاتصال لا يعني أنّ الملفَّ غيرُ موجود».
  /// فهذه **ليست** [none]: قولُ «لا يوجد» هنا كذبٌ يدفع الموظّفةَ إلى إنشاء
  /// ملفٍّ ثانٍ لمريضٍ له ملفّ.
  unreachable,

  /// مريضٌ واحدٌ — الحالةُ الطبيعيّة.
  one,

  /// 🔴 أكثرُ من مريض ⇒ تعارضٌ يُعرض ولا يُحسم.
  many,
}

/// نتيجةُ البحث برقمِ الملفّ.
class FileCodeLookupResult {
  const FileCodeLookupResult(
    this.kind, {
    this.code,
    this.rows = const [],
    this.serverNames = const [],
    this.serverRows = const [],
  });

  /// م384 — أسماءُ المرضى المطابقين **على الخادم** حين [kind] هو
  /// [FileCodeLookupKind.onServer].
  ///
  /// 🔴 منفصلةٌ عن [rows] عمداً: تلك صفوفٌ محليّةٌ كاملةٌ يُفتح بها الملفّ،
  /// وهذه أسماءُ ملفٍّ **لم يصل الجهازَ بعد**. ولو كانا حقلاً واحداً لأمكن
  /// أن يحاول مستدعٍ فتحَ ملفٍّ لا وجودَ له محلياً فيرى شاشةً فارغة.
  /// (م495 — المطابقُ الواحدُ يُجلَب ثم يُفتح عبر [serverRows]؛ الأسماءُ
  /// تبقى لعرضِ التعارض/الرسائل.)
  final List<String> serverNames;

  /// م495 — صفوفُ الخادم بهويّتها (`{id, name}`): كافيةٌ **لجلبِ الملفِّ
  /// عند الطلب** (`fetchPatientHistoryNow`) ثم فتحِه بالمسار القائم.
  ///
  /// 🔴 لا تُخلَط بـ[rows]: ليست صفوفاً محليّة، ولا يُفتح بها شيءٌ قبل
  /// الجلب. ومتى جُلب الملفُّ صار محليّاً ففتحه [rows] كأيِّ ملفٍّ سواه.
  final List<Map<String, Object?>> serverRows;

  final FileCodeLookupKind kind;

  /// الرقمُ المطبَّع (فارغٌ حين [kind] هو [FileCodeLookupKind.notACode]).
  final String? code;

  /// صفوفُ المرضى المطابقة.
  final List<Row> rows;

  /// أسماءُ المرضى المطابقين — وهي ما تحتاجه شاشاتُ البحث.
  List<String> get names => [
    for (final r in rows) '${r['name'] ?? ''}'.trim(),
  ].where((n) => n.isNotEmpty).toList();

  /// صفُّ المريض الوحيد بهويته الدقيقة، أو null عند أي تعارض.
  Row? get soleRow =>
      kind == FileCodeLookupKind.one && rows.length == 1 ? rows.single : null;

  /// اسم العرض للحالات التي لا تكتب. فتح الملف يجب أن يستعمل [soleRow].
  String? get soleName =>
      soleRow == null ? null : '${soleRow!['name'] ?? ''}'.trim();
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
  if (code == null) {
    return const FileCodeLookupResult(FileCodeLookupKind.notACode);
  }

  final rows = patients.byFileCode(code);
  if (rows.isEmpty) {
    return FileCodeLookupResult(FileCodeLookupKind.none, code: code);
  }
  if (rows.length == 1) {
    return FileCodeLookupResult(FileCodeLookupKind.one, code: code, rows: rows);
  }
  return FileCodeLookupResult(FileCodeLookupKind.many, code: code, rows: rows);
}

/// م384 — **البحثُ الكامل: محلياً أوّلاً ثمّ الخادمَ عند عدم العثور محلياً.**
///
/// ## الترتيبُ حكمٌ لا تحسينُ أداء
///
/// المحليُّ أوّلاً لأنّه **فوريٌّ ويعمل بلا شبكة** — والمريضُ واقفٌ ينتظر.
/// ولا يُسأل الخادمُ إلا حين لا يجد المحليُّ شيئاً: فسؤالُه عند كلِّ مسحةٍ
/// ناجحةٍ يُبطئ العملَ اليوميَّ بلا فائدة.
///
/// 🔴 **وثلاثُ نتائجَ مختلفةٍ لا نتيجتان** — وهذا جوهرُ ما نبّه إليه المالك:
///   • [FileCodeLookupKind.none] — سُئل الخادمُ **وأجاب** أنّه لا يعرفه.
///   • [FileCodeLookupKind.onServer] — موجودٌ هناك ولم يصل هنا بعد.
///   • [FileCodeLookupKind.unreachable] — **لم نستطع السؤالَ**، فلا نعلم.
///
/// وخلطُ الثالثة بالأولى هو العطبُ بعينه: «لا يوجد» عن ملفٍّ موجودٍ يدفع
/// إلى إنشاء ملفٍّ ثانٍ لمريضٍ واحدٍ فيُوزَّع حسابُه بين ملفّين.
///
/// [transport] يُمرَّر `null` في الوضع المحليِّ أو حين لا يدعم الخادمُ
/// الدالّةَ ⇒ يبقى السلوكُ محلياً بحتاً كما كان (فشلٌ آمن).
Future<FileCodeLookupResult> lookupFileCodeFull(
  PatientsRepository patients,
  String? query, {
  Object? transport,
}) async {
  final local = lookupFileCode(patients, query);
  // مطابقٌ محلياً أو ليس رقماً ⇒ لا سؤالَ للخادم.
  if (local.kind != FileCodeLookupKind.none) return local;

  if (transport is! FileCodeSearchTransport) return local;

  final List<Map<String, Object?>> rows;
  try {
    rows = await transport.searchPatientsByFileCode(local.code!);
  } catch (_) {
    // 🔴 لا نُرجع `none`: لم نعرف الجوابَ فلا ندّعي معرفتَه.
    return FileCodeLookupResult(
      FileCodeLookupKind.unreachable,
      code: local.code,
    );
  }

  if (rows.isEmpty) return local; // سُئل وأجاب: لا يعرفه ⇒ `none` حقيقيّة.

  // أسماءُ المرضى من حمولةِ صفوف الخادم (`SETOF sync_rows` ⇒ `payload`).
  final names = <String>[];
  final srv = <Map<String, Object?>>[];
  for (final r in rows) {
    final pl = r['payload'];
    final n = pl is Map ? '${pl['name'] ?? ''}'.trim() : '';
    final id = '${r['id'] ?? ''}'.trim();
    if (n.isNotEmpty && !names.contains(n)) names.add(n);
    if (n.isNotEmpty && id.isNotEmpty) {
      srv.add(<String, Object?>{'id': id, 'name': n});
    }
  }
  if (names.isEmpty) return local;

  return FileCodeLookupResult(
    FileCodeLookupKind.onServer,
    code: local.code,
    serverNames: names,
    serverRows: srv,
  );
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
      return 'لا يوجد مريض بالرقم ${r.code} — لا على هذا الجهاز ولا على '
          'الحساب في السحابة. تأكد من الرقم، أو أنشئ ملفاً جديداً به';
    case FileCodeLookupKind.onServer:
      return 'الرقم ${r.code} موجود في حسابك (${r.serverNames.join(" · ")}) '
          'ولم يصل هذا الجهاز بعد — أكمل المزامنة ثم أعد المحاولة. '
          'ولا تنشئ ملفاً جديداً: الملف موجود';
    case FileCodeLookupKind.unreachable:
      return 'تعذّر سؤال السحابة عن الرقم ${r.code} — وهذا لا يعني أن الملف '
          'غير موجود. تحقق من الاتصال وأعد المحاولة قبل إنشاء ملف جديد';
    case FileCodeLookupKind.one:
      return 'الرقم ${r.code}: ${r.soleName}';
    case FileCodeLookupKind.many:
      return 'تنبيه: الرقم ${r.code} مسجَّل لأكثر من مريض '
          '(${r.rows.length}) — اختر الملف الصحيح بنفسك، ولا تعتمد الرقم '
          'وحده حتى يُصحَّح';
  }
}
