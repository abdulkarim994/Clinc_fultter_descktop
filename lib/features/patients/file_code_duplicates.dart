/// Duplicate-code registry holders. Display names are never identifiers;
/// explicit merge is offered only for exactly two actual rows, never automatic.
library;

import '../../core/theme/phone_glass_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/device/hardware_id.dart' show HardwareId;
import '../../core/file_code.dart' show FileCodeSweep, normalizeFileCode;
import '../../core/utils/ar_normalize.dart' show normPhone;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../settings/readonly_notice.dart' show blockedByReadOnly;
import 'open_patient_profile.dart' show openPatientProfileByName;
import 'patient_merge.dart' show MergeEntry, listMerges;
import 'patient_merge_ui.dart'
    show confirmUnmerge, showMergeSheet, patientMergeLabel;
import 'file_code_status.dart' show FileCodeReportKind, fileCodeReport;
import 'patients_tab.dart' show patientsRevProvider;

/// 🔴 م390 — نصُّ ما يُقال بعد الترقيم — **ولا يقول «تمّ» إلا إن تمّ**.
///
/// بلاغُ المالك المقيس بصورة: «ملفات بلا رقم: 1010» وتحتها «كل الملفات لها
/// أرقام — لا شيء ينتظر». والسببُ أنّ الرسالةَ كانت تُبنى على «صفرُ ممنوح»
/// وحدَه، وهو يقع أيضاً حين **يُمنع** الترقيم. ⇒ تُبنى الآن على الحصيلة
/// كاملةً وعلى ما بقي فعلاً على الشاشة.
String sweepMessage(FileCodeSweep out, {required int remaining}) {
  if (out.readOnly) {
    return 'لم يُرقَّم شيء — الاشتراك منتهٍ والتطبيق في وضع القراءة. '
        'جدّد الاشتراك ليعود الترقيم، والقراءة والتصدير يعملان الآن';
  }
  if (out.granted > 0 && out.blocked == 0) {
    return 'مُنح رقم لـ${out.granted} ملفاً. وإن بقي شيء فأعد الضغط';
  }
  if (out.granted > 0) {
    return 'مُنح رقم لـ${out.granted} ملفاً، و${out.blocked} ملفاً لم يُقبل '
        'الكتابة عليه — غالباً عيادة غير مفعّلة في خطتك. فعّلها من الاشتراك '
        'ثم أعد الضغط';
  }
  if (out.blocked > 0) {
    return 'لم يُرقَّم شيء: ${out.blocked} ملفاً لم يُقبل الكتابة عليه — '
        'غالباً عيادة غير مفعّلة في خطتك. فعّلها من الاشتراك ثم أعد الضغط';
  }
  // صفرُ ممنوحٍ وصفرُ عصيٍّ: إمّا لا شيءَ ينتظر فعلاً، وإمّا بقي شيءٌ
  // ولم يُلمس — ولا يُقال «تمّ» في الثانية.
  if (remaining > 0) {
    return 'لم يتغيّر شيء ولا يزال $remaining ملفاً بلا رقم — '
        'أعد فتح الصفحة، وإن تكرر فأبلغ الدعم';
  }
  return 'كل الملفات لها أرقام — لا شيء ينتظر';
}

/// لوحةُ أرقام الملفّات — تُركَّب في الإعدادات على المنصّتين معاً.
class FileCodesSection extends ConsumerStatefulWidget {
  const FileCodesSection({super.key});

  @override
  ConsumerState<FileCodesSection> createState() => _FileCodesSectionState();
}

class _FileCodesSectionState extends ConsumerState<FileCodesSection> {
  Map<String, List<Map<String, Object?>>> _dups = const {};
  int _missing = 0;
  bool _busy = false;
  List<MergeEntry> _merges = const [];
  // م414 — حالة القياس صريحة: loading أولاً، ثم data أو error. لا «كل الملفات
  // لها أرقام» بعد فشل قراءة.
  FileCodeReportKind _status = FileCodeReportKind.loading;

