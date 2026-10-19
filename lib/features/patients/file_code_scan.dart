/// ============================================================================
///  م384 — استقبالُ رقمِ الملفّ: مسحاً أو كتابةً، بمفردةٍ **واحدة**
/// ============================================================================
///
///  مطلبُ المالك: «اربط البحثَ فعلياً بواجهتي الهاتف والكمبيوتر. المطلوبُ
///  **تجربةٌ تعمل**، لا دالّةٌ مختبَرةٌ فقط».
///
///  ولذلك هذا الملفُّ ليس منطقَ بحثٍ — المنطقُ في `file_code_lookup.dart`
///  ومُختبَرٌ سلفاً. هذا **مسلكُ التجربة**: ماذا يرى المستخدمُ في كلِّ نتيجة،
///  وما مخرجُه منها.
///
///  🔴 قارئُ USB **لا يحتاج حزمةً ولا إذناً** — وهذا قياسٌ لا تبسيط
///  ─────────────────────────────────────────────────────────────────
///  الغالبيةُ الساحقةُ من قارئات الباركود على المكتب من نوع
///  **keyboard-wedge (HID)**: يراها النظامُ **لوحةَ مفاتيح**، فتكتب محارفَ
///  الرمز في الحقل الذي عليه التركيزُ ثمّ تُرسل `Enter`.
///
///  ⇒ ربطُ [handleFileCodeSubmit] بـ`onSubmitted` يمنح **ثلاثةَ مطالبَ
///  بميكانيزمٍ واحد**: المسحُ بالقارئ · والإدخالُ اليدويُّ بديلاً عند تعذُّر
///  المسح · والبحثُ بالرقم. ولا حزمةَ جديدةَ ولا صلاحيةَ جهاز.
///
///  ⚠️ **وحدُّ هذا الادّعاءِ مصرَّحٌ به**: قارئٌ مضبوطٌ على وضعٍ تسلسليٍّ
///  (USB-COM / OPOS) **لا يعمل** بهذا المسلك — يحتاج قراءةَ منفذٍ تسلسليّ.
///  ولم يُجرَّب أيُّ قارئٍ حقيقيٍّ في بيئة التطوير؛ **تحقّقٌ عند المالك**.
///
///  🔴 ولماذا `onSubmitted` لا `onChanged`
///  ────────────────────────────────────────
///  مطلبُ المالك: «لا يفتح الملفَّ مرّاتٍ متكرّرة». ولو فُتح على كلِّ محرفٍ
///  لفُتح الملفُّ عند `102A` ثمّ عند `102AB` — أي ملفّان لمسحةٍ واحدة.
///  والإرسالُ حدثٌ **واحدٌ** لكلِّ مسحةٍ أو لكلِّ ضغطةِ Enter ⇒ فتحةٌ واحدة.
///
///  🔴 ولا يُلوَّث حقلُ كتابةٍ ولا يُفقد نموذجٌ
///  ──────────────────────────────────────────
///  المسلكُ مربوطٌ بحقلِ **البحث** وحدَه، وحقلُ البحث لا يُحفظ في قاعدةٍ ولا
///  يشارك نموذجاً. ⇒ لا نموذجَ غيرَ محفوظٍ يُفقد ولا حقلَ بياناتٍ يستقبل
///  محارفَ الماسح.
///
///  وهذا سببُ **رفضِ** فكرةِ «مستمعٍ عامٍّ للوحة المفاتيح» (`RawKeyboard`
///  على مستوى التطبيق): كانت ستلتقط المسحَ في أيِّ شاشةٍ — **ومنها شاشةُ
///  إدخالِ مبلغٍ مفتوحةٌ نصفَ ممتلئة**، فتكتب فيها محارفَ الرمز أو تُقفلها.
///  فالكسبُ (مسحٌ من أيِّ مكان) لا يوازي الخطرَ (تلويثُ نموذجٍ ماليّ).
library;

import '../../core/theme/phone_glass_theme.dart';
import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/file_code.dart' show normalizeFileCode;
import '../../core/utils/ar_normalize.dart' show normPhone;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../data/sync/feature_flags.dart' show isHistoryOnOpenEnabled;
import '../../data/sync/tier_lifecycle.dart' show promoteFetchedPatient;
import '../settings/readonly_notice.dart' show blockedByReadOnly;
import 'file_code_camera_screen.dart'
    show FileCodeCameraExit, openFileCodeCamera;
