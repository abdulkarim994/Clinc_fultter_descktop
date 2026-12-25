/// ============================================================================
///  م390 — **رقمُ الملفِّ يُرى قبل الحفظ**: حقلٌ في الإضافة والزيارة السريعة
/// ============================================================================
///
///  مطلبُ المالك بحرفه:
///  «بزر الاضافة + زيارة سريعة يكون فيهم مربع رقم الملف بشكل تلقائي ينكتب
///  قابل للتعديل … اقدر شوف الرقم قبل الاضافة … ومكان الزر متناسق وبالاعلى
///  بشكل يحافظ على التناسق البصري للبطاقات بالكمبيوتر والهاتف».
///
///  🔴 ولماذا **منطقٌ واحدٌ مشتركٌ** لا نسخةٌ في كلِّ نموذج
///  ─────────────────────────────────────────────────────
///  النموذجان مسلكان مختلفان تماماً في الكود، ونسخُ المنطقِ فيهما يعني
///  اختلافَهما بعد أوّلِ تعديل — وهو بعينه ما وقع سنينَ بين شاشةِ الهاتف
///  وشاشةِ المكتب. وهنا الاشتقاقُ والتطبيقُ في مفردتَين تُختبَران وحدَهما،
///  والنموذجان يستدعيانهما ⇒ **تحقّقُ م240 بلا نسخِ سطر**.
///
///  🔴 والرقمُ المعروضُ **لا يُكتب في القاعدة قبل الحفظ**
///  ────────────────────────────────────────────────────
///  لو حُجز الرقمُ لحظةَ فتحِ النموذج لضاع كلَّما أُغلق النموذجُ بلا حفظ —
///  فتتقطّع الأرقامُ بلا سبب. فالمعروضُ **مرشَّحٌ** يُثبَّت عند الحفظ وحدَه.
///
///  ⚠️ ولذلك احتمالٌ واقعيٌّ يجب أن يُعالَج بلا إزعاج: زيارتان تُحفظان
///  بسرعةٍ فيقع المرشَّحُ نفسُه لاثنين. عندها **إن لم يعدّل المستخدمُ الرقم**
///  يُؤخذ التالي الحرُّ بصمت (فهو لم يطلب رقماً بعينه)، **وإن عدّله** يُخبَر
///  صريحاً أنّ رقمَه مأخوذٌ ولا يُبدَّل عنه في صمت.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;

import '../../core/file_code.dart';
import '../../core/utils/ar_normalize.dart' show arNorm, normPhone;
import '../../core/utils/js_compat.dart' show jsTruthy;
import '../../data/repositories/patients_repository.dart' show patientKeyFor;

/// معرّفُ صفِّ المريض **باحترام هويّة الهاتف**.
///
/// 🔴 هذا هو الفخُّ الذي أخفى رقمَ الملفّ عن ملفَّين جديدَين عند المالك:
/// مع تشغيل هويّة الهاتف يصير مفتاحُ الصفِّ `p:<هاتف>:<اسم>`، فقراءتُه
/// **بالاسم وحدَه** تعيد فراغاً — فلا رقمَ يُعرض ولا خيارَ منحٍ يظهر.
/// (وهو موثَّقٌ سلفاً في مسار واتساب داخل شاشة الملفّ، ولم يُعمَّم.)
Map<String, Object?>? patientRowFor(
  dynamic repos, {
  required String name,
  String phone = '',
  bool deep = true,
}) {
  final n = name.trim();
  if (n.isEmpty) return null;
  final want = normPhone(phone);
  bool sameName(Map row) => !jsTruthy(row['_deleted']) &&
      arNorm('${row['name'] ?? ''}') == arNorm(n);
  try {
    final rows = <String, Map<String, Object?>>{};
    void add(dynamic row) {
      if (row is Map && sameName(row)) {
        rows['${row['id']}'] = Map<String, Object?>.from(row);
      }
    }
    add(repos.patients.getById(patientKeyFor(name: n, phone: phone) ?? n));
    add(repos.patients.getById(n));
    // Deep lookup must run even when a name key exists: a custom exact-phone
    // row outranks a blank legacy row, and duplicate exact matches are unsafe.
    if (deep) {
      // Check every namesake for ambiguity, without expanding unrelated rows.
      for (final row in repos.patients.registryByNormName(n) as List) {
        add(row);
      }
    }
    if (want.isEmpty && rows.values.any((r) => normPhone(r['phone']).isNotEmpty)) {
      return null;
    }
    final exact = rows.values.where((r) => normPhone(r['phone']) == want).toList();
    if (exact.isNotEmpty) return exact.length == 1 ? exact.single : null;
    // A cheap live lookup cannot establish that a blank legacy row is the
    // only candidate. Never borrow its code while typing a different identity.
    if (!deep) return null;
    final blank = rows.values.where((r) => normPhone(r['phone']).isEmpty).toList();
    return blank.length == 1 && rows.length == 1 ? blank.single : null;
  } catch (_) {
    return null;
  }
}

