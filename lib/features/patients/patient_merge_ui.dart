/// ============================================================================
///  م389/د — واجهةُ الدمجِ وفكِّه: **المالكُ يختار، والتطبيقُ ينفّذ ويشرح**
/// ============================================================================
///
///  مطلبُ المالك بحرفه: «لو بدي ادمج ملفين بملف واحد خيار إضافي واختار رقم
///  ملف واحد منهم **انا بختاره**».
///
///  ⇒ سؤالان صريحان لا افتراضان:
///   ① **أيُّ ملفٍّ يبقى؟** (وجهةُ الدمج)
///   ② **أيُّ رقمٍ يبقى؟** — ولا يُخترع رقمٌ ثالثٌ ولا يُختار عن المالك.
///
///  🔴 ولماذا يُعرض العددُ قبل التنفيذ
///  ─────────────────────────────────
///  «سيُنقل 47 سجلاً و3 ديون» يجعل خطأَ الاختيارِ مرئياً **قبل** وقوعه: من
///  اختار ملفاً خطأً يرى رقماً لا يتوقّعه فيتراجع. وزرُّ دمجٍ بلا عددٍ
///  يجعل الخطأَ يُكتشف بعد وقوعه.
///
///  ⚠️ **والدمجُ قابلٌ للفكّ** — ولذلك يكفيه تأكيدٌ واحدٌ واضحٌ لا تأكيدان:
///  التأكيدُ المضاعَفُ على فعلٍ يُفكّ يُدرَّب المستخدمُ على النقر بلا قراءة،
///  فيضيع أثرُه على الأفعالِ التي لا تُفكّ فعلاً.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../settings/readonly_notice.dart' show blockedByReadOnly;
import 'patient_merge.dart';
import 'patients_tab.dart' show patientsRevProvider;

const Map<String, String> _tableLabels = {
  'records': 'سجل',
  'prosthetics': 'تركيبة',
  'debts': 'دين',
  'appointments': 'موعد',
  'xrays': 'صورة أشعة',
  'queue': 'حجز بالدور',
};

/// وصفٌ بشريٌّ لما سينتقل — «47 سجلاً · 3 ديون · صورتا أشعة».
String describeMergeRows(Map<String, int> perTable) {
  if (perTable.isEmpty) return 'لا سجلات — الملف الذاهب فارغ';
  final parts = <String>[];
  for (final t in kPatientLinkedTables) {
    final n = perTable[t.entity] ?? 0;
    if (n > 0) parts.add('$n ${_tableLabels[t.entity] ?? t.entity}');
  }
  return parts.join(' · ');
}