import 'file_code_lookup.dart';
import 'open_patient_profile.dart' show openPatientProfileByName;
import 'patients_tab.dart' show patientsRevProvider;

/// م410 — يفتح نتيجة رقم الملف بهوية الصف الدقيقة، لا باسمه وحده.
void _openFileCodeRow(
  BuildContext context,
  WidgetRef ref,
  Map<String, Object?> row, {
  void Function(Map<String, Object?> row)? onOpenRow,
}) {
  final id = '${row['id'] ?? ''}'.trim();
  final name = '${row['name'] ?? ''}'.trim();
  if (id.isEmpty || name.isEmpty) {
    showAppToast(
      context,
      'الملف المطابق ناقص الهوية — لم نفتح ملفاً آخر. '
      'أكمل المزامنة ثم أعد البحث',
    );
    return;
  }
  if (onOpenRow != null) {
    // توأم المكتب يفتح الملف الدقيق في اللوحة اليسرى؛ الهاتف يبقى على
    // مسار فتحه القديم. المعرّف تأكد أعلاه ولم يُختر من الاسم وحده.
    onOpenRow(row);
    return;
  }
  final phone = normPhone(row['phone']);
  openPatientProfileByName(
    context,
    ref,
    name,
    patientId: id,
    clinic: '${row['clinic'] ?? row['clinic_id'] ?? ''}'.trim(),
    identity: phone.isEmpty ? 'none' : 'p:$phone',
  );
}

/// نتيجةُ محاولةِ استقبالِ رقمٍ — يحتاجها المستدعي ليعرف أيواصل بحثَ الأسماء.
enum FileCodeSubmitOutcome {
  /// ما كُتب ليس رقمَ ملفّ ⇒ **يُترك لبحث الأسماء المعتاد** بلا أيِّ تدخُّل.
  ///
  /// 🔴 وهذا أهمُّ فرعٍ في المفردة: لولاه لصار كلُّ إرسالٍ في حقل البحث
  /// يُظهر حواراً «هذا ليس رقم ملف» — فتُعطَّل تجربةُ البحث بالاسم التي
  /// تعمل منذ سنين. فالميزةُ **تُضاف ولا تحلّ محلَّ شيء**.
  notACode,

  /// عُومل كرقمِ ملفّ (فُتح ملفٌّ أو عُرض حوارٌ) ⇒ لا يُكمل المستدعي.
  handled,
}

/// يستقبل رقمَ ملفٍّ من الماسح أو من لوحة المفاتيح ويقود التجربةَ كلَّها.
///
/// [raw] نصُّ الحقل كما هو (يُطبَّع داخلياً: أرقامٌ عربيةٌ وشرطاتٌ وبادئةُ QR).
/// [onConsumed] يُنادى حين يُستهلك الرقمُ فعلاً — ليفرّغ المستدعي حقلَه، فلا
/// يبقى رقمُ المريض السابق فيه عند المسحة التالية.
FileCodeSubmitOutcome handleFileCodeSubmit(
  BuildContext context,
  WidgetRef ref,
  String raw, {
  VoidCallback? onConsumed,
  void Function(Map<String, Object?> row)? onOpenRow,
}) {
  final repos = ref.read(reposProvider);
  final res = lookupFileCode(repos.patients, raw);

  switch (res.kind) {
    case FileCodeLookupKind.notACode:
      return FileCodeSubmitOutcome.notACode;

    case FileCodeLookupKind.one:
      onConsumed?.call();
      // المفردةُ المشتركةُ نفسُها التي تفتح الملفَّ من كلِّ شاشةٍ ماليّة
      // (م379) ⇒ لا مسلكَ فتحٍ ثانياً يتباعد عند أوّل إصلاح.
      _openFileCodeRow(context, ref, res.soleRow!, onOpenRow: onOpenRow);
      return FileCodeSubmitOutcome.handled;

    case FileCodeLookupKind.many:
      onConsumed?.call();
      _showConflict(context, ref, res, onOpenRow: onOpenRow);
      return FileCodeSubmitOutcome.handled;

    case FileCodeLookupKind.none:
      onConsumed?.call();
      // م384 — 🔴 **لا يُقال «لا يوجد» قبل سؤال الخادم.** المحليُّ لم يجد،
      //  فيُسأل الحسابُ في السحابة — والحوارُ يُبنى على جوابه لا على غيابه.
      //  (وهذا نصُّ مطلبِ المالك: «لا تكتفِ بالبحث المحليِّ وتعتبره إكمالاً».)
      unawaited(_askServerThenTell(context, ref, res.code!,
          onOpenRow: onOpenRow));
      return FileCodeSubmitOutcome.handled;

    // الحالتان السحابيّتان لا تصلان من [lookupFileCode] المحليّة — تُنتَجان
    // في [lookupFileCodeFull] داخل `_askServerThenTell`. وذكرُهما هنا يجعل
    // المُصرِّفَ يمنع نسيانَ فرعٍ لو أُعيد ترتيبُ المسالك يوماً.
    case FileCodeLookupKind.onServer:
    case FileCodeLookupKind.unreachable:
      onConsumed?.call();
      _showFileCodeInfo(context, res);
      return FileCodeSubmitOutcome.handled;
  }
}

