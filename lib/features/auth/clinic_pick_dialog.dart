/// م195 — نافذة اختيار العيادات النشطة **الإلزامية**، مشتركةً بين كل مسار
/// يتغيّر فيه حدُّ الخطة.
///
///  العلّة التي وُلدت منها (بلاغ المالك): إدخالُ كودِ خطةٍ بعيادةٍ واحدة
///  من داخل التطبيق (الإعدادات ← الاشتراك ← تمديد/تجديد) كان يحدّث البطاقة
///  ولا يفرض شيئاً — فتبقى العيادات الخمس مفعَّلةً وتعمل **حتى يُغلق
///  التطبيق ويُفتح** (وقد لا يُغلق لسنة). القاعدة الصحيحة: لحظةَ يتغيّر
///  الحدّ يجب أن تظهر شاشة الاختيار فوراً، أينما كان المستخدم.
///
///  لذلك تعيش النافذة هنا لا داخل البوابة: تناديها البوابة (عند الدخول)،
///  وشاشةُ الاشتراك (بعد التفعيل داخل التطبيق)، وحارسُ التغيّر البعيد (حين
///  تسحب المزامنة/التحقق حدّاً جديداً والتطبيق مفتوح).
///
///  إلزاميةٌ حقاً: لا إغلاق باللمس خارجها ولا بزرّ الرجوع — المخرج الوحيد
///  حفظُ اختيارٍ صالح. والصدّ الفعلي يبقى في طبقة الكتابة والخادم (م192/ب).
library;

import '../../core/theme/phone_glass_theme.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/license/clinic_access.dart';
import 'license_service.dart';

/// يعرض النافذة إن كان الاختيار مطلوباً الآن. يعيد true حين حُفظ اختيارٌ
/// جديد (فيلزم المنادي إعادةُ حسم واجهته)، وfalse إن لم تكن مطلوبة.
/// م196 — **قفلٌ أحادي (single-flight).** المحفزات ثلاثة عمداً (تفعيلٌ
/// داخل التطبيق · حارسُ الصدفة على نبضة الوصول · الفحصُ الدوري)، وقد
/// تتزامن: التفعيل ينادي النافذة مباشرةً **وينبض** الوصولَ في اللحظة
/// نفسها فيوقظ حارسَ الصدفة ⇒ نافذتان متراكبتان، وحفظُ الأولى يكشف
/// الثانية خلفها (بلاغ المالك: «بيرجع بيعطي شاشة اختيار العيادات مرة
/// تانية»). هذا العلم يجعل واحدةً فقط تُفتح مهما تعددت النداءات؛
/// والنداء المتأخر يجد `needsPick=false` بعد الحفظ فيصمت من تلقائه.
bool _pickOpen = false;

/// يعرض النافذة إن كان الاختيار مطلوباً الآن. يعيد true حين حُفظ اختيارٌ
/// جديد (فيلزم المنادي إعادةُ حسم واجهته)، وfalse إن لم تكن مطلوبة أو
/// كانت مفتوحةً بالفعل من محفزٍ آخر.
Future<bool> maybeShowClinicPick(BuildContext context, WidgetRef ref) async {
  if (_pickOpen) return false; // نافذةٌ قائمة — لا تكديس
  final access = clinicAccessOf(ref.read(localDbProvider));
  if (!access.needsPick) return false;
  if (!context.mounted) return false;
  _pickOpen = true;
  try {
    final saved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const _ClinicPickDialog(),
    );
    return saved == true;
  } finally {
    _pickOpen = false;
  }
}

/// للاختبارات: تصفير القفل بين الحالات.
@visibleForTesting
void resetClinicPickLock() => _pickOpen = false;

/// للاختبارات: هل النافذة مفتوحةٌ الآن؟
@visibleForTesting
bool get clinicPickIsOpen => _pickOpen;

class _ClinicPickDialog extends ConsumerStatefulWidget {
  const _ClinicPickDialog();

  @override
  ConsumerState<_ClinicPickDialog> createState() => _ClinicPickDialogState();
}

class _ClinicPickDialogState extends ConsumerState<_ClinicPickDialog> {
  final Set<String> _picked = {};
  bool _saving = false;
  String _error = '';
  bool _seeded = false;

  void _seed(ClinicAccess a) {
    if (_seeded) return;
    _seeded = true;
    _picked.addAll(a.effectiveActive.where(a.allClinics.contains));
  }