/// رقمُ الملفِّ القائمُ لهذا المريض، أو `null` إن لم يكن له رقم.
String? existingFileCodeFor(
  dynamic repos, {
  required String name,
  String phone = '',
  bool deep = true,
}) {
  final row = patientRowFor(repos, name: name, phone: phone, deep: deep);
  if (row == null) return null;
  return normalizeFileCode('${row['file_code'] ?? ''}');
}

/// **المرشَّحُ الحرُّ التالي** — يُعرض ولا يُكتب.
String nextFreeFileCode(dynamic repos, {required String fingerprint}) {
  try {
    final suffix = fileCodeSuffixFor(fingerprint);
    var seq = repos.patients.highestFileCodeSeq() as int?;
    var candidate = nextFileCode(highestSeq: seq, suffix: suffix);
    // حدٌّ للحلقة: لا تعليقَ للواجهة مهما كان حالُ القاعدة.
    for (var i = 0; i < 200; i++) {
      if (!(repos.patients.fileCodeTaken(candidate.code) as bool)) break;
      seq = candidate.seq;
      candidate = nextFileCode(highestSeq: seq, suffix: suffix);
    }
    return candidate.code;
  } catch (_) {
    return '';
  }
}

/// ما يُعرض في الحقل: رقمُه القائمُ إن وُجد، وإلا المرشَّحُ التالي.
String suggestedFileCode(
  dynamic repos, {
  required String name,
  String phone = '',
  required String fingerprint,
  bool deep = true,
  /// مرشَّحٌ محسوبٌ سلفاً — يُمرَّر لتفادي مسحٍ كاملٍ مع كلِّ حرف.
  String? cachedCandidate,
}) {
  final existing =
      existingFileCodeFor(repos, name: name, phone: phone, deep: deep);
  if (existing != null) return existing;
  final c = cachedCandidate;
  if (c != null && c.isNotEmpty) return c;
  return nextFreeFileCode(repos, fingerprint: fingerprint);
}

/// نتيجةُ تثبيتِ الرقمِ بعد حفظِ الزيارة — ونصٌّ يُقال للمستخدم.
typedef FileCodeApplyResult = ({String code, String message});