/// يسأل الخادمَ ثمّ يعرض الجوابَ الصحيح — بثلاثِ نتائجَ لا واحدة.
///
/// 🔴 **وشريطُ انتظارٍ لازمٌ لا زينة**: النداءُ الشبكيُّ قد يأخذ ثوانيَ،
/// وبلا مؤشِّرٍ يظنّ المستخدمُ أنّ المسحَ لم يُقرأ **فيمسح ثانيةً**.
Future<void> _askServerThenTell(
  BuildContext context,
  WidgetRef ref,
  String code, {
  void Function(Map<String, Object?> row)? onOpenRow,
}) async {
  final repos = ref.read(reposProvider);
  Object? transport;
  try {
    transport = ref.read(transportProvider);
  } catch (_) {
    transport = null; // وضعٌ محليٌّ أو مزوّدٌ غيرُ مهيَّأ ⇒ محليٌّ بحت.
  }

  // حوارُ انتظارٍ غيرُ قابلٍ للإلغاء بالنقر خارجَه (فلا يُترك معلَّقاً).
  var dialogOpen = true;
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const AlertDialog(
      key: Key('file-code-asking'),
      content: Row(
        children: [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Text(
              'أسأل السحابة عن الرقم…',
              style: TextStyle(fontSize: 12.5),
            ),
          ),
        ],
      ),
    ),
  ).then((_) => dialogOpen = false);

  final res = await lookupFileCodeFull(
    repos.patients,
    code,
    transport: transport,
  );

  if (!context.mounted) return;
  if (dialogOpen) Navigator.of(context, rootNavigator: true).pop();
  if (!context.mounted) return;

  switch (res.kind) {
    case FileCodeLookupKind.one:
      // وصل الصفُّ بمزامنةٍ في أثناء السؤال — حالةٌ سعيدةٌ نادرة.
      _openFileCodeRow(context, ref, res.soleRow!, onOpenRow: onOpenRow);
    case FileCodeLookupKind.many:
      await _showConflict(context, ref, res, onOpenRow: onOpenRow);
    case FileCodeLookupKind.none:
      await _showNotFound(context, ref, res.code ?? code);
    case FileCodeLookupKind.onServer:
      // م495 — المطابقُ الواحدُ **يُجلَب ويُفتح** بدل رسالة «أكمل المزامنة».
      await _fetchAndOpenFromServer(context, ref, res, onOpenRow: onOpenRow);
    case FileCodeLookupKind.unreachable:
      _showFileCodeInfo(context, res);
    case FileCodeLookupKind.notACode:
      break; // لا يقع: الرقمُ طُبّع سلفاً.
  }
}

