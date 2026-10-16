/// م490 — قسمُ البحثِ في أرشيفِ المرضى.
///
/// يظهر تحتَ نتائجِ البحثِ المحليِّ في تبويبِ المرضى:
/// - زرُّ «بحث في الأرشيف» يستدعي `search_patients_paged` على الخادمِ.
/// - النتائجُ بطاقاتٌ؛ الضغطُ على بطاقةٍ يجلبُ سجلَّ المريضِ كاملاً
///   (`fetch_patient_history`) ويدمجُه محلياً **كمريضٍ نشطٍ**.
/// - تصحيحُ المالكِ: لا TTL مؤقتٌ — المريضُ المجلبُ يصبح نشطاً،
///   والنافذةُ المتحركةُ (6 أشهر) تنظّف الخاملَ تلقائياً.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../data/sync/pull.dart' show mergePage;
import '../../data/sync/transport.dart'
    show PatientArchiveSearch, PullRow;

/// حالةُ البحثِ الأرشيفيِّ.
enum ArchiveSearchState {
  idle,
  searching,
  done,
  error,
}

/// م490 — قسمُ البحثِ الأرشيفيِّ (يُضمَّن في تبويبِ المرضى).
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

  /// هل البحثُ المحليُّ بوضعِ الهاتفِ؟ (يُمرَّر للكشفِ الدقيقِ)
  final bool phoneMode;

  @override
  ConsumerState<ArchiveSearchSection> createState() =>
      _ArchiveSearchSectionState();
}

class _ArchiveSearchSectionState
    extends ConsumerState<ArchiveSearchSection> {
  ArchiveSearchState _state = ArchiveSearchState.idle;
  List<Map<String, Object?>> _results = const [];
  String _searchedFor = '';
  String? _fetchingId;
  String? _errorMsg;

  Future<void> _searchArchive() async {
    final q = widget.localQuery.trim();
    if (q.isEmpty) return;
    setState(() {
      _state = ArchiveSearchState.searching;
      _searchedFor = q;
      _errorMsg = null;
    });
    try {
      final t = ref.read(transportProvider);
      if (t is! PatientArchiveSearch) {
        setState(() {
          _state = ArchiveSearchState.error;
          _errorMsg = 'البحثُ الأرشيفيُّ غيرُ متاحٍ في الوضعِ المحليِّ.';
        });
        return;
      }
      final results = await (t as PatientArchiveSearch).searchPatientsArchive(
        q,
        // تمريرُ النوعِ الصريحِ من وضعِ البحثِ المحليِّ (أدقُّ من الكشفِ).
        kind: widget.phoneMode ? 'phone' : null,
      );
      if (!mounted) return;
      setState(() {
        _state = ArchiveSearchState.done;
        _results = results;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _state = ArchiveSearchState.error;
        _errorMsg = 'تعذّر البحثُ في الأرشيفِ. تحققْ من الاتصالِ وحاولْ مجدداً.';
      });
    }
  }

  Future<void> _fetchPatient(Map<String, Object?> p) async {
    final pid = '${p['id'] ?? ''}';
    final pname = '${p['name'] ?? ''}';
    if (pid.isEmpty && pname.isEmpty) return;
    setState(() => _fetchingId = pid.isNotEmpty ? pid : pname);
    try {
      final t = ref.read(transportProvider);
      // الجلبُ الكاملُ عبر القناةِ الموجودةِ (م474: p_key/p_name).
      List<PullRow> rows = const [];
      try {
        // نمرّر المعرفَ كمفتاحٍ والاسمَ كاسمٍ — الخادمُ يقبلُ الاثنينِ.
        rows = await (t as dynamic).fetchPatientHistory(key: pid, name: pname)
            as List<PullRow>;
      } catch (_) {
        rows = const [];
      }
      if (!mounted) return;
      if (rows.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('لم يُجلبْ سجلُّ المريضِ — حاولْ مجدداً.')),
        );
        return;
      }
      // الدمجُ المحليُّ كمريضٍ نشطٍ عبر مسارِ المزامنةِ نفسِه.
      // (تصحيحُ المالكِ: لا tier مؤقتٌ — النافذةُ المتحركةُ تنظّف تلقائياً.)
      final ctx = ref.read(syncContextProvider);
      final merged = mergePage(ctx, rows);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تمَّ جلبُ سجلِّ $pname ($merged صفاً).')),
      );
      // إزالةُ المريضِ من نتائجِ الأرشيفِ (صار محلياً).
      setState(() {
        _results = _results.where((r) => r != p).toList();
      });
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('خطأٌ أثناءَ الجلبِ.')),
      );
    } finally {
      if (mounted) setState(() => _fetchingId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = widget.localQuery.trim();
    // لا يُعرض إلا عندَ وجودِ بحثٍ فعليٍّ.
    if (q.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 24),
        // العنوانُ + زرُّ البحثِ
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
            if (_state == ArchiveSearchState.idle ||
                _state == ArchiveSearchState.done ||
                _state == ArchiveSearchState.error)
              TextButton.icon(
                onPressed: _searchArchive,
                icon: const Icon(Icons.search_rounded, size: 16),
                label: Text(
                  _state == ArchiveSearchState.done
                      ? 'بحثٌ جديدٌ'
                      : 'بحث في الأرشيف',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
          ],
        ),
        const SizedBox(height: 4),
        // الحالاتُ
        if (_state == ArchiveSearchState.searching)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
            ),
          ),
        if (_state == ArchiveSearchState.error && _errorMsg != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _errorMsg!,
              style: TextStyle(fontSize: 12, color: Colors.red[700]),
              textAlign: TextAlign.center,
            ),
          ),
        if (_state == ArchiveSearchState.done) ...[
          if (_results.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'لا نتائجَ في الأرشيفِ لـ «$_searchedFor».',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
                textAlign: TextAlign.center,
              ),
            ),
          for (final p in _results) _archiveCard(p),
        ],
        // تلميحٌ أوليٌّ
        if (_state == ArchiveSearchState.idle)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              widget.localResultCount == 0
                  ? 'لا نتائجَ محليةً — جرّبِ البحثَ في أرشيفِ الخادمِ.'
                  : 'لم تجدْ مبتغاكَ محلياً؟ ابحثْ في أرشيفِ الخادمِ.',
              style: const TextStyle(fontSize: 11.5, color: Colors.grey),
              textAlign: TextAlign.center,
            ),
          ),
      ],
    );
  }

  Widget _archiveCard(Map<String, Object?> p) {
    final pid = '${p['id'] ?? ''}';
    final pname = '${p['name'] ?? '—'}';
    final phone = '${p['phone'] ?? ''}';
    final isFetching = _fetchingId == (pid.isNotEmpty ? pid : pname);
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ListTile(
        leading: const Icon(Icons.archive_rounded, size: 22),
        title: Text(pname,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        subtitle: phone.isNotEmpty
            ? Text(phone, style: const TextStyle(fontSize: 11.5))
            : null,
        trailing: isFetching
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : IconButton(
                icon: const Icon(Icons.cloud_download_rounded, size: 22),
                tooltip: 'جلبُ السجلِّ كاملاً',
                onPressed: () => _fetchPatient(p),
              ),
        onTap: isFetching ? null : () => _fetchPatient(p),
      ),
    );
  }
}
