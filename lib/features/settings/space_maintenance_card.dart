/// ============================================================================
///  م472/P2 — بطاقةُ **توفير المساحة** (وصلُ الإخلاء المحليّ فعليّاً)
/// ============================================================================
///
/// ## ما تفعله
///  ١) **معاينة** عددِ الصفوف القديمة القابلة للإزاحة (غيرُ مُدمِّرة).
///  ٢) **إخلاءٌ آمن** بزرٍّ صريحٍ وتأكيد — عبر `evictColdSafe` (حرسُ البقاء:
///     لا يختفي مريضٌ من القائمة، ولا تنقلب هوية).
///  ٣) **استرجاع** ما أُخلي من الخادم أيّ وقتٍ (`restoreAllEvicted`).
///
/// ## 🔴 ضوابطُ الأمان (لماذا لا إخلاءَ تلقائيّ)
/// * **لا إخلاءَ في الوضع المحليّ**: بلا خادمٍ لا إرجاع ⇒ الزرُّ يُعطَّل.
///   (الخادمُ يحتفظ بكلِّ شيءٍ اليومَ — أفقُ الأرشيف صفر — فيُسترجَع المُزاح.)
/// * **توقّفٌ ذاتيّ** متى أرشف الخادمُ (`evictColdSafe` يتحقّق من الأفق).
/// * **المالُ والهويةُ خارج الجداول** بنيوياً (`kSpaceTables`).
/// * كلُّ إزاحةٍ تُسجّل شهرَها في فهرسٍ للاسترجاع — فلا بياناتَ في مهبّ الريح.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/theme/phone_glass_theme.dart';
import '../../core/widgets/app_toast.dart';
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/finance/rollups_service.dart' show sealColdMonths;
import '../../data/sync/eviction_lock.dart';
import '../../data/sync/auto_evictor.dart' show autoEvictLastKey;
import '../../data/sync/db_sync.dart' show getMetaValue;
import '../../data/sync/space_maintenance.dart';
import '../../data/sync/tier_lifecycle.dart' show localEvictEnabled;
import '../../data/sync/feature_flags.dart' show coverageGuardEnabled;
import '../../data/sync/transport.dart' show MonthFetchTransport;
import '../desktop/desktop_gate.dart' show isDesktopUi;

class SpaceMaintenanceCard extends ConsumerStatefulWidget {
  const SpaceMaintenanceCard({super.key});

  @override
  ConsumerState<SpaceMaintenanceCard> createState() =>
      _SpaceMaintenanceCardState();
}

class _SpaceMaintenanceCardState extends ConsumerState<SpaceMaintenanceCard> {
  bool _busy = false;
  Map<String, int> _preview = const {};
  int _evictedMonths = 0;

  /// م486 — حالةُ التنظيفِ التلقائيِّ: آخرُ تشغيل (ms) · حجمُ القاعدة (م.ب) ·
  /// عددُ الأشهرِ المحفوظةِ كلقطات.
  int _autoEvictLast = 0;
  double _dbMb = 0;
  int _sealedMonths = 0;

  int _windowDays() => isDesktopUi(context) ? 730 : 180;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void _refresh() {
    final db = ref.read(localDbProvider);
    setState(() {
      _preview = previewCold(db, windowDays: _windowDays());
      _evictedMonths = evictedIndex(db).length;
      _autoEvictLast =
          int.tryParse('${getMetaValue(db, autoEvictLastKey) ?? ''}') ?? 0;
      _dbMb = _dbSizeMb(db);
      _sealedMonths = _rollupMonthCount(db);
    });
  }

  /// حجمُ ملفّ القاعدة بالميغابايت (عبر صفحاتِ SQLite — لا مسارَ ملف).
  double _dbSizeMb(LocalDb db) {
    try {
      final pages = (db.query('PRAGMA page_count').first.values.first as num?)
              ?.toInt() ??
          0;
      final pageSize = (db.query('PRAGMA page_size').first.values.first as num?)
              ?.toInt() ??
          0;
      return (pages * pageSize) / (1024 * 1024);
    } catch (_) {
      return 0;
    }
  }

  /// عددُ الأشهرِ المحفوظةِ كلقطاتٍ مختومة.
  int _rollupMonthCount(LocalDb db) {
    try {
      final c = db
          .query("SELECT COUNT(DISTINCT month) c FROM monthly_rollups "
              "WHERE scope = 'all'")
          .first['c'];
      return (c as num?)?.toInt() ?? 0;
    } catch (_) {
      return 0;
    }
  }