/// 🔴 يُثبّت الرقمَ **بعد** أن تُحفظ الزيارةَ لا قبلها.
///
/// m399: identity/code conflicts must first be checked by saveNewRecord using
/// selectedPatientId/expectedFileCode/fileCodeEdited. This post-save step only
/// assigns an uncoded registry row; it cannot repair or undo an identity error.
/// An established nonempty code is preserved, never silently replaced here.
///
/// [edited] هل غيّر المستخدمُ الرقمَ المعروض؟ يفرّق حالتين:
///  • لم يغيّره ⇒ لم يطلب رقماً بعينه، فالمأخوذُ يُستبدل بالتالي الحرِّ بصمت.
///  • غيّره ⇒ طلبَ رقماً بعينه، فلا يُبدَّل عنه في صمتٍ أبداً.
FileCodeApplyResult applyFileCodeAfterSave(
  dynamic repos, {
  String? patientId,
  required String name,
  String phone = '',
  required String typed,
  required bool edited,
  required String fingerprint,
}) {
  final n = name.trim();
  if (n.isEmpty) return (code: '', message: '');

  // Once supplied, exact identity is authoritative: never fall back to a
  // name/phone lookup if the row disappeared or changed after saving.
  final exactId = patientId?.trim();
  final row = exactId == null
      ? patientRowFor(repos, name: n, phone: phone)
      : repos.patients.getById(exactId);
  if (exactId != null && (exactId.isEmpty || row == null ||
      '${row['id'] ?? ''}' != exactId || jsTruthy(row['_deleted']) ||
      arNorm('${row['name'] ?? ''}') != arNorm(n) ||
      normPhone(row['phone']) != normPhone(phone))) {
    return (code: '', message: 'حُفظت الزيارة لكن تغيّرت هوية الملف — لم يُغيّر رقم أي ملف. افتح ملف المريض الصحيح وراجع رقمه');
  }
  if (row == null) {
    // الصفُّ لم يُنشأ بعد — لا يُخترع هنا: مسارُ الحفظ هو من ينشئه.
    return (code: '', message: '');
  }
  final id = '${row['id'] ?? n}';
  final rawCurrent = '${row['file_code'] ?? ''}'.trim();
  final current = normalizeFileCode(rawCurrent);

  final wanted = normalizeFileCode(typed);
  if (rawCurrent.isNotEmpty && (current == null || current != wanted)) {
    return (
      code: current ?? rawCurrent,
      message: 'حُفظت الزيارة — حُفظ رقم الملف الحالي ${current ?? rawCurrent} '
          'بلا تغيير. لتغييره استخدم شاشة تعديل رقم الملف',
    );
  }
  if (wanted == null) {
    if (!edited) return (code: current ?? '', message: '');
    return (
      code: current ?? '',
      message: 'رقم الملف الذي كتبته غير صحيح — الصيغة أرقام ثم حرفان '
          'مثل 102AB. وُحفظت الزيارة، والملف بلا تغيير في رقمه',
    );
  }
  if (current == wanted) return (code: wanted, message: '');

  final out = repos.patients.setFileCodeManually(id, wanted)
      as SetFileCodeOutcome;
  if (fileCodeOutcomeIsSuccess(out)) return (code: wanted, message: '');

  if (out == SetFileCodeOutcome.taken && !edited) {
    // لم يطلبه بعينه ⇒ التالي الحرُّ بلا إزعاج. (زيارتان في اللحظة نفسِها.)
    final free = nextFreeFileCode(repos, fingerprint: fingerprint);
    if (free.isNotEmpty) {
      final o2 = repos.patients.setFileCodeManually(id, free)
          as SetFileCodeOutcome;
      // 🔴 ويُقال الرقمُ الفعليّ: رآه المستخدمُ في الحقلِ قبل الحفظ، فلو
      //  تغيّر بلا كلمةٍ لطبع بطاقةً برقمٍ لا يفتح الملفّ.
      if (fileCodeOutcomeIsSuccess(o2)) {
        return (
          code: free,
          message: 'حُفظت الزيارة — ورقم الملف صار $free '
              '(الرقم الذي ظهر لك سبقك إليه ملف آخر)',
        );
      }
    }
  }

  // كلُّ رفضٍ يقول ما العمل — قاعدةُ «حجبٌ بلا مخرجٍ ممنوع».
  switch (out) {
    case SetFileCodeOutcome.taken:
      return (
        code: current ?? '',
        message: 'حُفظت الزيارة. لكن رقم $wanted مأخوذ لملف آخر — '
            'ابحث بالرقم لترى صاحبه، ثم غيّر رقم هذا الملف من صفحته',
      );
    case SetFileCodeOutcome.readOnly:
      return (
        code: current ?? '',
        message: 'حُفظت الزيارة. ورقم الملف لم يُغيَّر لأن الاشتراك منتهٍ — '
            'جدّد الاشتراك ليعود التعديل',
      );
    case SetFileCodeOutcome.noSuchPatient:
      return (
        code: current ?? '',
        message: 'حُفظت الزيارة. ولم يُعثر على صف الملف لتغيير رقمه — '
            'افتح صفحة المريض وامنحه رقماً من هناك',
      );
    default:
      return (
        code: current ?? '',
        message: 'حُفظت الزيارة. وتعذّر تثبيت رقم الملف — '
            'افتح صفحة المريض وامنحه رقماً من هناك',
      );
  }
}

