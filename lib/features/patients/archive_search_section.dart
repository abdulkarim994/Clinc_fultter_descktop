/// م490/م492 — قسمُ البحثِ في أرشيفِ المرضى (على **الجلسة الموحّدة**).
///
/// يظهر تحتَ نتائجِ البحثِ المحليِّ في تبويبِ المرضى:
/// - البحثُ يجري تلقائياً عبر [PatientSearchSession]: بطاقاتٌ خادميّةٌ
///   خفيفةٌ («من الأرشيف») تصل بعد توقُّفِ الكتابة — بلا زرِّ بحثٍ يدوي.
/// - الضغطُ على بطاقةٍ يجلبُ سجلَّ المريضِ كاملاً
///   (`fetch_patient_history`) ويدمجُه محلياً **كمريضٍ نشطٍ**.
/// - تصحيحُ المالكِ: لا TTL مؤقتٌ — المريضُ المجلبُ يصبح نشطاً،
///   والنافذةُ المتحركةُ (6 أشهر) تنظّف الخاملَ تلقائياً.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../data/sync/patient_search_session.dart';
import '../../data/sync/pull.dart' show mergePage;
import '../../data/sync/transport.dart' show PullRow;

/// م490 — قسمُ البحثِ الأرشيفيِّ (يُضمَّن في تبويبِ المرضى).
///
/// أُبقيت الواجهةُ الخارجيةُ كما هي؛ التغييرُ داخليٌّ: مصدرُ النتائج صار
/// الجلسةَ الموحّدة (بحثٌ واحدٌ لكلِّ المربّعات — قرارُ م492).
class ArchiveSearchSection extends ConsumerStatefulWidget {
  const ArchiveSearchSection({
    super.key,
    required this.localQuery,
    required this.localResultCount,
    this.phoneMode = false,
  });

  /// نصُّ البحثِ المحليِّ الحاليُّ.
  final String localQuery;

  /// عددُ النتائجِ المحليةِ (لإظهارِ القسمِ عندَ الحاجةِ).
  final int localResultCount;

  /// هل البحثُ المحليُّ بوضعِ الهاتفِ؟ (توافقٌ خلفيٌّ — التصنيفُ صار
  /// موحّداً في 0107 فلا يغيّر النتائج).
  final bool phoneMode;

  @override
  ConsumerState<ArchiveSearchSection> createState() =>
      _ArchiveSearchSectionState();
}

class _ArchiveSearchSectionState extends ConsumerState<ArchiveSearchSection> {
  late final PatientSearchSession _session;
  String _searchedFor = '';
  String? _fetchingId;

  @override
  void initState() {
    super.initState();
    _session = PatientSearchSession(ctx: ref.read(syncContextProvider));
    _searchedFor = widget.localQuery.trim();
    if (_searchedFor.isNotEmpty) _session.update(_searchedFor);
  }

