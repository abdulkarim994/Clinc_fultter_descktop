/// ============================================================================
///  م275 — «تحديثات التطبيق» في «حول التطبيق»
/// ============================================================================
///
///  ## ما طلبه المالك وما وراءه
///
///  ثلاثةُ تغييراتٍ يخدم بعضُها بعضاً:
///
///   ١) **نقلُ إعداد التحديث** من «الإشعارات» إلى «حول التطبيق». والموضعُ
///      الجديدُ أصوب: المستخدمُ يبحث عن نسخته وتحديثها في «حول التطبيق»
///      لا بين تذكيراتِ المواعيد.
///
///   ٢) **زرُّ «التحقق من وجود تحديث»** — يسأل الخادمَ الآن ويجيب فوراً.
///
///   ٣) **التنبيهُ يظهر عند كلِّ فتحةِ تطبيق** بدل مرةٍ واحدةٍ لكلِّ إصدار.
///
///  🔴 **والثالثُ لا يصحُّ بلا الثاني.** تنبيهٌ متكرّرٌ يُغلَق بنقرةٍ
///  **يدرّب المستخدمَ على الإغلاق بلا قراءة** — وهي القناةُ نفسُها التي
///  تحمل رسائلَك المهمّة. فوجودُ بابٍ يعود منه بإرادته (هذا الزر) هو ما
///  يجعل التكرارَ مقبولاً بدل أن يكون إزعاجاً يُتجاهَل.
///
///  ## ولماذا أربعةُ أجوبةٍ لا جوابان
///
///  «يوجد تحديث» و«أنت محدَّث» لا يكفيان، وأثناء تجريبِ عدّة أجهزةٍ
///  يظهر السببُ فوراً:
///
///   • **نسختُك أحدثُ من المنشورة** — يقع كثيراً وأنت تُثبّت بناءً قبل أن
///     تنشر رقمَه في اللوحة. وقولُ «أنت على أحدث نسخة» حينها **معلومةٌ
///     خاطئة** تُخفي عنك أن اللوحةَ لم تُحدَّث بعد.
///   • **تعذّر الاتصال** — لا يُقال «أنت محدَّث» لمن لم نسأل الخادمَ أصلاً.
///     الصمتُ عن الفشل أسوأُ من الفشل.
///
///  ## والوضعُ المحليّ
///
///  بلا حسابٍ سحابيٍّ لا خادمَ يُسأل، فالبطاقةُ **لا تُعرض إطلاقاً** —
///  ولا يُترك زرٌّ ميتٌ يُحبط من يضغطه (نفسُ قاعدة بطاقة الأرشفة الباردة).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/phone_glass_theme.dart';
import '../../data/sync/transport.dart' show NotificationsTransport;
import '../notifications/notification_center.dart'
    show
        UpdateCheck,
        checkForUpdate,
        setShowUpdateButtonPref,
        showUpdateButtonPref;

class AppUpdateCard extends ConsumerStatefulWidget {
  const AppUpdateCard({super.key});

  @override
  ConsumerState<AppUpdateCard> createState() => _AppUpdateCardState();
}

class _AppUpdateCardState extends ConsumerState<AppUpdateCard> {
  bool _busy = false;
  UpdateCheck? _last;

  Future<void> _check() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _last = null;
    });
    final t = ref.read(transportProvider);
    final db = ref.read(localDbProvider);
    UpdateCheck r;
    if (t is! NotificationsTransport) {
      r = UpdateCheck.disabled;
    } else {
      r = await checkForUpdate(context, t as NotificationsTransport, db);
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _last = r;
    });
  }

  ({String text, IconData icon, Color color}) _resultOf(UpdateCheck r) =>
      switch (r) {
        UpdateCheck.available => (
            text: 'تحديثٌ متوفّر — راجع النافذة',
            icon: Icons.system_update_rounded,
            color: GlassColors.active(context) ? GlassColors.of(context).brandText : BrandColors.brand700,
          ),
        UpdateCheck.upToDate => (
            text: 'أنت على أحدث نسخة',
            icon: Icons.verified_rounded,
            color: GlassColors.of(context).green,
          ),
        UpdateCheck.ahead => (
            text: 'نسختك أحدث من المنشورة',
            icon: Icons.science_rounded,
            color: GlassColors.of(context).gold,
          ),
        UpdateCheck.disabled => (
            text: 'لا يوجد إصدار منشور حالياً',
            icon: Icons.info_outline_rounded,
            color: GlassColors.of(context).mut,
          ),
        UpdateCheck.offline => (
            text: 'تعذّر التحقق — تأكد من الاتصال',
            icon: Icons.wifi_off_rounded,
            color: GlassColors.of(context).red,
          ),
      };

  @override
  Widget build(BuildContext context) {
    // بلا سحابةٍ لا خادمَ يُسأل — فلا بطاقةَ ولا زرٌّ ميت.
    if (ref.watch(cloudConfigProvider) == null) return const SizedBox.shrink();
    final db = ref.read(localDbProvider);
    final r = _last;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.system_update_rounded,
                size: 16, color: GlassColors.of(context).brandIcon),
            const SizedBox(width: 6),
            Text(
              'تحديثات التطبيق',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w800,
                  color: GlassColors.of(context).ink),
            ),
          ],
        ),
        const SizedBox(height: 10),
        FilledButton.icon(
          key: const Key('check-update'),
          onPressed: _busy ? null : _check,
          icon: _busy
              ? const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.refresh_rounded, size: 18),
          label: Text(_busy ? 'جاري التحقق…' : 'التحقق من وجود تحديث'),
        ),
        if (r != null) ...[
          const SizedBox(height: 8),
          Builder(builder: (_) {
            final v = _resultOf(r);
            return Row(
              key: const Key('check-update-result'),
              children: [
                Icon(v.icon, size: 15, color: v.color),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    v.text,
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: v.color),
                  ),
                ),
              ],
            );
          }),
        ],
        const SizedBox(height: 4),
        // م275 — المفتاحُ انتقل من «الإشعارات»: موضعُه الطبيعيُّ بجانب
        // التحديث لا بين تذكيرات المواعيد. تفضيلٌ محليٌّ لكلِّ جهاز
        // (`sync_meta` لا الإعدادات المُزامَنة) فيُكتب مباشرةً.
        Material(
          type: MaterialType.transparency,
          child: SwitchListTile(
            key: const Key('pref-show-update'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text(
              'إظهار زر تحميل التحديث',
              style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
            ),
            subtitle: Text(
              'عند توفّر تحديث، يظهر زر «تحميل التحديث» في التنبيه',
              style: TextStyle(fontSize: 11.5, color: GlassColors.of(context).mut2),
            ),
            value: showUpdateButtonPref(db),
            onChanged: (v) {
              setShowUpdateButtonPref(db, v);
              setState(() {});
            },
          ),
        ),
      ],
    );
  }
}