/// 🔴 صندوقُ رقمِ الملفّ — **مفردةٌ واحدةٌ للمنصّتين**.
///
/// وشكلُه مقصودٌ ليحافظ على تناسق البطاقات: عرضٌ ثابتٌ صغيرٌ (الرقمُ ستةُ
/// محارفَ على الأكثر) بجانب سطرِ تلميحٍ يشرح أنه تلقائيٌّ قابلٌ للتعديل —
/// فلا يُزاحم حقلَي الاسم والهاتف ولا يكسر شبكةَ الأعمدة المضبوطة.
class FileCodeBox extends StatelessWidget {
  const FileCodeBox({
    super.key,
    required this.controller,
    required this.fieldKey,
    this.enabled = true,
    this.onChanged,
    this.compact = false,
    this.textAlign = TextAlign.center,
    this.decoration,
    this.textStyle,
  });

  final TextEditingController controller;
  final Key fieldKey;
  final bool enabled;
  final ValueChanged<String>? onChanged;

  /// م435 — محاذاة نصّ الرقم داخل مربّعه (افتراضياً center كما كان؛
  /// ترويسةُ ورقة الإضافة تمرّر TextAlign.right بقرار المالك).
  final TextAlign textAlign;

  /// 🔴 **صيغةٌ مُدمجةٌ لصفوفِ الأعمدة** — الحقلُ وحدَه بلا سطرِ التلميح.
  ///
  /// ولزمت بقياس: لوحُ «زيارة جديدة» على المكتب **يجب أن يسع في 1366×768
  /// بلا تمرير** (ميزانيةٌ يحرسها اختبارُ م146). وصفٌّ مستقلٌّ أخرج زرَّ
  /// الحفظ إلى 815 بكسل — أي 48 فوق الميزانية. فالصيغةُ المدمجةُ تدخل
  /// **داخل صفِّ الهويّة** بصفرِ ارتفاعٍ إضافيّ، والتلميحُ يبقى على الهاتف
  /// حيث الشاشةُ تمرّر أصلاً.
  final bool compact;

  /// Optional desktop host styling; phone defaults remain unchanged.
  final InputDecoration? decoration;
  final TextStyle? textStyle;

  @override
  Widget build(BuildContext context) {
    if (compact) return _field(context, width: 118);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _field(context, width: 132),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'يُكتب تلقائياً — عدّله إن كانت بيدك بطاقة مطبوعة',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.5,
              color: GlassColors.of(context).mut,
            ),
          ),
        ),
      ],
    );
  }

  Widget _field(BuildContext context, {required double width}) => SizedBox(
          width: width,
          child: TextField(
            key: fieldKey,
            controller: controller,
            enabled: enabled,
            // م436 — الرقم يملأ مربّعه: خطٌّ أوضح وأسمك قليلاً (قرار
            // المالك: «بالوسط ويملأ المربع بالكامل»).
            style: textStyle ?? const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
            textDirection: TextDirection.ltr,
            textAlign: textAlign,
            textAlignVertical: TextAlignVertical.center,
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              FilteringTextInputFormatter.deny(RegExp(r'[\s\n]')),
            ],
            decoration: decoration ?? InputDecoration(
              labelText: 'رقم الملف',
              hintText: '102AB',
              isDense: true,
              // The candidate arrives after the first frame. Keep the glass
              // label floated from the outset, clear of the centered code.
              floatingLabelBehavior: GlassColors.active(context)
                  ? FloatingLabelBehavior.always
                  : null,
              contentPadding: GlassColors.active(context)
                  ? const EdgeInsets.fromLTRB(10, 18, 10, 12)
                  : const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            onChanged: onChanged,
          ),
        );
}
