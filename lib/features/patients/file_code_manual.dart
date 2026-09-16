/// ============================================================================
///  م388 — **رقمٌ يكتبه المالكُ بنفسه**، ومعه كشفُ التكرار (إخبارٌ لا دمج)
/// ============================================================================
///
///  مطلبُ المالك بحرفه:
///  «بدي امنح كل مريض كود خاص فيه تلقائيا … يمكن تعديل الكود لسبب، لو عم
///  استغل اوفلاين وملف المريض على السحابة بدخل رقمه بشكل يدوي».
///
///  والمرحلةُ الأولى منحت الرقمَ **تلقائياً** (م383/م387). وهذا الملفُّ يغطّي
///  النصفَ الثاني: أن يكتب المالكُ رقماً **يختاره هو**، لسببين واقعيَّين:
///
///  ١. **بطاقاتٌ مطبوعةٌ سلفاً** بيده يريد ربطَها بمرضاها.
///  ٢. **العملُ أوفلاين**: المريضُ يحمل بطاقةً رقمُها موجودٌ على السحابة
///     ولم يصل هذا الجهازَ بعد ⇒ يُدخل الرقمَ يدوياً الآن، وحين يعود
///     الاتصالُ تصل المزامنةُ فيرى الحالةَ ويقرّر.
///
///  🔴 وحدٌّ لا يُتجاوز في هذه المرحلة: **لا دمجَ**
///  ──────────────────────────────────────────────
///  قرارُ المالك في مطالبه الأصلية: «دون دمجٍ تلقائيٍّ للملفّات». فما هنا
///  **يكتب رقماً ويكشف التكرارَ ويخبر** — ولا يجمع ملفَّين ولا ينقل سجلاً
///  ولا يمسّ قرشاً. والدمجُ (باختيارِه للرقمِ الباقي وبقابليّةِ فكّ) مرحلةٌ
///  ثالثةٌ مستقلّةٌ تلزمها شواهدُ تكافؤٍ ماليٍّ على عيّنة م222.
///
///  ⚠️ **ولماذا لا يُستبدل الرقمُ في صمت**
///  ──────────────────────────────────────
///  الرقمُ **مطبوعٌ على ورقةٍ في جيب المريض**، والورقُ لا يُستدعى. فتغييرُ
///  رقمٍ قائمٍ يُبطل بطاقةً موجودةً — ولذلك يُطلب تأكيدٌ ثانٍ يقول ذلك
///  صريحاً بدل أن يكتشفه المالكُ بمريضٍ واقفٍ ببطاقةٍ لا تفتح شيئاً.
///
///  🔴 **ولا يُهدر رقمٌ محذوف**: الرقمُ المأخوذُ **حتى على ملفٍّ محذوف**
///  يُرفض (`fileCodeTaken`) — إلا إن كان حاملُه هذا المريضَ نفسَه.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/file_code.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../settings/readonly_notice.dart' show blockedByReadOnly;
import 'patients_tab.dart' show patientsRevProvider;