  @override
  void didUpdateWidget(ArchiveSearchSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final q = widget.localQuery.trim();
    if (q != oldWidget.localQuery.trim()) {
      _searchedFor = q;
      _session.update(q);
    }
  }

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  Future<void> _fetchPatient(PatientSearchHit h) async {
    if (h.id.isEmpty && h.name.isEmpty) return;
    setState(() => _fetchingId = h.id.isNotEmpty ? h.id : h.name);
    try {
      final t = ref.read(transportProvider);
      // الجلبُ الكاملُ عبر القناةِ الموجودةِ (م474: p_key/p_name).
      List<PullRow> rows = const [];
      try {
        // نمرّر المعرفَ كمفتاحٍ والاسمَ كاسمٍ — الخادمُ يقبلُ الاثنينِ.
        rows = await (t as dynamic)
                .fetchPatientHistory(key: h.id, name: h.name) as List<PullRow>;
      } catch (_) {
        rows = const [];
      }
      if (!mounted) return;
      if (rows.isEmpty) {
        showAppToast(context, 'لم يُجلبْ سجلُّ المريضِ — حاولْ مجدداً.');
        return;
      }
      // الدمجُ المحليُّ كمريضٍ نشطٍ عبر مسارِ المزامنةِ نفسِه.
      // (تصحيحُ المالكِ: لا tier مؤقتٌ — النافذةُ المتحركةُ تنظّف تلقائياً.)
      final ctx = ref.read(syncContextProvider);
      final merged = mergePage(ctx, rows);
      if (!mounted) return;
      showAppToast(context, 'تمَّ جلبُ سجلِّ ${h.name} ($merged صفاً).');
      // إزالةُ المريضِ من بطاقاتِ الأرشيفِ (صار محلياً) — من الجلسة نفسِها.
      _session.removeHit(h.id);
    } catch (_) {
      if (!mounted) return;
      showAppToast(context, 'خطأٌ أثناءَ الجلبِ.');
    } finally {
      if (mounted) setState(() => _fetchingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.localQuery.trim();
    // لا يُعرض إلا عندَ وجودِ بحثٍ فعليٍّ.
    if (q.isEmpty) return const SizedBox.shrink();

    return ListenableBuilder(
      listenable: _session,
      builder: (context, _) {
        // القسمُ يعرض بطاقاتِ الخادمِ وحدَها: ما وُجد محلياً تُظهره البوابةُ
        // أعلاه أصلاً (والجلسةُ تُسقط المكرَّرَ بالمعرّف قبل أن يصل هنا).
        final serverHits = _session.hits.where((h) => h.isServer).toList();
        final waiting = _session.serverBusy && serverHits.isEmpty;
        final finished = _session.serverFinished && !_session.serverBusy;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Divider(height: 24),
            Row(
              children: [
                const Icon(Icons.cloud_rounded, size: 18),
                const SizedBox(width: 6),
                const Expanded(
                  child: Text(
                    'من الأرشيف (الخادم)',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            if (waiting)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Center(
                  child: SizedBox(
                    key: Key('archive-search-loading'),
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(strokeWidth: 2.5),
                  ),
                ),
              ),
            if (finished && serverHits.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  'لا نتائجَ في الأرشيفِ لـ «$_searchedFor».',
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                  textAlign: TextAlign.center,
                ),
              ),
            for (final h in serverHits) _archiveCard(h),
            if (_session.serverHasMore)
              Center(
                child: TextButton(
                  key: const Key('archive-search-more'),
                  onPressed: () => _session.loadMore(),
                  child: const Text(
                    'عرض المزيد من الأرشيف',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            if (!waiting && !finished && serverHits.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  widget.localResultCount == 0
                      ? 'لا نتائجَ محليةً — يجري البحثُ في أرشيفِ الخادمِ.'
                      : 'لم تجدْ مبتغاكَ محلياً؟ يجري البحثُ في الأرشيفِ.',
                  style: const TextStyle(fontSize: 11.5, color: Colors.grey),
                  textAlign: TextAlign.center,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _archiveCard(PatientSearchHit h) {
    final isFetching = _fetchingId == (h.id.isNotEmpty ? h.id : h.name);
    final sub = <String>[
      if (h.phone.trim().isNotEmpty) h.phone.trim(),
      if (h.fileCode.trim().isNotEmpty) h.fileCode.trim(),
    ].join(' • ');
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        leading: const Icon(Icons.archive_rounded, size: 22),
        title: Text(
          h.name,
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
        ),
        subtitle: sub.isEmpty
            ? null
            : Text(sub, style: const TextStyle(fontSize: 11.5)),
        trailing: isFetching
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : IconButton(
                icon: const Icon(Icons.cloud_download_rounded, size: 22),
                tooltip: 'جلبُ السجلِّ كاملاً',
                onPressed: () => _fetchPatient(h),
              ),
        onTap: isFetching ? null : () => _fetchPatient(h),
      ),
    );
  }
}