/// بطاقةُ الدمج — تُفتح بملفَّين مرشَّحَين (من لوحة الأرقام المتكرّرة).
Future<void> showMergeSheet(
  BuildContext context,
  WidgetRef ref, {
  required String nameA,
  required String nameB,
  VoidCallback? onDone,
}) async {
  if (blockedByReadOnly(context, ref)) return;
  final repos = ref.read(reposProvider);

  // الوجهةُ الافتراضيّةُ الأولى، ويبدّلها المالكُ بضغطةٍ واحدة.
  var keepName = nameB;
  // 🔴 الحالةُ **محليّةٌ داخل الإغلاق** لا متغيّرٌ عامّ: كتبتُها أوّلاً
  //  عامّةً — وذلك يجعل اختيارَ فتحةٍ يتسرّب إلى الفتحةِ التالية، فيُدمج
  //  المالكُ برقمٍ لم يختره في هذه المرّة. حالةُ حوارٍ لا تُخزَّن عالمياً.
  String? pickedCode;
  final result = await showDialog<({String into, String code})>(
    context: context,
    builder: (dCtx) => StatefulBuilder(
      builder: (sCtx, setLocal) {
        final gone = keepName == nameA ? nameB : nameA;
        final pv = previewMerge(repos, from: gone, into: keepName);
        final codes = <String>{
          if (pv.fromCode != null) pv.fromCode!,
          if (pv.intoCode != null) pv.intoCode!,
        }.toList()
          ..sort();
        return AlertDialog(
          key: const Key('merge-sheet'),
          title: const Text('دمج ملفين في ملف واحد',
              style: TextStyle(fontSize: 14)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('أي ملف يبقى؟ ينتقل إليه كل شيء من الآخر.',
                    style: TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w800)),
                // اختيارٌ واحدٌ بعلامةٍ ظاهرة — لا `RadioListTile`
                // (`groupValue`/`onChanged` مهجورتان في هذه النسخة لصالح
                // `RadioGroup`)، وهذا **النمطُ القائمُ في المشروع** سلفاً
                // في `salaries_section.dart` فلا نُدخل نمطاً ثالثاً.
                for (final n in [nameA, nameB])
                  ListTile(
                    key: Key('merge-keep-$n'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    onTap: () => setLocal(() => keepName = n),
                    leading: Icon(
                      keepName == n
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 18,
                      color: keepName == n
                          ? GlassColors.of(context).brandIcon
                          : GlassColors.of(context).mut,
                    ),
                    title: Text(n, style: const TextStyle(fontSize: 12.5)),
                  ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: GlassColors.of(context).surface2,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('سينتقل من ملف «$gone»:',
                          style: const TextStyle(fontSize: 12)),
                      const SizedBox(height: 3),
                      Text(describeMergeRows(pv.perTable),
                          key: const Key('merge-preview'),
                          style: const TextStyle(
                              fontSize: 12.5, fontWeight: FontWeight.w900)),
                    ],
                  ),
                ),
                if (pv.medicalConflict)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'للملفين معلومات طبية. تبقى معلومات الملف الذي اخترت '
                      'إبقاءه، ومعلومات الآخر محفوظة ولا تُمحى — تعود إن '
                      'فككت الدمج.',
                      key: const Key('merge-medical-note'),
                      style: TextStyle(
                          fontSize: 11.5, height: 1.6, color: GlassColors.of(context).mut),
                    ),
                  ),
                const SizedBox(height: 12),
                const Text('وأي رقم ملف يبقى؟',
                    style: TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w800)),
                if (codes.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('لا رقم لأي منهما — يبقى بلا رقم',
                        style:
                            TextStyle(fontSize: 12, color: GlassColors.of(context).mut)),
                  ),
                for (final c in codes)
                  ListTile(
                    key: Key('merge-code-$c'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    onTap: () => setLocal(() => pickedCode = c),
                    leading: Icon(
                      (pickedCode ?? codes.first) == c
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 18,
                      color: (pickedCode ?? codes.first) == c
                          ? GlassColors.of(context).brandIcon
                          : GlassColors.of(context).mut,
                    ),
                    title: Text(
                      c == pv.intoCode && c == pv.fromCode
                          ? '$c (رقم الملفين)'
                          : c == pv.intoCode
                              ? '$c (رقم «$keepName»)'
                              : '$c (رقم «$gone»)',
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                if (codes.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'البطاقة المطبوعة التي رقمها لن يبقى تتوقف عن فتح '
                      'الملف — اطبع بطاقة جديدة بالرقم الباقي.',
                      style: TextStyle(
                          fontSize: 11.5, height: 1.6, color: GlassColors.of(context).red),
                    ),
                  ),
                const SizedBox(height: 10),
                Text(
                  'ولا يتغير أي مبلغ ولا يُحذف أي سجل — كل شيء ينتقل كما هو. '
                  'ويمكنك فك الدمج من نفس الصفحة.',
                  style: TextStyle(
                      fontSize: 11.5, height: 1.6, color: GlassColors.of(context).mut),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              key: const Key('merge-cancel'),
              onPressed: () => Navigator.pop(dCtx),
              child: const Text('إلغاء'),
            ),
            TextButton(
              key: const Key('merge-ok'),
              onPressed: pv.bothExist
                  ? () => Navigator.pop(dCtx, (
                        into: keepName,
                        code: codes.isEmpty ? '' : (pickedCode ?? codes.first),
                      ))
                  : null,
              child: const Text('دمج'),
            ),
          ],
        );
      },
    ),
  );
  if (result == null || !context.mounted) return;

  final gone = result.into == nameA ? nameB : nameA;
  final out = mergePatients(repos,
      from: gone, into: result.into, keptCode: result.code);
  if (out.outcome == MergeOutcome.done) {
    ref.read(patientsRevProvider.notifier).state++;
    onDone?.call();
  }
  if (context.mounted) {
    showAppToast(context,
        mergeOutcomeMessage(out.outcome, rows: out.rows, into: result.into));
  }
}

/// 🔴 فكُّ الدمج — بتأكيدٍ يقول صريحاً ما **لا** يعود.
Future<void> confirmUnmerge(
  BuildContext context,
  WidgetRef ref, {
  required MergeEntry entry,
  VoidCallback? onDone,
}) async {
  if (blockedByReadOnly(context, ref)) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dCtx) => AlertDialog(
      key: const Key('unmerge-confirm'),
      title: const Text('فك الدمج', style: TextStyle(fontSize: 14)),
      content: Text(
        'يعود ملف «${entry.fromName}» بكل ما كان له قبل الدمج، ويعود رقم '
        'كل ملف إلى ما كان.\n\n'
        'وما أُضيف بعد الدمج يبقى في ملف «${entry.intoName}» — لأن التطبيق '
        'لا يخمّن لأي الملفين تنتمي زيارة سُجّلت بعد الدمج.',
        style: const TextStyle(fontSize: 12.5, height: 1.7),
      ),
      actions: [
        TextButton(
          key: const Key('unmerge-no'),
          onPressed: () => Navigator.pop(dCtx, false),
          child: const Text('تراجع'),
        ),
        TextButton(
          key: const Key('unmerge-yes'),
          onPressed: () => Navigator.pop(dCtx, true),
          child: const Text('نعم، فك الدمج'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final out = unmergePatients(ref.read(reposProvider), mergeId: entry.id);
  if (out.outcome == UnmergeOutcome.done) {
    ref.read(patientsRevProvider.notifier).state++;
    onDone?.call();
  }
  if (context.mounted) {
    showAppToast(
        context, unmergeOutcomeMessage(out.outcome, rows: out.rows));
  }
}
