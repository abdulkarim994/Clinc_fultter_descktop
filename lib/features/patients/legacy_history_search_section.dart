/// A separately labelled, thin local compatibility lane. Never canonical hits.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart' show reposProvider, membershipClockProvider, syncContextProvider;
import '../../data/cloud/supabase_transport.dart';
import '../../data/repositories/legacy_history_search_repository.dart';
import 'legacy_history_screen.dart';
import 'patient_search_scope.dart';

class LegacyHistorySearchSection extends ConsumerStatefulWidget {
  const LegacyHistorySearchSection({super.key, required this.query, this.clinic,
    required this.intentGeneration, required this.isIntentCurrent,
    this.empty, this.canonicalNames = const {},this.exactName=false});
  final Widget? empty;
  final bool exactName;
  final String query;
  final String? clinic;
  final int intentGeneration;
  /// Ref-free, caller-owned monotonic intent reader, safe after origin disposal.
  final bool Function(int generation) isIntentCurrent;
  /// Presentation aliases only. Never used for discovery, merging or opening.
  final Set<String> canonicalNames;

  @override
  ConsumerState<LegacyHistorySearchSection> createState() => _LegacyHistorySearchSectionState();
}

class _LegacyHistorySearchSectionState extends ConsumerState<LegacyHistorySearchSection> {
  final _cards = <LegacyHistoryCard>[];
  PatientSearchScopeSnapshot? _scope;
  Object? _revision;
  int? _pageGeneration;
  bool _more = false;
  String? _settled;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _scheduleSearch();
  }

  @override
  void didUpdateWidget(LegacyHistorySearchSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.query != oldWidget.query || widget.clinic != oldWidget.clinic ||
        widget.exactName != oldWidget.exactName) {
      _scheduleSearch();
    }
  }

  void _scheduleSearch() {
    _debounce?.cancel();
    final query = widget.query;
    _settled = null;
    if (widget.exactName || ref.read(syncContextProvider).transport is! SupabaseTransport) {
      _settled = query;
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 280), () {
      if (mounted && query == widget.query) setState(() => _settled = query);
    });
  }

  Timer? _lease;

  void _page(LegacyHistorySearchRepository repo, PatientSearchScopeSnapshot scope, {bool more = false}) {
    final page = repo.searchPage(widget.query,exactName:widget.exactName, allowedClinics: scope.allowedClinics,
      clinic: scope.selectedClinic, after: more && _cards.isNotEmpty ? _cards.last.cursor : null);
    if (!more) _cards.clear();
    _cards.addAll(page.cards);
    _more = page.hasMore;
    _revision = repo.revision;
    _scope = scope;
    _pageGeneration = widget.intentGeneration;
    _lease?.cancel();
    final expiry = scope.leaseExpiresAt;
    if (expiry != null) {
      final duration = expiry.add(const Duration(milliseconds: 1))
        .difference(ref.read(membershipClockProvider)());
      _lease = Timer(duration.isNegative ? Duration.zero : duration, () {
        if (mounted) setState(() {});
      });
    }
  }

  void _open(LegacyHistoryCard card, PatientSearchScopeSnapshot captured, {
    required String query, required String? clinic, required bool Function() isCurrent,
  }) {
    if (!mounted || !isCurrent()) return;
    final live = legacyHistoryScope(ref, clinic: clinic, query: query);
    if (!live.isValid || live != captured) return;
    final repo = LegacyHistorySearchRepository(ref.read(reposProvider));
    if (repo.readSelected(card, allowedClinics: live.allowedClinics, clinic: live.selectedClinic) == null) {
      setState(() { _scope = null; });
      return;
    }
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => LegacyHistoryScreen(
      target: LegacyHistoryTarget(card: card, scope: captured, query: query, clinic: clinic),
      isCurrent: () => mounted && isCurrent(),
    )));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _lease?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Capture both values: reading a newer widget's generation/reader from an
    // old closure could accidentally bless a callback from a replaced frame.
    final generation = widget.intentGeneration;
    final reader = widget.isIntentCurrent;
    bool isCurrent() => reader(generation);
    final query = widget.query, clinic = widget.clinic;
    if (!isCurrent()) return const SizedBox.shrink();
    final scope = legacyHistoryScope(ref, clinic: widget.clinic, query: widget.query, watch: true);
    if (!scope.isValid || widget.query.trim().isEmpty) {
      _cards.clear();
      _scope = null;
      _lease?.cancel();
      return widget.empty ?? const SizedBox.shrink();
    }
    if (_settled != query) return const SizedBox.shrink();
    final repo = LegacyHistorySearchRepository(ref.read(reposProvider));
    if (_pageGeneration != generation || _scope != scope || _revision != repo.revision) _page(repo, scope);
    if (_cards.isEmpty) return widget.exactName ? const Text('لا توجد زيارات محلية مطابقة. ابحث برقم الملف أو الهاتف.') : widget.empty ?? const SizedBox.shrink();
    final counts = <String, int>{};
    for (final card in _cards) {
      counts.update(card.name, (n) => n + 1, ifAbsent: () => 1);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Text(
        'زيارات سابقة غير مرتبطة بملف • للقراءة فقط', key: Key('legacy-history-local-label'))),
      for (final card in _cards)
        KeyedSubtree(
          // Unique legacy-only alias preserves automation; source key is always
          // the real selection. No alias when a canonical namesake is visible.
          key: counts[card.name] == 1 && !widget.canonicalNames.contains(card.name)
            ? Key('patient-card-${card.name}') : ValueKey((card.table, card.storageId)),
          child: Card(margin: const EdgeInsets.symmetric(vertical: 3), child: ListTile(
            key: Key('legacy-history-${card.table}-${card.storageId}'),
            leading: const Icon(Icons.history),
            title: Text(card.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
            subtitle: Text([
              card.clinic.trim().isEmpty ? 'العيادة غير محددة' : card.clinic,
              if(card.date.isNotEmpty) card.date,
              card.service.isNotEmpty ? card.service : card.table == 'records' ? 'زيارة' : 'تركيبة',
              if (card.phone.isNotEmpty) card.phone,
            ].join(' • '), softWrap: true),
            trailing: const Icon(Icons.chevron_left_rounded),
            onTap: () => _open(card, scope, query: query, clinic: clinic, isCurrent: isCurrent),
          )),
        ),
      if (_more) TextButton(key: const Key('legacy-history-more'), onPressed: () {
        if (!mounted || !isCurrent()) return;
        final live = legacyHistoryScope(ref, clinic: clinic, query: query);
        if (!live.isValid) { setState(() { _scope = null; }); return; }
        final current = LegacyHistorySearchRepository(ref.read(reposProvider));
        setState(() => _page(current, live, more: live == _scope && _revision == current.revision));
      }, child: const Text('المزيد من السجلات المحلية')),
    ]);
  }
}

void showLegacyVisits(BuildContext context,String name,String clinic){
  showModalBottomSheet<void>(context:context, useSafeArea:true,builder:(_)=>SingleChildScrollView(
    padding:const EdgeInsets.all(16),
    child:LegacyHistorySearchSection(query:name, clinic:clinic,exactName:true,
      intentGeneration:0,isIntentCurrent:(_)=>context.mounted)));
}