/// م495 — **من المسح إلى ملفٍّ معروض** على جهازٍ لم يرَ المريضَ قطّ.
///
/// ## الخطواتُ الثلاث بنفس المسالك القائمة
///  1. الجلبُ الكاملُ عند الطلب: `fetchPatientHistoryNow` — نفسُ مسار
///     فتحِ الملف من البطاقات (م474/م483)، فلا مسلكَ ثانياً يتباعد.
///  2. **الترقيةُ** عبر `promoteFetchedPatient` (م489/م490): المستخدمُ مسح
///     البطاقةَ بيده ⇒ المريضُ نشطٌ اليومَ فلا يُخليه المُخلّي. (الواردُ من
///     الشبكة وحدَه لا يُرقّى — وهذا استثناءُ فعلٍ مقصود.)
///  3. الفتحُ بالهوية الدقيقة: القناةُ القائمةُ في [_openFileCodeRow] نفسُها
///     (لوحةُ المكتب بـ[onOpenRow] والهاتفُ بملفه).
///
/// وشروطُ الأمان: مطابقٌ **واحدٌ** فحسب (التعارضُ يبقى حواراً لا فتحاً)،
/// وعلمُ القراءةِ الباردةِ مشتعلٌ، وبلا شبكةٍ يبقى السلوكُ القديمُ حرفياً.
Future<void> _fetchAndOpenFromServer(
  BuildContext context,
  WidgetRef ref,
  FileCodeLookupResult res, {
  void Function(Map<String, Object?> row)? onOpenRow,
}) async {
  final srv = res.serverRows;
  final single = srv.length == 1 ? srv.single : null;
  final sid = '${single?['id'] ?? ''}'.trim();
  final sname = '${single?['name'] ?? ''}'.trim();
  var online = true;
  try {
    online = ref.read(syncContextProvider).isOnline();
  } catch (_) {
    online = false;
  }
  if (single == null ||
      sid.isEmpty ||
      sname.isEmpty ||
      !isHistoryOnOpenEnabled() ||
      !online) {
    _showFileCodeInfo(context, res);
    return;
  }

  var merged = 0;
  try {
    merged = await ref
        .read(syncEngineProvider)
        .fetchPatientHistoryNow(key: sid, name: sname);
  } catch (_) {/* الفتحُ لا يسقط: الصفُّ قد يكون وصل بالمزامنة أواناً */}
  try {
    promoteFetchedPatient(
      ref.read(localDbProvider),
      patientKeys: [sid],
    );
  } catch (_) {/* أفضل جهد — لا يُسقط الفتح */}

  if (!context.mounted) return;

  // الفتحُ بعد الجلب بالمسلك الواحد نفسه: صفٌّ محليٌّ كاملُ الهوية.
  Map<String, Object?>? row;
  try {
    row = ref.read(reposProvider).patients.getById(sid);
  } catch (_) {
    row = null;
  }
  if (merged <= 0 || row == null) {
    // لم يصل شيءٌ الآن (جلبٌ سابقٌ طازج أو أوفلاين لحظيٌّ): إن كان الصفُّ
    // محلياً نفتح؛ وإلا نحتفظ بالرسالة الصادقة القديمة.
    if (row == null) {
      _showFileCodeInfo(context, res);
      return;
    }
  }
  _openFileCodeRow(context, ref, row, onOpenRow: onOpenRow);
}

/// 🔴 **إخبارٌ بلا زرِّ إنشاء** — وهذا هو الفرقُ الذي يمنع الملفَّ المكرَّر.
///
/// في الحالتين المعروضتين هنا (موجودٌ على الخادم · أو لم نستطع السؤال) لا
/// يُقدَّم «إنشاءُ ملفٍّ بهذا الرقم» إطلاقاً:
///   • **موجودٌ على الخادم** ⇒ الإنشاءُ يصنع ملفاً ثانياً لمريضٍ له ملفّ،
///     ثمّ تصل المزامنةُ فيصير للرقم صاحبان — وهو التعارضُ الذي نتجنّبه.
///   • **لم نستطع السؤال** ⇒ لا نعلم، والإنشاءُ على جهلٍ **مقامرة**.
/// والمخرجُ في كلتيهما فعلٌ حقيقيّ: أكمل المزامنةَ · أو تحقّق من الاتصال.
void _showFileCodeInfo(BuildContext context, FileCodeLookupResult res) {
  final onServer = res.kind == FileCodeLookupKind.onServer;
  showDialog<void>(
    context: context,
    builder: (dCtx) => AlertDialog(
      key: Key(onServer ? 'file-code-on-server' : 'file-code-unreachable'),
      title: Text(
        onServer
            ? 'الملف موجود في حسابك ولم يصل هذا الجهاز'
            : 'تعذّر سؤال السحابة',
        style: const TextStyle(fontSize: 14),
      ),
      content: SingleChildScrollView(
        child: Text(
          fileCodeLookupMessage(res),
          style: const TextStyle(fontSize: 12.5, height: 1.7),
        ),
      ),
      actions: [
        TextButton(
          key: const Key('file-code-info-close'),
          onPressed: () => Navigator.pop(dCtx),
          child: const Text('حسناً'),
        ),
      ],
    ),
  );
}

