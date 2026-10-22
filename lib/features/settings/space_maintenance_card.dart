/// ============================================================================
///  م472/P2 → P7 — بطاقةُ **توفير المساحة** (النافذةُ المحلية الآمنة)
/// ============================================================================
///
/// ## ما تفعله
///  ١) **تعرض النافذة** (آخر N أشهر — `localWindowMonths`، افتراضي 6) وشرحاً
///     صريحاً لما يُنقل وما لا يُمسّ أبداً.
///  ٢) **معاينة** عددِ السجلات القابلة للنقل (غيرُ مُدمِّرة — بالشرط نفسِه).
///  ٣) **نقلٌ بزرٍّ صريحٍ وتأكيد** — عبر `syncThenEvictLocalWindow`: مزامنةٌ
///     أولاً، ولا نقلَ إلا إن اكتملت بلا معلّق.
///  ٤) **«استرجاع الكل»** من الخادم أيَّ وقت (`restoreAllEvicted`).
///
/// ## 🔴 ضوابطُ الأمان
/// * **لا شيءَ تلقائيّ**: لا نقلَ عند الإقلاع ولا الفتح ولا بعد المزامنة —
///   الزرُّ وحدَه، وبعد تأكيد.
/// * **المفتاحُ مطفأٌ افتراضياً** (`localEvict`): الزرُّ معطَّلٌ ويقول ذلك صراحةً.
/// * **لا نقلَ في الوضع المحليّ**: بلا خادمٍ لا إرجاع.
/// * **الهاتفُ والكمبيوترُ بالمنطق نفسِه** (لم تعد هناك نافذةٌ مختلفةٌ للكمبيوتر).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/theme/phone_glass_theme.dart';
import '../../core/widgets/app_toast.dart';
import '../../data/sync/space_maintenance.dart';
import '../../data/sync/tier_lifecycle.dart' show localEvictEnabled;
import '../../data/sync/transport.dart' show MonthFetchTransport;
import '../finance/finance_screen.dart' show financeRevProvider;
import '../patients/patients_tab.dart' show patientsRevProvider;

class SpaceMaintenanceCard extends ConsumerStatefulWidget {
  const SpaceMaintenanceCard({super.key});

  @override
  ConsumerState<SpaceMaintenanceCard> createState() =>
      _SpaceMaintenanceCardState();
}

class _SpaceMaintenanceCardState extends ConsumerState<SpaceMaintenanceCard> {
  bool _busy = false;
  int _candidateCount = 0;
  int _evictedMonths = 0;
  int _months = kLocalWindowMonthsDefault;
  bool _enabled = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void _refresh() {
    final db = ref.read(localDbProvider);
    final cfg = Map<String, Object?>.from(ref.read(appConfigProvider));
    final months = localWindowMonths(cfg);
    setState(() {
      _months = months;
      _enabled = localEvictEnabled(cfg);
      _candidateCount =
          previewLocalWindow(db, months: months)['records'] ?? 0;
      _evictedMonths = evictedIndex(db).length;
    });
  }

  /// بعد نقلٍ/استرجاع: الشاشاتُ المفتوحةُ تُعاد قراءتُها.
  void _pulse() {
    try {
      ref.read(patientsRevProvider.notifier).state++;
      ref.read(financeRevProvider.notifier).state++;
    } catch (_) {/* أفضلُ جهد */}
  }

