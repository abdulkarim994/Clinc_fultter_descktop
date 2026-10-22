/// Explicit two-file merge: exact registry IDs, a shared valid code, and an
/// owner-confirmed direction. Preview is advisory; the writer rechecks at commit.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/file_code.dart' show normalizeFileCode;
import 'patient_identity_guard.dart'
    show PatientIdentitySelection, IdentityDenied;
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

/// Display data is never parsed back into an ID or a name.
String patientMergeLabel(Map<String, Object?> row) =>
    '${row['name'] ?? ''}\n'
    'الهاتف: ${row['phone'] ?? ''} · رقم الملف: ${row['file_code'] ?? ''}';

String? sharedMergeCode(String? a, String? b) {
  final code = normalizeFileCode(a ?? '');
  return code != null && code.isNotEmpty && code == normalizeFileCode(b ?? '')
      ? code
      : null;
}

Future<void> showMergeSheet(
  BuildContext context,
  WidgetRef ref, {
  String? patientIdA,
  String? patientIdB,
  // Compatibility for legacy callers: resolve once without guessing. All new
  // callers supply registry IDs, including same-name/different-phone pairs.
  String nameA = '',
  String nameB = '',
  VoidCallback? onDone,
}) async {
  if (blockedByReadOnly(context, ref)) return;
  final repos = ref.read(reposProvider);
  Map<String, Object?>? a;
  Map<String, Object?>? b;
  try {
    final selection = PatientIdentitySelection(
      repos,
      names: [nameA, nameB],
      ids: [?patientIdA, ?patientIdB],
    );
    a = selection.resolve(nameA, exactId: patientIdA, allowLegacy: true);
    b = selection.resolve(nameB, exactId: patientIdB, allowLegacy: true);
  } on IdentityDenied catch (e) {
    showAppToast(context, 'تعذّر اختيار الملفين: ${e.message}');
    return;
  } catch (_) {
    showAppToast(context, 'تعذّر قراءة الملفين — أعد المحاولة');
    return;
  }
  if (a == null || b == null || a['id'] == b['id']) {
    showAppToast(context, 'اختر ملفين مختلفين واضحين — لم يُدمج شيء');
    return;
  }
  final rows = <String, Map<String, Object?>>{'${a['id']}': a, '${b['id']}': b};
  final idA = '${a['id']}', idB = '${b['id']}';
  var keepId = idB;
  var confirmed = false;
  // م413 — الرقم الباقي يختاره المالك من رقمَي الملفين، لا يُشتقّ تلقائياً.
  // الافتراضي: رقم الملف المُبقى إن وُجد، وإلا رقم الآخر، وإلا فارغ.
  String? chosenCode;
  final result = await showDialog<({String into, String code})>(
    context: context,
    builder: (dCtx) => StatefulBuilder(
      builder: (sCtx, setLocal) {
        final gone = keepId == idA ? idB : idA;
        final pv = previewMerge(repos, from: gone, into: keepId);
        final codeA = normalizeFileCode(pv.fromCode ?? '');
        final codeB = normalizeFileCode(pv.intoCode ?? '');
        // الخيارات المتاحة: رقما الملفين المميزان الصالحان فقط (أو بلا رقم).
        final options = <String>[
          for (final cc in {?codeA, ?codeB}) cc,
        ];
        chosenCode ??= codeB ?? codeA; // الوجهة أولاً ثم الآخر
        // اختيارٌ سابقٌ لم يعد صالحاً لهذا الاتجاه ⇒ أعد التهيئة.
        if (chosenCode != null &&
            options.isNotEmpty &&
            !options.contains(chosenCode)) {
          chosenCode = codeB ?? codeA;
        }
        final String code = options.isEmpty ? '' : (chosenCode ?? '');
        return AlertDialog(
          key: const Key('merge-sheet'),
          title: const Text(
            'دمج ملفين في ملف واحد',
            style: TextStyle(fontSize: 14),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'أي ملف يبقى؟ ينتقل إليه كل شيء من الآخر.',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w800),
                ),
                for (final id in [idA, idB])
                  ListTile(
                    key: Key('merge-keep-$id'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    onTap: () => setLocal(() {
                      keepId = id;
                      confirmed = false;
                    }),
                    leading: Icon(
                      keepId == id
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 18,
                      color: keepId == id
                          ? GlassColors.of(context).brandIcon
                          : GlassColors.of(context).mut,
                    ),
                    title: Text(
                      patientMergeLabel(rows[id]!),
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                const SizedBox(height: 6),
                Text(
                  'سينتقل من ملف «${rows[gone]!['name']}» '
                  '(الهاتف: ${rows[gone]!['phone'] ?? ''}) إلى '
                  '«${rows[keepId]!['name']}» '
                  '(الهاتف: ${rows[keepId]!['phone'] ?? ''}):',
                  key: const Key('merge-direction'),
                  style: const TextStyle(fontSize: 12),
                ),
                Text(
                  describeMergeRows(pv.perTable),
                  key: const Key('merge-preview'),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                if (pv.medicalConflict)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      // م416 — التعارض يُعرض للمراجعة بمفاتيحه، لا يُطمس.
                      'للملفين معلومات طبية متعارضة — راجعها قبل الدمج:\n'
                      '${pv.conflictingKeys.map((k) => '• $k').join('\n')}\n'
                      'تبقى معلومات المُبقى ظاهرة، ومعلومات الآخر محفوظة '
                      'وتعود إن فككت الدمج.',
                      key: const Key('merge-medical-note'),
                      style: const TextStyle(fontSize: 11.5, height: 1.6),
                    ),
                  ),
                const SizedBox(height: 12),
                // م413 — المالك يختار الرقم الباقي حين يحمل الملفان رقمين
                // مختلفين؛ ورقمٌ واحد يُعرض ثابتاً؛ وبلا رقمٍ يُدمجان بلا رقم.
                if (options.length > 1) ...[
                  Text(
                    'أي رقم ملف يبقى بعد الدمج؟',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      color: GlassColors.of(context).brandText,
                    ),
                  ),
                  for (final opt in options)
                    ListTile(
                      key: Key('merge-code-$opt'),
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      onTap: () => setLocal(() => chosenCode = opt),
                      leading: Icon(
                        chosenCode == opt
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 18,
                        color: chosenCode == opt
                            ? GlassColors.of(context).brandIcon
                            : GlassColors.of(context).mut,
                      ),
                      title: Text(
                        'رقم الملف: $opt',
                        style: const TextStyle(fontSize: 12.5),
                      ),
                    ),
                ] else
                  Text(
                    options.isEmpty
                        ? 'لا يحمل أيٌّ من الملفين رقم ملف — سيُدمجان بلا رقم.'
                        : 'رقم الملف الذي سيبقى: ${options.single}',
                    key: const Key('merge-code-status'),
                    style: const TextStyle(fontSize: 12.5),
                  ),
                CheckboxListTile(
                  key: const Key('merge-confirm-pair'),
                  contentPadding: EdgeInsets.zero,
                  value: confirmed,
                  onChanged: (v) => setLocal(() => confirmed = v == true),
                  title: const Text(
                    'راجعت الاسمين والهاتفين: هذان الملفان '
                    'لنفس المريض وأؤكد اتجاه الدمج المختار.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
                const Text(
                  'لا يتغير أي مبلغ ولا يُحذف أي سجل. '
                  'ويمكنك فك الدمج من نفس الصفحة.',
                  style: TextStyle(fontSize: 11.5, height: 1.6),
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
              // م413 — يُفعَّل بتوفر الملفين + تأكيد المراجعة + رقمٍ مختارٍ
              // صالح (أو بلا رقمٍ إن لم يحمل أيٌّ منهما رقماً). code الفارغ
              // مشروعٌ فقط حين options فارغة.
              onPressed: pv.bothExist && confirmed
                  ? () => Navigator.pop(dCtx, (into: keepId, code: code))
                  : null,
              child: const Text('دمج'),
            ),
          ],
        );
      },
    ),
  );
  if (result == null || !context.mounted) return;
  final gone = result.into == idA ? idB : idA;
  // م416 — الموافقة مرتبطة بنسخة المعاينة: تُلتقط البصمة لحظة التأكيد وتُمرَّر
  // للكاتب؛ تغييرٌ من جهاز آخر بعدها يُرفض بـstalePreview وتُعاد المعاينة.
  final fingerprint = mergePreviewFingerprint(
    repos,
    from: gone,
    into: result.into,
  );
  final out = mergePatients(
    repos,
    from: gone,
    into: result.into,
    keptCode: result.code,
    previewFingerprint: fingerprint,
  );
  if (out.outcome == MergeOutcome.stalePreview && context.mounted) {
    // الجهاز الآخر غيّر ملفاً بعد فتح المعاينة — أعد فتحها بنسخةٍ طازجة.
    showAppToast(context, mergeOutcomeMessage(out.outcome));
    return showMergeSheet(
      context,
      ref,
      patientIdA: patientIdA,
      patientIdB: patientIdB,
      nameA: nameA,
      nameB: nameB,
      onDone: onDone,
    );
  }
  if (out.outcome == MergeOutcome.done) {
    ref.read(patientsRevProvider.notifier).state++;
    ref.read(configRevProvider.notifier).state++;
    onDone?.call();
  }
  if (context.mounted) {
    showAppToast(
      context,
      mergeOutcomeMessage(
        out.outcome,
        rows: out.rows,
        into: '${rows[result.into]!['name']}',
      ),
    );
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
    showAppToast(context, unmergeOutcomeMessage(out.outcome, rows: out.rows));
  }
}