/// نصُّ ما يراه المالكُ لكلِّ نتيجة — **وكلُّ رسالةِ رفضٍ فيها مخرج**.
///
/// 🔴 قاعدةُ المشروع: «حجبٌ بلا مخرجٍ ممنوع». فلا نصَّ هنا يقول «فشل»
/// وحدَه؛ كلُّ واحدٍ يقول **ما العمل**.
String fileCodeOutcomeMessage(SetFileCodeOutcome o, String code) {
  switch (o) {
    case SetFileCodeOutcome.assigned:
      return 'تم — رقم الملف الآن $code';
    case SetFileCodeOutcome.replaced:
      return 'تم التغيير — رقم الملف الآن $code. '
          'البطاقة القديمة لم تصبح تفتح هذا الملف، فاطبع بطاقة جديدة';
    case SetFileCodeOutcome.unchanged:
      return 'هذا رقمه الحالي نفسه — لم يتغير شيء';
    case SetFileCodeOutcome.badFormat:
      return 'الرقم غير صحيح. الصيغة: أرقام ثم حرفان إنجليزيان — مثل 102AB. '
          'والأرقام تبدأ من 100';
    case SetFileCodeOutcome.taken:
      return 'الرقم $code مأخوذ لملف آخر (أو لملف محذوف بطاقته ما زالت '
          'بيد أحد). ابحث بالرقم لترى صاحبه، واختر رقماً غيره';
    case SetFileCodeOutcome.freedFromDeleted:
      // م418 — التحذير الصريح الذي وعد به القرار: الرقم حُرِّر من ملفٍّ
      // محذوف — بطاقته المطبوعة القديمة قد تفتح هذا الملف الجديد.
      return 'تم — رقم الملف الآن $code.\n'
          '⚠️ هذا الرقم كان لملف محذوف سابقاً — إن كانت بطاقته القديمة '
          'مطبوعة وبيد أحد، فمسحها سيفتح هذا الملف الجديد. اطبع بطاقة جديدة';
    case SetFileCodeOutcome.noSuchPatient:
      return 'لم يُعثر على هذا الملف — قد يكون أُعيدت تسميته أثناء عملك. '
          'أغلق الملف وافتحه من جديد';
    case SetFileCodeOutcome.stale:
      return 'تغيّر رقم الملف أثناء عملك — لم نكتب فوق التغيير الأحدث. '
          'أغلق النافذة وافتح الملف من جديد ثم راجع الرقم';
    case SetFileCodeOutcome.readOnly:
      return 'التطبيق في وضع القراءة لانتهاء الاشتراك — جدّد الاشتراك '
          'ليعود التعديل. والقراءة والتصدير يعملان الآن';
    case SetFileCodeOutcome.writeFailed:
      return 'تعذّر الحفظ — تحقق من مساحة الجهاز ثم أعد المحاولة، '
          'وإن تكرر فأبلغ الدعم';
  }
}

/// 🔴 هل هذا الرقمُ يحمله **مريضٌ آخر** أيضاً؟ — للعرض لا للحسم.
///
/// يُقرأ استعلاماً واحداً بالرقم (لا مسحاً لكلِّ المرضى)، فيصلح للعرض في
/// بطاقةٍ تُفتح. ⚠️ **ولا يُستدعى في `build` متكرّر**: العرضُ الدائمُ في
/// الترويسة يُبنى من قائمةٍ محسوبةٍ مرّةً (انظر `file_code_duplicates.dart`).
List<String> otherHoldersOf(WidgetRef ref, String code, String selfId) {
  try {
    final rows = ref.read(reposProvider).patients.byFileCode(code);
    final names = <String>{};
    for (final r in rows) {
      final id = '${r['id'] ?? ''}';
      if (id == selfId) continue;
      final n = '${r['name'] ?? ''}'.trim();
      if (n.isNotEmpty) names.add(n);
    }
    final out = names.toList()..sort();
    return out;
  } catch (_) {
    return const [];
  }
}