/// حوارُ التعارض — 🔴 **يُعرض ولا يُحسم**.
///
/// فتحُ «الأوّل» عند التعارض هو بعينه العطبُ الذي تُمنع الميزةُ من ارتكابه:
/// المستخدمُ لا يعلم أنّ ثمّة ثانياً، فيكتب في ملفِّ غيرِ صاحبه وهو مطمئنّ.
/// ولا **دمجَ** إطلاقاً — دمجُ ملفَّي مريضَين خطرٌ لا يُحتمل على بياناتٍ
/// حقيقية، وهو خارج نطاق هذه الميزة بقرارٍ صريح.
Future<void> _showConflict(
  BuildContext context,
  WidgetRef ref,
  FileCodeLookupResult res, {
  void Function(Map<String, Object?> row)? onOpenRow,
}) => showDialog<void>(
  context: context,
  builder: (dCtx) => AlertDialog(
    key: const Key('file-code-conflict'),
    title: Text(
      'الرقم ${res.code} لأكثر من ملف',
      style: TextStyle(fontSize: 14, color: GlassColors.of(context).red),
    ),
    content: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'هذا الرقم مسجَّل لأكثر من مريض — اختر الملف الصحيح بنفسك، '
            'ولا تعتمد الرقم وحده حتى يُصحَّح.',
            style: TextStyle(fontSize: 12.5, height: 1.7),
          ),
          const SizedBox(height: 10),
          for (final patient in res.rows)
            ListTile(
              key: Key('file-code-pick-${patient['id']}'),
              dense: true,
              leading: const Icon(Icons.folder_shared_outlined, size: 18),
              title: Text(
                '${patient['name'] ?? ''}',
                style: const TextStyle(fontSize: 13),
              ),
              subtitle: Text(
                '${patient['phone'] ?? 'بلا هاتف'}',
                style: const TextStyle(fontSize: 11.5),
              ),
              onTap: () {
                Navigator.pop(dCtx);
                _openFileCodeRow(context, ref, patient, onOpenRow: onOpenRow);
              },
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        key: const Key('file-code-conflict-close'),
        onPressed: () => Navigator.pop(dCtx),
        child: const Text('إغلاق'),
      ),
    ],
  ),
);

/// حوارُ «لا مطابقَ» — 🔴 **بمخرجَين لا برسالةِ نهاية**.
///
/// ## ولماذا لا يُقال «لا يوجد» جزماً
///
/// مطلبُ المالك حرفياً: «**تعذُّرُ الاتصال لا يعني أنّ الملفَّ غيرُ موجود**».
/// فالغيابُ عن هذا الجهاز ثلاثةُ احتمالاتٍ مختلفةُ العلاج:
///   ① ملفٌّ أُنشئ على جهازٍ آخرَ ولم تكتمل المزامنةُ بعد.
///   ② رقمٌ نُسخ خطأً عن البطاقة.
///   ③ ملفٌّ لا وجودَ له فعلاً.
///
/// وقولُ «لا يوجد» يدفع الموظّفةَ إلى إنشاءِ ملفٍّ ثانٍ لمريضٍ له ملفٌّ —
/// **وهو أسوأُ نتيجةٍ ممكنة**: ملفّان لشخصٍ واحدٍ ومالُه موزَّعٌ بينهما.
/// ⇒ الرسالةُ تسمّي الاحتمالاتِ الثلاثةَ وتُقدّم الانتظارَ قبل الإنشاء.
Future<void> _showNotFound(BuildContext context, WidgetRef ref, String code) =>
    showDialog<void>(
      context: context,
      builder: (dCtx) => AlertDialog(
        key: const Key('file-code-notfound'),
        title: Text(
          'لا ملف بالرقم $code على هذا الجهاز',
          style: const TextStyle(fontSize: 14),
        ),
        content: const SingleChildScrollView(
          child: Text(
            'قد يكون الملف أُنشئ على جهاز آخر ولم تكتمل المزامنة بعد، '
            'أو الرقم نُسخ خطأً عن البطاقة.\n\n'
            'تأكد من الرقم واكتمال المزامنة قبل إنشاء ملف جديد — '
            'فملفان لمريض واحد يوزّعان حسابه بينهما.',
            style: TextStyle(fontSize: 12.5, height: 1.7),
          ),
        ),
        actions: [
          TextButton(
            key: const Key('file-code-notfound-close'),
            onPressed: () => Navigator.pop(dCtx),
            child: const Text('إغلاق'),
          ),
          TextButton(
            key: const Key('file-code-create'),
            onPressed: () {
              Navigator.pop(dCtx);
              _createWithCode(context, ref, code);
            },
            child: const Text('إنشاء ملف بهذا الرقم'),
          ),
        ],
      ),
    );