  /// صيغةُ آخرِ تشغيلٍ للتنظيفِ التلقائيِّ (محليّة). `لم يُشغّل بعد` عند الغياب.
  String _fmtAutoEvictLast() {
    if (_autoEvictLast <= 0) return 'لم يُشغّل بعد';
    final d = DateTime.fromMillisecondsSinceEpoch(_autoEvictLast);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} '
        '${two(d.hour)}:${two(d.minute)}';
  }

  int get _candidateCount =>
      _preview.values.fold<int>(0, (a, b) => a + b);

  Future<void> _evict() async {
    if (_busy) return;
    final cloud = ref.read(cloudConfigProvider) != null;
    if (!cloud) {
      showAppToast(context, 'التوفيرُ يحتاج اتصالاً بالخادم (لاسترجاع ما يُزاح).');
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
          'سيُنقل $_candidateCount صفّاً قديماً من الجهاز (سجلات/أشعة/مواعيد '
          'أقدم من النافذة). تبقى على الخادم، وتقدر ترجّعها أي وقت.\n\n'
          'لا تُلمس الديونُ ولا المرضى ولا أيُّ رقمٍ ماليّ.',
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

    setState(() => _busy = true);
    try {
      // م494 — جسرُ الختم داخل بوابة الإخلاء: نبصم الأشهرَ الباردةَ الناقصةَ
      // أولاً (جهازٌ باردٌ يُجلَب شهرُه مؤقتاً ويُختم)، فإن تعذّر (أوفلاين/
      // بلا قناة) رفض الحارسُ الصارم ولم يُمحَ صفٌّ واحد.
      try {
        await sealColdMonths(ref.read(syncContextProvider));
      } catch (_) {}
      final db = ref.read(localDbProvider);
      final cfg = Map<String, Object?>.from(ref.read(appConfigProvider) as Map);
      final result = evictColdSafe(db,
          enabled: localEvictEnabled(cfg), windowDays: _windowDays(), cfg: cfg);
      _refresh();
      if (!mounted) return;
      // م478-ب: الزرُّ معطَّلٌ بالقفلِ الصلب، وهذا مسارٌ دفاعيٌّ فقط.
      if (result.blocked) {
        showAppToast(context,
            'الإخلاء متوقف مؤقتاً لحماية صحة الأرباح والكشوف التاريخية.');
        return;
      }
      final report = (result as EvictOk).report;
      if (report != null && report.stopped == 'horizon') {
        showAppToast(context,
            'توقّفٌ ذاتيّ: الخادمُ بدأ أرشفةً — الإزاحةُ تتوقّف حمايةً للبيانات.');
      } else if (report != null && report.stopped == 'noRollup') {
        showAppToast(context,
            'الإخلاءُ متوقّف: شهرٌ قديمٌ بلا لقطة أرباحٍ مختومة — افتح «الأرباح» ثم أعد المحاولة (لا يُمحى شيءٌ حتى تُختم).');
      } else if (result.freed == 0) {
        showAppToast(context, 'لم يُزَح شيء.');
      } else {
        showAppToast(context,
            'وفّرنا المساحة: ${result.freed} صفّاً. تقدر ترجّعها من هنا.');
      }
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
          ctx: ctx, transport: ctx.transport as MonthFetchTransport);
      _refresh();
      if (!mounted) return;
      showAppToast(context,
          n > 0 ? 'أُرجع $n صفّاً إلى الجهاز.' : 'تعذّر الجلب — تحقّق من الاتصال.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final g = GlassColors.of(context);
    final cloud = ref.read(cloudConfigProvider) != null;
    // م480: الزرُّ مفعَّلٌ عندَ تفعيلِ حارسِ التغطيةِ (بقرارِ المالكِ).
    final guardOn = coverageGuardEnabled(
        Map<String, Object?>.from(ref.read(appConfigProvider) as Map));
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
          cloud
              ? 'ينقل الصفوفَ القديمةَ (سجلات/أشعة/مواعيد) من الجهاز ويُبقيها '
                  'على الخادم — تقدر ترجّعها أي وقت. لا يمسّ المالَ ولا الهوية.'
              : 'متاحٌ في الوضع السحابيّ فقط: الإزاحةُ بلا خادمٍ تعني بياناتٍ '
                  'لا تُسترجَع.',
          key: const Key('space-preview'),
          style: TextStyle(fontSize: 11.5, color: g.mut2),
        ),
        const SizedBox(height: 10),
        Text(
          'قابلٌ للتوفير الآن: $_candidateCount صفّاً'
          '${_evictedMonths > 0 ? '  ·  مُزاحٌ سابقاً: $_evictedMonths شهراً' : ''}',
          style: TextStyle(fontSize: 12, color: g.mut),
        ),
        const SizedBox(height: 6),
        // م486 — سطرُ حالةِ التنظيفِ التلقائيِّ (آخرُ تشغيل · حجمُ القاعدة ·
        // الأشهرُ المحفوظةُ كلقطات).
        Text(
          'التنظيف التلقائي: آخر تشغيل ${_fmtAutoEvictLast()} · '
          'حجم القاعدة ${_dbMb.toStringAsFixed(1)} م.ب · '
          'الأشهر المحفوظة كلقطات: $_sealedMonths',
          key: const Key('space-auto-evict'),
          style: TextStyle(fontSize: 11.5, color: g.mut2),
        ),
        const SizedBox(height: 6),
        // م480 — سطرٌ يفسّر الحالةَ: مفعَّلٌ (الحارسُ يحمي) أو معطَّلٌ.
        Text(
          guardOn
              ? 'الإخلاء مفعَّل مع حارس التغطية — الأشهر المُخلاة تُسجَّل وتُسترجع.'
              : 'الإخلاء متوقف مؤقتاً لحماية صحة الأرباح والكشوف التاريخية.',
          key: const Key('space-evict-locked-note'),
          style: TextStyle(fontSize: 11.5, color: g.mut2),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              // م480 — القفلُ مفتوحٌ (بقرارِ المالكِ): الزرُّ يعمل عندَ تفعيلِ
              // حارسِ التغطيةِ. الإطفاءُ الصريحُ للعلمِ يعيد التعطيلَ.
              child: FilledButton.icon(
                key: const Key('space-evict'),
                onPressed: guardOn ? _evict : null,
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
                label: const Text('استرجاع'),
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
