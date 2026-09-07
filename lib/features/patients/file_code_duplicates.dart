/// ============================================================================
///  م388 — لوحةُ «أرقام الملفّات»: كم بلا رقم، وأيُّ رقمٍ تكرّر — **إخبارٌ**
/// ============================================================================
///
///  مطلبُ المرحلة الثانية بحرفه من الخطّة التي أقرّها المالك:
///  «تنبيهٌ حين يتكرّر رقمٌ لمريضَين — **إخبارٌ فقط، بلا أيِّ دمج**. ترى
///  بعينك أين تحدث الحالاتُ فعلاً، قبل أن نبني الدمج».
///
///  🔴 ولذلك في هذا الملفِّ **صفرُ أزرارِ حسم**: لا «ادمج» ولا «احذف» ولا
///  «وحّد». كلُّ ما فيه عرضٌ وشرحٌ ومسلكٌ إلى الملفّ ليقرّر المالكُ بنفسه.
///  والدمجُ مرحلةٌ ثالثةٌ تلزمها شواهدُ تكافؤٍ ماليٍّ على عيّنة م222.
///
///  ⚠️ **ولماذا لوحةٌ لا إشعارٌ ينبثق بعد كلِّ مزامنة**
///  ─────────────────────────────────────────────────
///  التكرارُ حالةٌ **قائمةٌ لا حادثة**: تبقى حتى يغيّر المالكُ رقماً. فإشعارٌ
///  بعد كلِّ مزامنةٍ يعني إشعاراً كلَّ دقائقَ عن الحالة نفسِها — وهذا يُدرَّب
///  المستخدمُ على إغلاقه بلا قراءةٍ فيضيع التنبيهُ الحقيقيُّ حين يقع.
///  فالمكانُ الصحيح: **عدّادٌ ظاهرٌ في مكانٍ ثابتٍ** يُفتح حين يشاء.
///
///  ⚠️ **وأداءٌ مقيسُ الحدّ**: [duplicateFileCodes] تمسح صفوفَ المرضى
///  (١٥٠٠ عند المالك) مرّةً عند بناء هذه اللوحة **لا في `build` متكرّر**،
///  ولا تُقرأ من ترويسة ملفٍّ تُبنى مع كلِّ إطار.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/device/hardware_id.dart' show HardwareId;
import '../../core/theme/app_theme.dart' show BrandColors;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../settings/readonly_notice.dart' show blockedByReadOnly;
import 'open_patient_profile.dart' show openPatientProfileByName;
import 'patients_tab.dart' show patientsRevProvider;

/// لوحةُ أرقام الملفّات — تُركَّب في الإعدادات على المنصّتين معاً.
class FileCodesSection extends ConsumerStatefulWidget {
  const FileCodesSection({super.key});

  @override
  ConsumerState<FileCodesSection> createState() => _FileCodesSectionState();
}

class _FileCodesSectionState extends ConsumerState<FileCodesSection> {
  Map<String, List<String>> _dups = const {};
  int _missing = 0;
  bool _busy = false;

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
      final dups = repos.patients.duplicateFileCodes();
      var missing = 0;
      for (final r in repos.patients.getAll()) {
        final c = '${r['file_code'] ?? ''}'.trim();
        if (c.isEmpty) missing++;
      }
      if (!mounted) return;
      setState(() {
        _dups = dups;
        _missing = missing;
      });
    } catch (_) {
      // لوحةُ عرضٍ — تعذُّرُ القراءةِ لا يُسقط الإعدادات كلَّها.
    }
  }

  /// ترقيمُ الباقين الآن بطلبِ المالك — نفسُ المفردةِ التي تعمل تلقائياً.
  ///
  /// 🔴 وهي **إضافيّةٌ لا بديل**: الترقيمُ يعمل تلقائياً بعد كلِّ مزامنة
  /// (م387)، وهذا الزرُّ لمن يريد أن يرى الرقمَ يتحرّك أمامه الآن.
  Future<void> _assignRest() async {
    if (blockedByReadOnly(context, ref)) return;
    setState(() => _busy = true);
    var n = 0;
    try {
      n = ref.read(reposProvider).patients.assignMissingFileCodes(
            fingerprint: HardwareId.raw ?? '',
          );
    } catch (_) {
      n = -1;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (n >= 0) {
      ref.read(patientsRevProvider.notifier).state++;
      _measure();
      showAppToast(
        context,
        n == 0
            ? 'كل الملفات لها أرقام — لا شيء ينتظر'
            : 'مُنح رقم لـ$n ملفاً. وإن بقي شيء فأعد الضغط',
      );
    } else {
      showAppToast(context,
          'تعذّر الترقيم — تحقق من مساحة الجهاز ثم أعد المحاولة');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = TextStyle(fontSize: 12.5, height: 1.7, color: BrandColors.ink);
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

          // ① كم ملفاً بلا رقم
          Row(
            children: [
              Icon(
                _missing == 0
                    ? Icons.check_circle_rounded
                    : Icons.pending_rounded,
                size: 18,
                color: _missing == 0 ? BrandColors.brandIcon : BrandColors.mut,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _missing == 0
                      ? 'كل الملفات لها أرقام'
                      : 'ملفات بلا رقم: $_missing',
                  key: const Key('fc-missing-count'),
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w800),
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
                style: TextStyle(fontSize: 11.5, color: BrandColors.mut),
              ),
            ),

          const SizedBox(height: 18),
          Divider(height: 1, color: BrandColors.line),
          const SizedBox(height: 14),

          // ② الأرقامُ المتكرّرة — إخبارٌ لا حسم
          Row(
            children: [
              Icon(
                _dups.isEmpty
                    ? Icons.check_circle_rounded
                    : Icons.error_outline_rounded,
                size: 18,
                color: _dups.isEmpty ? BrandColors.brandIcon : BrandColors.red,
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
                    color: _dups.isEmpty ? null : BrandColors.red,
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
              'لم يُدمج شيء ولن يُدمج تلقائياً. افتح أحد الملفين وغيّر رقمه '
              'من «تعديل رقم الملف»، واطبع له بطاقة جديدة.',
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
                  color: BrandColors.surface2,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: BrandColors.line),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('الرقم ${e.key}',
                        style: const TextStyle(
                            fontSize: 12.5, fontWeight: FontWeight.w900)),
                    const SizedBox(height: 4),
                    // مسلكٌ إلى كلِّ ملفٍّ ليقرّر المالكُ — لا زرَّ دمج.
                    for (final n in e.value)
                      InkWell(
                        onTap: () =>
                            openPatientProfileByName(context, ref, n),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Icon(Icons.person_rounded,
                                  size: 14, color: BrandColors.mut),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(n,
                                    style: TextStyle(
                                        fontSize: 12.5,
                                        color: BrandColors.brandText)),
                              ),
                              Icon(Icons.chevron_left_rounded,
                                  size: 16, color: BrandColors.mut),
                            ],
                          ),
                        ),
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