  Future<void> _evict() async {
    if (_busy) return;
    final cloud = ref.read(cloudConfigProvider) != null;
    if (!cloud) {
      showAppToast(context, 'التوفيرُ يحتاج اتصالاً بالخادم (لاسترجاع ما يُنقل).');
      return;
    }
    if (!_enabled) {
      showAppToast(context, 'الميزة مطفأة حالياً — تُفعَّل بعد مراجعة المالك.');
      return;
    }
    if (_candidateCount <= 0) {
      showAppToast(context, 'لا شيءَ قديمٌ قابلٌ للتوفير الآن.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('توفير المساحة'),
        content: Text(
          'سيُنقل حتى $_candidateCount سجلاً أقدمَ من آخر $_months أشهر من '
          'هذا الجهاز. تبقى كاملةً على الخادم، وترجّعها أي وقت بزر «استرجاع».\n\n'
          'قبل النقل تتم مزامنة؛ وإن لم تكتمل لا يُنقل شيء.\n\n'
          'لا يُمسّ أبداً: الديون وكل سجل مرتبط بدين، المرضى، الإعدادات، '
          'المواعيد، الأشعة، التركيبات، وأي تعديل لم يُرفع بعد.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            key: const Key('space-evict-confirm'),
            onPressed: () => Navigator.pop(c, true),
            child: const Text('وفّر الآن'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    if (!mounted) return;

    setState(() => _busy = true);
    try {
      final engine = ref.read(syncEngineProvider);
      final report = await syncThenEvictLocalWindow(engine);
      if (!mounted) return;
      _refresh();
      if (report.freed > 0) _pulse();
      final msg = switch (report.stopped) {
        'disabled' => 'الميزة مطفأة — لم يُنقل شيء.',
        'not_synced' =>
          'لم تكتمل المزامنة (أو توجد تعديلات لم تُرفع) — لم يُنقل شيء.',
        'offline' => 'لا اتصال — لم يُنقل شيء.',
        'busy' => 'المزامنة جارية — أعد المحاولة بعد قليل.',
        'horizon' =>
          'توقّفٌ ذاتيّ: الخادمُ بدأ أرشفةً — النقلُ يتوقّف حمايةً للبيانات.',
        'error' => report.freed > 0
            ? 'نُقل ${report.freed} سجلاً ثم توقّف النقل بأمان.'
            : 'تعذّر النقل — لم يُحذف شيء.',
        _ => report.freed == 0
            ? 'لم يُنقل شيء.'
            : 'وفّرنا المساحة: ${report.freed} سجلاً. تقدر ترجّعها من هنا.',
      };
      showAppToast(context, msg);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restore() async {
    if (_busy) return;
    final ctx = ref.read(syncContextProvider);
    final transport = ctx.transport;
    if (transport is! MonthFetchTransport) {
      showAppToast(context, 'الاسترجاعُ يحتاج اتصالاً بالخادم.');
      return;
    }
    setState(() => _busy = true);
    try {
      final n = await restoreAllEvicted(
          ctx: ctx, transport: transport as MonthFetchTransport);
      if (!mounted) return;
      _refresh();
      if (n > 0) _pulse();
      final left = _evictedMonths;
      showAppToast(
        context,
        left == 0
            ? 'أُرجع كل شيء ($n سجلاً).'
            : (n > 0
                ? 'أُرجع $n سجلاً، وبقي $left شهراً — أعد المحاولة.'
                : 'تعذّر الجلب — تحقّق من الاتصال وأعد المحاولة.'),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = GlassColors.of(context);
    final cloud = ref.read(cloudConfigProvider) != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'توفير المساحة',
          style: TextStyle(
              fontSize: 13, fontWeight: FontWeight.w700, color: g.ink),
        ),
        const SizedBox(height: 4),
        Text(
          'النافذة المحلية: آخر $_months أشهر من السجلات تبقى على الجهاز.',
          key: const Key('space-window'),
          style: TextStyle(fontSize: 12, color: g.mut),
        ),
        const SizedBox(height: 4),
        Text(
          cloud
              ? 'عند الضغط على «وفّر المساحة» فقط: تُنقل السجلات الأقدم من '
                  'النافذة من هذا الجهاز وتبقى كاملةً على الخادم، وترجّعها '
                  'أي وقت بزر «استرجاع». لا شيء يُنقل تلقائياً. لا تُمسّ '
                  'الديون وما يرتبط بها، ولا المرضى، ولا الإعدادات، ولا '
                  'المواعيد، ولا الأشعة، ولا أي تعديل لم يُرفع بعد.'
              : 'متاحٌ في الوضع السحابيّ فقط: النقلُ بلا خادمٍ يعني بياناتٍ '
                  'لا تُسترجَع.',
          key: const Key('space-preview'),
          style: TextStyle(fontSize: 11.5, color: g.mut2),
        ),
        if (!_enabled) ...[
          const SizedBox(height: 6),
          Text(
            'الميزة مطفأة حالياً (افتراضياً) — تُفعَّل بعد مراجعة المالك.',
            key: const Key('space-disabled'),
            style: TextStyle(fontSize: 11.5, color: g.mut2),
          ),
        ],
        const SizedBox(height: 10),
        Text(
          'قابلٌ للتوفير الآن: $_candidateCount سجلاً'
          '${_evictedMonths > 0 ? '  ·  منقولٌ سابقاً: $_evictedMonths شهراً' : ''}',
          style: TextStyle(fontSize: 12, color: g.mut),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: FilledButton.icon(
                key: const Key('space-evict'),
                onPressed: (_busy || !cloud || !_enabled) ? null : _evict,
                icon: const Icon(Icons.cleaning_services_rounded, size: 18),
                label: const Text('وفّر المساحة'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('space-restore'),
                onPressed: (_busy || _evictedMonths == 0) ? null : _restore,
                icon: const Icon(Icons.restore_rounded, size: 18),
                label: const Text('استرجاع الكل'),
              ),
            ),
          ],
        ),
        if (_busy) ...[
          const SizedBox(height: 10),
          const LinearProgressIndicator(minHeight: 2),
        ],
      ],
    );
  }
}