/// مسارُ الإنشاءِ بالرقم نفسِه — مطلبُ المالك: «وفّر مسارَ إنشاءِ مريضٍ
/// بالكود نفسِه عند التحقّق من عدم وجوده، **دون دمجٍ تلقائيٍّ للملفّات**».
///
/// 🔴 **يطلب الاسمَ ولا يخترعه**: هويّةُ المريض في هذه القاعدة **هي اسمُه**
/// (`patientKeyFor`)، فملفٌّ بلا اسمٍ لا يمكن ربطُ سجلٍّ به أصلاً. واختراعُ
/// اسمٍ مؤقّتٍ مثل «مريض 102AB» يخلق ملفاً لا يجده أحدٌ بالاسم أبداً.
///
/// 🔴 **ولا يمسّ قرشاً**: يُكتب صفُّ مريضٍ فيه الاسمُ والرقمُ فقط — ولا
/// سجلَّ ولا ديناً ولا مبلغاً. والمالُ يدخل لاحقاً بمسار السجلات المعتاد.
Future<void> _createWithCode(
  BuildContext context,
  WidgetRef ref,
  String code,
) async {
  // وضعُ القراءة: يشرح ويمنع — لا زرٌّ يُضغط فلا يحدث شيء.
  if (blockedByReadOnly(context, ref)) return;

  final ctl = TextEditingController();
  final name = await showDialog<String>(
    context: context,
    builder: (dCtx) => AlertDialog(
      key: const Key('file-code-create-dialog'),
      title: Text(
        'ملف جديد بالرقم $code',
        style: const TextStyle(fontSize: 14),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'اكتب اسم المريض كما سيظهر في ملفه. '
            'الرقم سيُربط بهذا الاسم، ولن يُمنح لغيره.',
            style: TextStyle(fontSize: 12, height: 1.6),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('file-code-create-name'),
            controller: ctl,
            autofocus: true,
            style: const TextStyle(fontSize: 13),
            decoration: const InputDecoration(
              isDense: true,
              labelText: 'اسم المريض',
              labelStyle: TextStyle(fontSize: 12),
            ),
            onSubmitted: (v) => Navigator.pop(dCtx, v.trim()),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dCtx),
          child: const Text('إلغاء'),
        ),
        TextButton(
          key: const Key('file-code-create-confirm'),
          onPressed: () => Navigator.pop(dCtx, ctl.text.trim()),
          child: const Text('إنشاء'),
        ),
      ],
    ),
  );
  ctl.dispose();
  if (name == null || name.isEmpty || !context.mounted) return;

  final repos = ref.read(reposProvider);
  // 🔴 `showAppToast` لا شريطُ `Scaffold` — وحارسُ م239 يمنع الثاني: الشريطُ
  //  يُرسم **تحت** النوافذ، فرسالةُ «يوجد ملفٌّ بهذا الاسم» كانت ستُختفي خلف
  //  الحوار الذي فتحه المستخدمُ نفسُه — أي إشعارٌ لا يُرى.
  //
  //  وأخطأتُ فيه أوّلَ مرّةٍ فأسقطني الحارس — وهذا عملُه. ثمّ أسقطني **ثانيةً
  //  على تعليقٍ** كنتُ أشرح فيه الخطأَ بذكرِ الاسم الممنوعِ حرفياً: فالحارسُ
  //  يمسح النصَّ **بلا نزعِ التعليقات** (`RegExp` على الملفِّ كما هو).
  //  ⇒ نُقل الشرحُ إلى صياغةٍ لا تحوي المعرّفَ. وهشاشةُ الحارس مُبلَّغٌ عنها
  //  ولم تُلمس: تعديلُ حارسٍ قائمٍ لأجل تعليقي توسيعٌ للنطاق لم يُطلب.
  void say(String m) => showAppToast(context, m);

  // 🔴 اسمٌ قائمٌ سلفاً: **لا يُدمج ولا يُكتب فوقه**. الاسمُ هو الهويّة، فحفظٌ
  //  عليه يخلط ملفَّ مريضٍ قائمٍ بمريضٍ جديد — وهو ما مُنع صريحاً.
  if (repos.patients.getById(name) != null) {
    say(
      'يوجد ملف بهذا الاسم — افتحه وامنحه الرقم من داخله، '
      'ولا يُدمج ملفان تلقائياً',
    );
    return;
  }
  if (repos.patients.fileCodeTaken(code)) {
    say('الرقم $code صار مأخوذاً — أعد المسح أو اختر رقماً آخر');
    return;
  }

  try {
    repos.patients.upsertLocal({
      'id': name,
      'name': name,
      'patient_id': name,
      'file_code': code,
    });
  } catch (_) {
    say('تعذّر إنشاء الملف — تحقق من مساحة الجهاز ثم أعد المحاولة');
    return;
  }
  ref.read(patientsRevProvider.notifier).state++;
  say('أُنشئ ملف «$name» بالرقم $code');
}