  Future<void> _save(int max) async {
    if (_picked.isEmpty || (max > 0 && _picked.length > max)) return;
    setState(() {
      _saving = true;
      _error = '';
    });
    try {
      await ref
          .read(licenseServiceProvider)
          .setActiveClinics(_picked.toList());
      if (!mounted) return;
      ref.read(clinicAccessRevProvider.notifier).state++;
      Navigator.of(context).pop(true);
    } on LicenseException catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = 'تعذّر الاتصال بالخادم — تحقق من الإنترنت وأعد المحاولة.';
      });
    }
  }

  /// إنشاء عيادةٍ جديدة وتفعيلها ضمن الخانات الحرّة (م194).
  Future<void> _addClinic(ClinicAccess a) async {
    final ctl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('عيادة جديدة', style: TextStyle(fontSize: 16)),
        content: TextField(
          key: const Key('cpd-new-name'),
          controller: ctl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'اسم العيادة',
            border: OutlineInputBorder(),
            isDense: true,
          ),
          onSubmitted: (v) => Navigator.pop(d, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('cpd-new-save'),
            onPressed: () => Navigator.pop(d, ctl.text.trim()),
            child: const Text('إضافة'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty || !mounted) return;
    if (a.allClinics.contains(name)) {
      setState(() => _error = 'توجد عيادةٌ بهذا الاسم.');
      return;
    }
    final repos = ref.read(reposProvider);
    // م204 — نيّةٌ صريحة (صفُّ عنصرٍ واحد) بدل استبدال القائمة كلها:
    // اللقطةُ الكاملة كانت تُولّد فرقاً على قائمةٍ قد تغيّرت بمزامنةٍ
    // خلفية بين القراءة والكتابة.
    repos.settings.configAddItem(const ['clinics'], name);
    ref.read(configRevProvider.notifier).state++;
    setState(() {
      _picked.add(name);
      _error = '';
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(configRevProvider);
    ref.watch(clinicAccessRevProvider);
    final a = clinicAccessOf(ref.read(localDbProvider));
    _seed(a);
    final max = a.maxClinics;
    final remaining = max - _picked.length;
    final canSave = _picked.isNotEmpty && remaining >= 0 && !_saving;

    // إلزامية: زر الرجوع لا يغلقها.
    return PopScope(
      canPop: false,
      child: AlertDialog(
        key: const Key('clinic-pick-dialog'),
        title: Row(
          children: [
            Icon(
              Icons.storefront_rounded,
              color: GlassColors.of(context).gold,
              size: 22,
            ),
            SizedBox(width: 8),
            Expanded(child: Text('اختر عياداتك النشطة')),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  a.allClinics.length > max
                      ? 'خطتك الحالية تسمح بـ$max '
                            '${max == 1 ? 'عيادة نشطة' : 'عيادات نشطة'} '
                            'ولديك ${a.allClinics.length}. اختر ما يبقى نشطاً '
                            'للكتابة؛ الباقي يتحول للقراءة فقط: بياناته محفوظة '
                            'ومتاحة للعرض والبحث. لا يُحذف أي شيء.'
                      : 'خطتك الحالية تسمح بـ$max '
                            '${max == 1 ? 'عيادة نشطة' : 'عيادات نشطة'} '
                            'ولديك ${a.allClinics.length}. فعّل ما تشاء ضمن '
                            'الحدّ، ويمكنك إضافة عيادةٍ جديدة ما دامت هناك '
                            'خانةٌ حرّة.',
                  style: const TextStyle(fontSize: 12.5, height: 1.7),
                ),
                const SizedBox(height: 10),
                for (final c in a.allClinics)
                  CheckboxListTile(
                    key: Key('cpd-pick-$c'),
                    dense: true,
                    controlAffinity: ListTileControlAffinity.leading,
                    title: Text(c, style: const TextStyle(fontSize: 13)),
                    value: _picked.contains(c),
                    onChanged: _saving
                        ? null
                        : (v) => setState(() {
                            if (v == true) {
                              if (max > 0 && _picked.length >= max) {
                                _error =
                                    'خطتك تسمح بـ$max فقط — أزل '
                                    'اختياراً أولاً.';
                                return;
                              }
                              _picked.add(c);
                            } else {
                              _picked.remove(c);
                            }
                            _error = '';
                          }),
                  ),
                const SizedBox(height: 4),
                Text(
                  'متبقٍ ${remaining < 0 ? 0 : remaining} من $max',
                  key: const Key('cpd-remaining'),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: remaining > 0
                        ? (GlassColors.active(context)
                              ? GlassColors.of(context).brandIcon
                              : GlassColors.of(context).brand)
                        : GlassColors.of(context).ink.withValues(alpha: .65),
                  ),
                ),
                if (remaining > 0) ...[
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    key: const Key('cpd-add'),
                    onPressed: _saving ? null : () => _addClinic(a),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('إضافة عيادة جديدة'),
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  'لتغيير العيادة النشطة لاحقاً راجع مزوّد الخدمة لديك.',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.6,
                    color: GlassColors.of(context).ink.withValues(alpha: .6),
                  ),
                ),
                if (_error.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error,
                    key: const Key('cpd-error'),
                    style: TextStyle(
                      fontSize: 12,
                      color: GlassColors.of(context).red,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            key: const Key('cpd-save'),
            onPressed: canSave ? () => _save(max) : null,
            child: _saving
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2.4),
                  )
                : Text('تفعيل ${_picked.length} من $max'),
          ),
        ],
      ),
    );
  }
}
