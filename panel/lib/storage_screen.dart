/// شاشة التخزين (المرحلة ٣): لكل مستخدم شريط استهلاك ملوَّن + النسبة +
/// معدّل النمو اليومي + توقّع الامتلاء + منحنى نموّ مصغّر (sparkline).
/// مرتّبة تنازلياً بالاستهلاك فالأثقل أولاً.
library;

import 'package:flutter/material.dart';

import 'admin_api.dart';
import 'brand.dart';
import 'ui_kit.dart';
import 'stats_models.dart' show humanBytes;
import 'storage_models.dart';

class StorageScreen extends StatefulWidget {
  const StorageScreen({super.key, required this.api});
  final AdminApi api;

  @override
  State<StorageScreen> createState() => _StorageScreenState();
}

class _StorageScreenState extends State<StorageScreen> {
  List<StorageRow>? _rows;
  String _error = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final rows = await widget.api.listStorage();
      setState(() {
        _rows = rows;
        _loading = false;
      });
    } on AdminApiException catch (e) {
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      setState(() {
        _error = 'خطأ غير متوقع: $e';
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'التخزين',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: [
          IconButton(
            key: const Key('storage-refresh'),
            tooltip: 'تحديث',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(onRefresh: _load, child: _body()),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error.isNotEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(24),
        children: [
          const SizedBox(height: 60),
          const Icon(Icons.error_outline_rounded, size: 48, color: Brand.red),
          const SizedBox(height: 10),
          Text(_error, textAlign: TextAlign.center),
        ],
      );
    }
    final rows = _rows ?? const [];
    if (rows.isEmpty) {
      return const Center(
        child: Text('لا مستخدمين', style: TextStyle(color: Brand.mut)),
      );
    }
    return ListView(
      key: const Key('storage-list'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12),
      children: [
        _legend(),
        for (final r in rows) _storageCard(r),
        const SizedBox(height: 20),
      ],
    );
  }

  Widget _legend() => Padding(
    padding: const EdgeInsets.only(bottom: 6, right: 4, left: 4),
    child: Text(
      'الاستهلاك يُقاس على الجهاز ويُبلَّغ للخادم — الصفر يعني أن الجهاز '
      'لم يبلّغ بعد (يبدأ مع أول رفع بعد تحديث التطبيق).',
      style: const TextStyle(fontSize: 11.5, color: Brand.mut),
    ),
  );

  Color _levelColor(int lvl) => switch (lvl) {
    3 => Brand.red,
    2 => Brand.red,
    1 => Brand.amber,
    _ => Brand.brand,
  };

  Widget _storageCard(StorageRow r) {
    final c = _levelColor(r.warnLevel);
    // م321 — شريطُ الخطر جانبيّ: لونُ الامتلاء يُقرأ قبل قراءةِ الرقم.
    return PanelCard(
      key: Key('storage-card-${r.userId}'),
      flagColor: r.warnLevel >= 1 ? c : null,
      child: Padding(
        padding: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        r.fullName.isEmpty ? '(بلا اسم)' : r.fullName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                        ),
                      ),
                      SizedBox(height: Gap.tight),
                      EmailText(r.email),
                    ],
                  ),
                ),
                if (r.warnLevel >= 2)
                  Icon(
                    r.warnLevel == 3
                        ? Icons.error_rounded
                        : Icons.warning_amber_rounded,
                    color: c,
                    size: 20,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'مستعمَل ${humanBytes(r.usedBytes)} من '
                    '${humanBytes(r.quotaBytes)}'
                    '  ·  ${r.fileCount} صورة  ·  ${r.planCode}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                Text(
                  '${(r.ratio * 100).toStringAsFixed(1)}٪',
                  key: Key('storage-pct-${r.userId}'),
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: c,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: r.ratio,
                minHeight: 9,
                backgroundColor: Brand.line,
                color: c,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Row(
                    children: [
                      const Icon(
                        Icons.trending_up_rounded,
                        size: 14,
                        color: Brand.mut,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        r.dailyRate > 0
                            ? '${humanBytes(r.dailyRate)}/يوم'
                            : 'لا نموّ مقيس',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Brand.mut,
                        ),
                      ),
                    ],
                  ),
                ),
                if (r.daysToFull != null)
                  Text(
                    'يمتلئ خلال ${r.daysToFull} يوماً',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: r.daysToFull! < 30 ? Brand.red : Brand.mut,
                    ),
                  ),
                if (r.history.length >= 2)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 8),
                    child: SizedBox(
                      width: 64,
                      height: 22,
                      child: CustomPaint(painter: _Sparkline(r.history, c)),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// منحنى نموٍّ مصغّر — خط بسيط يصل نقاط الاستهلاك اليومية.
class _Sparkline extends CustomPainter {
  _Sparkline(this.points, this.color);
  final List<GrowthPoint> points;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final vals = points.map((p) => p.used.toDouble()).toList();
    final maxV = vals.reduce((a, b) => a > b ? a : b);
    final minV = vals.reduce((a, b) => a < b ? a : b);
    final range = (maxV - minV).abs() < 1 ? 1.0 : (maxV - minV);
    final dx = size.width / (points.length - 1);
    final path = Path();
    for (var i = 0; i < vals.length; i++) {
      final x = dx * i;
      final y = size.height - ((vals[i] - minV) / range) * size.height;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 1.6
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _Sparkline old) =>
      old.points != points || old.color != color;
}