/// م385 — **يفتح كاميرا الهاتف لمسح البطاقة، ثمّ يقود النتيجةَ كما لو كُتبت.**
///
/// 🔴 والنقطةُ الجوهريّةُ أنّ المسحَ **لا مسلكَ خاصّاً له**: الرقمُ المقروءُ
/// يُمرَّر على [handleFileCodeSubmit] نفسِها التي تخدم لوحةَ المفاتيح وقارئَ
/// USB. ⇒ التعارضُ يُعرض، و«لا مطابق» يسأل السحابة، و«لم نستطع السؤال» لا
/// يُقال عنه «لا يوجد» — كلُّ ذلك **مجّاناً** ولا مسلكَ ثانٍ يتباعد عند أوّل
/// إصلاح. (درسُ م205/م212: حين يكون السلوكُ واحداً فالمفردةُ ملفٌّ واحد.)
///
/// [onManualEntry] يُنادى حين يطلب المستخدمُ الكتابةَ بيده — فيُركّز المستدعي
/// حقلَ بحثه. 🔴 وبلا ذلك يصير زرُّ «أكتب الرقم بيدي» **وعداً لا يُنفَّذ**:
/// تُغلق الشاشةُ ولا يحدث شيء، والمستخدمُ لا يعرف أين يكتب.
Future<void> scanFileCodeWithCamera(
  BuildContext context,
  WidgetRef ref, {
  VoidCallback? onManualEntry,
}) async {
  final autoRead = ref.read(appConfigProvider)['fileCodeCameraAutoRead'] != false;
  final res = await openFileCodeCamera(context, autoRead: autoRead);
  if (res == null || !context.mounted) return;

  if (res.isScanned) {
    handleFileCodeSubmit(context, ref, res.code!);
    return;
  }
  if (res.exit == FileCodeCameraExit.manualEntry) onManualEntry?.call();
}

/// نصُّ التلميحِ لحقلِ بحثٍ يقبل الرقمَ أيضاً — مصدرٌ واحدٌ لكلِّ الشاشات،
/// فلا شاشةٌ تُخبر المستخدمَ أنّ الرقمَ مقبولٌ وأخرى تسكت.
const String kFileCodeSearchHint = 'بحث بالاسم أو رقم الملف...';

/// هل يشبه [raw] رقمَ ملفٍّ صحيحَ الصيغة؟ (لتلوينِ تلميحٍ أو أيقونة.)
bool looksLikeFileCode(String? raw) => normalizeFileCode(raw) != null;