/// بطاقةُ إدخالِ رقمٍ يدوياً — للمنحِ لأوّل مرّةٍ أو لتعديلِ رقمٍ قائم.
///
/// [patientId] معرّفُ صفّ المريض الدقيق — لا الاسم المعروض.
/// [onChanged] يُنادى بعد تغييرٍ ناجحٍ فتُحدِّث الشاشةُ نفسَها.
Future<void> showManualFileCodeSheet(
  BuildContext context,
  WidgetRef ref, {
  required String patientId,
  VoidCallback? onChanged,
}) async {
  // وضعُ القراءة أوّلاً — يشرح ويمنع قبل أن يكتب المالكُ حرفاً فيُهدر وقته.
  if (blockedByReadOnly(context, ref)) return;

  final repos = ref.read(reposProvider);
  final row = repos.patients.getById(patientId);
  final current = normalizeFileCode('${row?['file_code'] ?? ''}');
  final others = current == null
      ? const <String>[]
      : otherHoldersOf(ref, current, patientId);

  final ctl = TextEditingController(text: current ?? '');
  final entered = await showDialog<String>(
    context: context,
    builder: (dCtx) => AlertDialog(
      key: const Key('file-code-manual'),
      title: Text(
        current == null ? 'منح رقم ملف بنفسك' : 'تعديل رقم الملف',
        style: const TextStyle(fontSize: 14),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (current != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'الرقم الحالي: $current',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            // 🔴 تنبيهُ التكرار — إخبارٌ فقط، ولا زرَّ دمجٍ هنا إطلاقاً.
            if (others.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'تنبيه: هذا الرقم يحمله أيضاً: ${others.join(" · ")}.\n'
                  'لم يُدمج شيء ولن يُدمج تلقائياً — غيّر رقم أحدهما '
                  'ليصبح لكل ملف رقمه.',
                  key: const Key('file-code-manual-dup'),
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: GlassColors.of(context).red,
                  ),
                ),
              ),
            const Text(
              'اكتب الرقم كما هو مطبوع على البطاقة — أرقام ثم حرفان، '
              'مثل 102AB.',
              style: TextStyle(fontSize: 12.5, height: 1.7),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const Key('file-code-manual-field'),
              controller: ctl,
              autofocus: true,
              textInputAction: TextInputAction.done,
              textCapitalization: TextCapitalization.characters,
              // ⚠️ الترشيحُ **لا يمنع** الأرقامَ العربية: `normalizeFileCode`
              //  يطبّعها. والمنعُ هنا للمحارف التي لا معنى لها في رقمٍ فقط.
              inputFormatters: [
                FilteringTextInputFormatter.deny(RegExp(r'[\s\n]')),
              ],
              decoration: const InputDecoration(
                labelText: 'رقم الملف',
                hintText: '102AB',
                isDense: true,
              ),
              onSubmitted: (v) => Navigator.pop(dCtx, v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('file-code-manual-cancel'),
          onPressed: () => Navigator.pop(dCtx),
          child: const Text('إلغاء'),
        ),
        TextButton(
          key: const Key('file-code-manual-ok'),
          onPressed: () => Navigator.pop(dCtx, ctl.text),
          child: Text(current == null ? 'منح' : 'تغيير'),
        ),
      ],
    ),
  );

  if (entered == null || !context.mounted) return;

  final code = normalizeFileCode(entered);
  if (code == null) {
    showAppToast(
      context,
      fileCodeOutcomeMessage(SetFileCodeOutcome.badFormat, ''),
    );
    return;
  }
  if (code == current) {
    showAppToast(
      context,
      fileCodeOutcomeMessage(SetFileCodeOutcome.unchanged, code),
    );
    return;
  }

  // 🔴 **تأكيدٌ ثانٍ عند الاستبدالِ وحدَه.** الورقُ المطبوعُ لا يُستدعى من
  //  الجيوب، فإبطالُ بطاقةٍ قائمةٍ قرارٌ يُقال صريحاً قبل وقوعه. والمنحُ
  //  لأوّل مرّةٍ لا يُبطل شيئاً ⇒ لا تأكيدَ له (وإلا صار التأكيدُ ضجيجاً
  //  يُنقر بلا قراءة).
  if (current != null) {
    final ok = await showDialog<bool>(
      context: context,
      builder: (cCtx) => AlertDialog(
        key: const Key('file-code-manual-confirm'),
        title: const Text('تأكيد تغيير الرقم', style: TextStyle(fontSize: 14)),
        content: Text(
          'رقم هذا الملف سيصبح $code بدل $current.\n\n'
          'البطاقة المطبوعة القديمة لن تفتح هذا الملف بعد التغيير — '
          'اطبع بطاقة جديدة وأعطها للمريض.\n\n'
          'ولا يتغيّر أي مبلغ ولا سجل — الرقم مفتاح بحث فقط.',
          style: const TextStyle(fontSize: 12.5, height: 1.7),
        ),
        actions: [
          TextButton(
            key: const Key('file-code-manual-confirm-no'),
            onPressed: () => Navigator.pop(cCtx, false),
            child: const Text('تراجع'),
          ),
          TextButton(
            key: const Key('file-code-manual-confirm-yes'),
            onPressed: () => Navigator.pop(cCtx, true),
            child: const Text('نعم، غيّر الرقم'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
  }

  final outcome = repos.patients.setFileCodeManually(
    patientId,
    code,
    expectedCurrentCode: current,
    requireExpectedCurrent: true,
  );
  if (fileCodeOutcomeIsSuccess(outcome)) {
    ref.read(patientsRevProvider.notifier).state++;
    onChanged?.call();
  }
  if (context.mounted) {
    showAppToast(context, fileCodeOutcomeMessage(outcome, code));
  }
}