  @override
  void initState() {
    super.initState();
    // مسحٌ **مرّةً واحدةً** عند الفتح لا في `build`.
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  void _measure() {
    if (!mounted) return;
    try {
      final repos = ref.read(reposProvider);
      // S2-B — عمودان فقط (id, file_code) بلا فكِّ كتلة JSON لكلِّ مريض.
      final registry = repos.patients.fileCodeColumn();
      final dups = <String, List<Map<String, Object?>>>{};
      for (final entry in repos.patients.duplicateFileCodes().entries) {
        final holders = <String, Map<String, Object?>>{
          for (final row in repos.patients.byFileCode(entry.key))
            '${row['id']}': row,
        };
        // byFileCode is an exact stored-code query; duplicateFileCodes groups
        // normalized codes. Include legacy formatting variants without changing
        // repository signatures or silently dropping a third holder.
        if (holders.length != entry.value.length) {
          final ids = <String>[
            for (final row in registry)
              if (normalizeFileCode('${row['file_code'] ?? ''}') == entry.key)
                '${row['id']}',
          ];
          for (final row in repos.patients.registryByIds(ids)) {
            holders['${row['id']}'] = row;
          }
        }
        if (holders.length >= 2) dups[entry.key] = holders.values.toList();
      }
      // م414 — العدُّ بالتعريف الموحّد: فارغٌ صرفٌ يُرقَّم، والقديم/الملتبس
      // يُعرض للمراجعة لا يُحسب مرقّماً.
      final tally = fileCodeReport(
        rows: [
          for (final r in registry) {'file_code': r['file_code']},
        ],
      ).tally!;
      if (!mounted) return;
      setState(() {
        _dups = dups;
        _missing = tally.empty;
        _merges = listMerges(repos);
        _status = FileCodeReportKind.data;
      });
    } catch (_) {
      // م414 — تعذُّرُ القراءةِ حالةٌ معلنة، لا «كل الملفات لها أرقام» كاذبة.
      if (!mounted) return;
      setState(() => _status = FileCodeReportKind.error);
    }
  }

  /// ترقيمُ الباقين الآن بطلبِ المالك — نفسُ المفردةِ التي تعمل تلقائياً.
  ///
  /// 🔴 وهي **إضافيّةٌ لا بديل**: الترقيمُ يعمل تلقائياً بعد كلِّ مزامنة
  /// (م387)، وهذا الزرُّ لمن يريد أن يرى الرقمَ يتحرّك أمامه الآن.
  Future<void> _assignRest() async {
    if (blockedByReadOnly(context, ref)) return;
    setState(() => _busy = true);
    FileCodeSweep? out;
    try {
      out = ref
          .read(reposProvider)
          .patients
          .assignMissingFileCodes(fingerprint: HardwareId.raw ?? '');
    } catch (_) {
      out = null;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (out == null) {
      showAppToast(
        context,
        'تعذّر الترقيم — أعد المحاولة، وإن تكرر فأبلغ الدعم',
      );
      return;
    }
    ref.read(patientsRevProvider.notifier).state++;
    _measure();
    showAppToast(context, sweepMessage(out, remaining: _missing));
  }

  @override
  Widget build(BuildContext context) {
    final t = TextStyle(
      fontSize: 12.5,
      height: 1.7,
      color: GlassColors.of(context).ink,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'رقم الملف بطاقة قصيرة يحملها المريض، تُفتح بها صفحته بالمسح '
            'أو بكتابة الرقم — بدل البحث بالاسم الذي يتشابه ويتغيّر.',
            style: t,
          ),
          const SizedBox(height: 14),

          // ① كم ملفاً بلا رقم — م414: حالات القياس صريحة (loading/error/data).
          if (_status == FileCodeReportKind.loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Text(
                'يجري فحص أرقام الملفات…',
                key: Key('fc-loading'),
                style: TextStyle(fontSize: 13),
              ),
            )
          else if (_status == FileCodeReportKind.error)
            Row(
              children: [
                Icon(
                  Icons.error_outline_rounded,
                  size: 18,
                  color: GlassColors.of(context).red,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'تعذّر فحص أرقام الملفات الآن — أعد فتح الصفحة، '
                    'وإن تكرر فأبلغ الدعم.',
                    key: Key('fc-error'),
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            )
          else
            Row(
              children: [
                Icon(
                  _missing == 0
                      ? Icons.check_circle_rounded
                      : Icons.pending_rounded,
                  size: 18,
                  color: _missing == 0
                      ? GlassColors.of(context).brandIcon
                      : GlassColors.of(context).mut,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _missing == 0
                        ? 'كل الملفات لها أرقام'
                        : 'ملفات بلا رقم: $_missing',
                    key: const Key('fc-missing-count'),
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                if (_missing > 0)
                  TextButton(
                    key: const Key('fc-assign-rest'),
                    onPressed: _busy ? null : _assignRest,
                    child: Text(_busy ? '...' : 'رقّمها الآن'),
                  ),
              ],
            ),
          if (_missing > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2, right: 26),
              child: Text(
                'وهي تُرقَّم وحدها بعد كل مزامنة — الزر لمن يريدها الآن.',
                style: TextStyle(
                  fontSize: 11.5,
                  color: GlassColors.of(context).mut,
                ),
              ),
            ),

          const SizedBox(height: 18),
          Divider(height: 1, color: GlassColors.of(context).line),
          const SizedBox(height: 14),

          // ② الأرقامُ المتكرّرة — إخبارٌ لا حسم
          Row(
            children: [
              Icon(
                _dups.isEmpty
                    ? Icons.check_circle_rounded
                    : Icons.error_outline_rounded,
                size: 18,
                color: _dups.isEmpty
                    ? GlassColors.of(context).brandIcon
                    : GlassColors.of(context).red,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _dups.isEmpty
                      ? 'لا رقم مكرر — كل رقم لملف واحد'
                      : 'أرقام يحملها أكثر من ملف: ${_dups.length}',
                  key: const Key('fc-dup-count'),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: _dups.isEmpty ? null : GlassColors.of(context).red,
                  ),
                ),
              ),
            ],
          ),
          if (_dups.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              'يحدث هذا حين يمنح جهازان الرقم نفسه وهما مقطوعان عن الشبكة، '
              'أو حين تُدخل رقماً يدوياً موجوداً على جهاز آخر.\n\n'
              'لم يُدمج شيء ولن يُدمج تلقائياً — أنت من يقرر.\n'
              'إن كانا مريضين مختلفين: افتح أحدهما وغيّر رقمه من «تعديل رقم '
              'الملف» واطبع له بطاقة جديدة.\n'
              'وإن كانا نفس المريض بملفين: اضغط «دمج الملفين» واختر أيهما '
              'يبقى بعد مراجعة الهاتفين؛ يبقى الرقم المشترك — والدمج قابل للفك.',
              key: const Key('fc-dup-note'),
              style: t,
            ),
            const SizedBox(height: 10),
            for (final e in _dups.entries)
              Container(
                key: Key('fc-dup-${e.key}'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: GlassColors.of(context).surface2,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: GlassColors.of(context).line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'الرقم ${e.key}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 4),
                    // مسلكٌ إلى كلِّ ملفٍّ ليقرّر المالكُ — لا زرَّ دمج.
                    for (final patient in e.value)
                      InkWell(
                        key: Key('fc-holder-${patient['id']}'),
                        onTap: () => openPatientProfileByName(
                          context,
                          ref,
                          '${patient['name'] ?? ''}',
                          patientId: '${patient['id'] ?? ''}',
                          phone: '${patient['phone'] ?? ''}',
                          clinic: '${patient['clinic'] ?? ''}',
                          identity: normPhone(patient['phone']).isEmpty
                              ? 'none'
                              : 'p:${normPhone(patient['phone'])}',
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Icon(
                                Icons.person_rounded,
                                size: 14,
                                color: GlassColors.of(context).mut,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  patientMergeLabel(patient),
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: GlassColors.of(context).brandText,
                                  ),
                                ),
                              ),
                              Icon(
                                Icons.chevron_left_rounded,
                                size: 16,
                                color: GlassColors.of(context).mut,
                              ),
                            ],
                          ),
                        ),
                      ),
                    // Conservative two-holder flow. Both actual IDs and both
                    // phones are reviewed in the sheet, even for identical names.
                    if (e.value.length == 2 &&
                        '${e.value[0]['id'] ?? ''}'.isNotEmpty &&
                        '${e.value[1]['id'] ?? ''}'.isNotEmpty &&
                        e.value[0]['id'] != e.value[1]['id'])
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          key: Key('fc-merge-${e.key}'),
                          onPressed: () => showMergeSheet(
                            context,
                            ref,
                            patientIdA: '${e.value[0]['id']}',
                            patientIdB: '${e.value[1]['id']}',
                            onDone: _measure,
                          ),
                          child: const Text('دمج الملفين'),
                        ),
                      )
                    else
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          'ثلاثة ملفات أو أكثر بنفس الرقم — غيّر رقم أحدها '
                          'أولاً ليصبح الدمج ممكناً بين ملفين واضحين.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: GlassColors.of(context).mut,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 6),
          ],

          // ══════════════════════════════════════════════════════════════
          //  ③ عمليّاتُ الدمجِ على هذا الجهاز — ومسلكُ الفكّ
          // ══════════════════════════════════════════════════════════════
          if (_merges.isNotEmpty) ...[
            const SizedBox(height: 6),
            Divider(height: 1, color: GlassColors.of(context).line),
            const SizedBox(height: 14),
            const Text(
              'عمليات الدمج',
              key: Key('fc-merges-title'),
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 4),
            Text(
              'فك الدمج يعمل من الجهاز الذي دمجت عليه — لأن سجل الدمج '
              'يبقى على هذا الجهاز ولا يُرفع، فلا يشغل من مساحة حسابك شيئاً.',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.6,
                color: GlassColors.of(context).mut,
              ),
            ),
            const SizedBox(height: 8),
            for (final m in _merges)
              Container(
                key: Key('fc-merge-row-${m.id}'),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: GlassColors.of(context).surface2,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: GlassColors.of(context).line),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '«${m.fromName}» ← «${m.intoName}»',
                            style: const TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            m.undone
                                ? 'مفكوك'
                                : 'الرقم الباقي: '
                                      '${m.keptCode.isEmpty ? "بلا رقم" : m.keptCode}',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: GlassColors.of(context).mut,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!m.undone)
                      TextButton(
                        key: Key('fc-unmerge-${m.id}'),
                        onPressed: () => confirmUnmerge(
                          context,
                          ref,
                          entry: m,
                          onDone: _measure,
                        ),
                        child: const Text('فك الدمج'),
                      ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}
