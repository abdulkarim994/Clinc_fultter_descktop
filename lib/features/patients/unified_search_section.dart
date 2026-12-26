/// Thin identity-bearing local/server search cards, continuation and status.
/// Ordinary search renders one ranked union; display never loads history.
library;

import 'dart:async';
import 'package:flutter/rendering.dart' show ScrollDirection;
import '../../data/cloud/supabase_transport.dart' show SupabaseTransport;
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;
import 'patient_view_only.dart';
import 'clinic_directory.dart';
import 'patient_profile_target.dart' show PatientProfileRoute;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show
        clinicsProvider,
        authProvider,
        SignedIn,
        membershipProvider,
        reposProvider,
        syncContextProvider,
        syncEngineProvider;
import '../../core/search/normalize.dart' show normalizeSearchName;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;
import '../../data/search/patient_search_session.dart';
import '../../data/sync/transport.dart'
    show PatientSearchFailure, PatientSearchCancellation;
import 'open_patient_profile.dart' show openPatientProfileByName;
import 'patient_registry_open.dart'
    show PatientRegistryOpenResult, ensurePatientRegistryIdentity;
import 'patient_search_factory.dart' show createAppPatientSearchSession;

export 'patient_search_factory.dart' show createAppPatientSearchSession;

const String kSearchServerErrorText = 'تعذّر الاتصال بالخادم';

/// Legacy presentation key only: normalized names never prove patient identity.
@Deprecated('Names are not patient identity. Render session.hits instead.')
String unifiedLocalKey(String name, String clinic) {
  final c = clinic.trim();
  return '${normalizeSearchName(name)}|${c.isEmpty ? '*' : c}';
}

/// Sessions are created by [createAppPatientSearchSession] and owned by callers.
class UnifiedSearchServerSection extends ConsumerStatefulWidget {
  const UnifiedSearchServerSection({
    super.key,
    required this.session,
    this.localKeys = const {},
    this.hasLocalResults = false,
    this.showAllHits = false,
    this.localOnlyLabel,
    this.legacyCardKeyPrefix,
    this.emptyText = 'لا توجد نتائج',
    this.onOpenSelected,
    this.directory,
    this.directoryScroll,
    this.nativeCards = const {},
  });

  final ClinicDirectory? directory;
  final ScrollController? directoryScroll;
  final Map<String, WidgetBuilder> nativeCards;
  final PatientSearchSession session;

  /// Compatibility-only presentation keys. They are deliberately NOT used to
  /// hide exact registry hits: a legacy aggregate may have no proven identity.
  final Set<String> localKeys;
  final bool hasLocalResults;

  /// Render the session's combined, ranked visible page, including local hits.
  /// Callers must not prepend a competing legacy local tier in this mode.
  final bool showAllHits;

  /// An explicit label for locally verified rich filters, not a remote claim.
  final String? localOnlyLabel;

  /// Optional automation alias, only for an exact raw name unique in the
  /// canonical visible page. Never used for identity, suppression or opening.
  final String? legacyCardKeyPrefix;
  final String emptyText;

  /// Desktop selects the existing embedded pane; null uses phone navigation.
  final void Function(PatientSearchHit hit, String clinicName)? onOpenSelected;

  @override
  ConsumerState<UnifiedSearchServerSection> createState() =>
      _UnifiedSearchServerSectionState();
}

class _UnifiedSearchServerSectionState
    extends ConsumerState<UnifiedSearchServerSection> {
  ScrollPosition? _scroll;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    if (!identical(next, _scroll)) {
      _scroll?.removeListener(_continueSearch);
      _scroll = next?..addListener(_continueSearch);
    }
  }

  void _continueSearch() {
    final s = widget.session;
    final pos = _scroll;
    if (pos == null ||
        !pos.hasContentDimensions ||
        pos.extentAfter > 180 ||
        pos.userScrollDirection != ScrollDirection.reverse ||
        pos.pixels <= 0 ||
        s.loadingFirstPage ||
        s.loadingMore ||
        !s.hasMore ||
        s.failure != null) {
      return;
    }
    unawaited(s.loadMore());
  }

  String? _opening;
  String? _openingClinic;
  int _openIntent = 0;
  (int, String, String?)? _openingScope;

  (int, String, String?) get _scope =>
      (widget.session.token, widget.session.query, widget.session.clinicFilter);

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_sessionChanged);
  }

  void _sessionChanged() {
    if (_openingScope != null && _openingScope != _scope) {
      _expireOpen();
      if (mounted) setState(() {});
    }
  }

  void _expireOpen() {
    _openIntent++;
    _opening = null;
    _openingClinic = null;
    _openingScope = null;
  }

  @override
  void didUpdateWidget(covariant UnifiedSearchServerSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.session, widget.session)) {
      oldWidget.session.removeListener(_sessionChanged);
      widget.session.addListener(_sessionChanged);
      _expireOpen();
    } else if (!identical(oldWidget.directory, widget.directory) ||
        oldWidget.showAllHits != widget.showAllHits ||
        oldWidget.localOnlyLabel != widget.localOnlyLabel ||
        (_openingScope != null && _openingScope != _scope)) {
      _expireOpen();
    }
  }

  @override
  void dispose() {
    _scroll?.removeListener(_continueSearch);
    _expireOpen();
    widget.session.removeListener(_sessionChanged);
    super.dispose();
  }

  Future<void> _open(PatientSearchHit h, String clinicName) async {
    if (_opening != null) return;
    final session = widget.session;
    final scope = _scope;
    final intent = ++_openIntent;
    // Mounted/intent checks precede scope reads (which can refresh the factory).
    // The helper calls this before its currentContext/currentRepos ref closures.
    bool isCurrent() =>
        mounted &&
        intent == _openIntent &&
        identical(widget.session, session) &&
        scope == _scope;

    final repos = ref.read(reposProvider);
    final contextAtStart = ref.read(syncContextProvider);
    if (!h.registered) {
      final transport = contextAtStart.transport;
      if (transport is! SupabaseTransport || h.clinicId.isEmpty) return;
      await Navigator.of(context).push<void>(
        PatientProfileRoute<void>(
          _HistoryPage(
            hit: h,
            allClinics: widget.directory == null && session.clinicFilter == null,
            transport: transport,
            current: () => isCurrent() && !contextAtStart.isStaleEpoch,
          ),
        ),
      );
      return;
    }
    final needsColdSearch = repos.patients.getById(h.id) == null ||
        (widget.directory != null && !widget.nativeCards.containsKey(h.id));
    _openingScope = scope;
    _openingClinic = h.clinicId.trim();
    // Lock before awaiting, including the already-local registry fast path.
    _opening = h.id;
    if (needsColdSearch) setState(() {});
    final remote = contextAtStart.transport;
    if (needsColdSearch &&
        remote is SupabaseTransport &&
        clinicName.trim().isNotEmpty &&
        (ref.read(currentStaffProvider) == null ||
            staffIsAdmin(ref.read(currentStaffProvider))) &&
        ref.read(membershipProvider).isOwner) {
      final actor = ref.read(authProvider);
      if (actor is! SignedIn || actor.user.uid != repos.db.getOwnerUid()) {
        if (mounted) setState(_expireOpen);
        return;
      }
      final edit = await Navigator.of(context).push<bool>(
        PatientProfileRoute<bool>(
          PatientViewOnly(
            patientId: h.id,
            clinic: h.clinicId.trim(),
            owner: actor.user.uid,
            source: contextAtStart,
            transport: remote,
          ),
        ),
      );
      if (!isCurrent() || edit != true || contextAtStart.isStaleEpoch) {
        if (mounted && intent == _openIntent) setState(_expireOpen);
        return;
      }
    }
    final result = await ensurePatientRegistryIdentity(
      repos: repos,
      contextAtStart: contextAtStart,
      isCurrent: isCurrent,
      currentContext: () => ref.read(syncContextProvider),
      currentRepos: () => ref.read(reposProvider),
      patientId: h.id,
      patientName: h.name,
      searchCold: (name) async {
        final engine = ref.read(syncEngineProvider);
        if (remote is SupabaseTransport) {
          await engine.loadSelectedRegistryRow(
            id: h.id,
            name: name,
            isCurrent: isCurrent,
          );
        } else {
          await engine.searchColdPatientsNow(name);
        }
      },
    );
    if (!mounted) return;
    if (!isCurrent()) {
      // A newer intent owns its own spinner. Never clear that intent here.
      if (mounted && intent == _openIntent) setState(_expireOpen);
      return;
    }
    setState(() {
      _opening = null;
      _openingClinic = null;
      _openingScope = null;
    });
    if (result == PatientRegistryOpenResult.staleContext) return;
    if (result != PatientRegistryOpenResult.ready) {
      showAppToast(
        context,
        'تعذّر تأكيد سجل المريض نفسه من الخادم — تحقّق من الاتصال وأعد المحاولة',
      );
      return;
    }
    final select = widget.onOpenSelected;
    if (select != null) {
      select(h, clinicName);
      return;
    }
    openPatientProfileByName(
      context,
      ref,
      h.name,
      patientId: h.id,
      clinic: clinicName,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.directory case final directory?) {
      return directoryBody(ref, directory, widget.directoryScroll!,
          widget.nativeCards, (h) => _open(h, directory.clinic), _opening);
    }
    final clinics = ref.watch(clinicsProvider);
    return ListenableBuilder(
      listenable: widget.session,
      builder: (context, _) => _body(context, clinics),
    );
  }

  Widget _withLegacyCardAlias(
    PatientSearchHit hit,
    Map<String, int> nameCounts,
    Widget card,
  ) {
    final prefix = widget.legacyCardKeyPrefix;
    if (prefix == null || nameCounts[hit.name] != 1) return card;
    // A finder alias only: no gesture, semantics or identity behavior added.
    return KeyedSubtree(key: Key('$prefix${hit.name}'), child: card);
  }

  Widget _body(BuildContext context, List<String> clinics) {
    final s = widget.session;
    if (s.query.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.color?.withValues(alpha: .75);
    final hits = widget.showAllHits ? s.hits : s.serverHits;
    final known = {
      for (final h in hits)
        if (h.clinicId.isNotEmpty &&
            h.registered &&
            h.fileCode.trim().isNotEmpty)
          (h.id, h.fileCode.trim()),
    };
    final visible = hits
        .where(
          (h) =>
              !h.registered ||
              h.clinicId.isNotEmpty ||
              !known.contains((h.id, h.fileCode.trim())),
        )
        .toList();
    final nameCounts = <String, int>{};
    if (widget.legacyCardKeyPrefix != null) {
      for (final hit in s.hits) {
        nameCounts.update(hit.name, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    final showEmpty =
        !(widget.hasLocalResults && !widget.showAllHits) &&
        visible.isEmpty &&
        !s.loadingFirstPage &&
        s.failure == null &&
        !s.hasMore;

    return Column(
      key: const Key('unified-search-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.localOnlyLabel case final label?)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 2),
            child: Text(
              label,
              key: const Key('search-local-only-label'),
              style: TextStyle(fontSize: 11, color: muted),
            ),
          )
        else if (s.serverActive && s.clinicFilter != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 2),
            child: Text(
              'نتائج الخادم مقصورة على هذه العيادة',
              key: const Key('server-search-scope'),
              style: TextStyle(fontSize: 11, color: muted),
            ),
          ),
        for (final h in visible)
          _withLegacyCardAlias(
            h,
            nameCounts,
            Card(
              key: ValueKey((h.id, h.clinicId.trim())),
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: ListTile(
                key: Key('${h.isLocal ? 'local' : 'server'}-hit-${h.id}'),
                dense: true,
                leading: CircleAvatar(
                  radius: 16,
                  child: Icon(
                    h.registered ? Icons.person_outline : Icons.history,
                    size: 17,
                  ),
                ),
                title: Text(
                  h.name,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                subtitle: Text(
                  [
                    if (!h.registered)
                      'سجل سابق للقراءة فقط'
                    else
                      h.fileCode.trim().isNotEmpty
                          ? 'ملف ${h.fileCode.trim()}'
                          : 'رقم الملف غير متاح',
                    if (h.registered || s.clinicFilter != null)
                      clinicDisplayName(h.clinicId, clinics).isNotEmpty
                          ? clinicDisplayName(h.clinicId, clinics)
                          : 'العيادة غير محددة',
                    if (h.lastActivity.isNotEmpty) 'آخر نشاط ${h.lastActivity}',
                  ].join(' • '),
                  softWrap: true,
                  style: TextStyle(fontSize: 11.5, color: muted),
                ),
                trailing:
                    _opening == h.id && _openingClinic == h.clinicId.trim()
                    ? const SizedBox(
                        key: Key('server-hit-opening'),
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          semanticsLabel: 'جارٍ تأكيد سجل المريض',
                        ),
                      )
                    : const Icon(Icons.chevron_left_rounded, size: 18),
                onTap: _opening != null
                    ? null
                    : () => _open(h, clinicDisplayName(h.clinicId, clinics)),
              ),
            ),
          ),
        if (s.loadingFirstPage && visible.isEmpty)
          AppSkeletonGate(
            key: const Key('server-search-loading'),
            isLoading: true,
            hasData: false,
            delay: const Duration(milliseconds: 180),
            placeholderHeight: 244,
            skeletonBuilder: (_) => const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: AppSkeleton(
                variant: AppSkeletonVariant.searchRow,
                itemCount: 4,
              ),
            ),
            builder: (_) => const SizedBox.shrink(),
          ),
        if (s.failure != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              children: [
                Semantics(
                  liveRegion: true,
                  child: Text(
                    s.failure == PatientSearchFailure.offline
                        ? '$kSearchServerErrorText — الجهاز غير متصل بالإنترنت'
                        : kSearchServerErrorText,
                    key: const Key('server-search-error'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      color: theme.colorScheme.error,
                    ),
                  ),
                ),
                TextButton(
                  key: const Key('server-search-retry'),
                  onPressed: () => s.retry(),
                  child: const Text('إعادة المحاولة'),
                ),
              ],
            ),
          ),
        if (s.loadingMore)
          Semantics(
            label: 'جارٍ تحميل المزيد من النتائج',
            child: const Padding(
              key: Key('server-search-next-skeleton'),
              padding: EdgeInsets.symmetric(vertical: 6),
              child: AppSkeleton(
                variant: AppSkeletonVariant.searchRow,
                itemCount: 2,
              ),
            ),
          )
        else if (s.hasMore)
          Center(
            child: TextButton(
              key: const Key('server-search-more'),
              onPressed: () => s.loadMore(),
              child: const Text('عرض المزيد'),
            ),
          ),
        if (showEmpty)
          Padding(
            padding: const EdgeInsets.all(18),
            child: Center(
              child: Text(
                widget.emptyText,
                key: const Key('search-no-results'),
                style: TextStyle(fontSize: 12.5, color: muted),
              ),
            ),
          ),
      ],
    );
  }
}

class _HistoryPage extends ConsumerStatefulWidget {
  const _HistoryPage({
    required this.hit,
    required this.allClinics,
    required this.transport,
    required this.current,
  });
  final PatientSearchHit hit;
  final bool allClinics;
  final SupabaseTransport transport;
  final bool Function() current;
  @override
  ConsumerState<_HistoryPage> createState() => _HistoryState();
}

class _HistoryState extends ConsumerState<_HistoryPage> {
  final token = PatientSearchCancellation();
  final rows = <Map>[];
  final seen = <String>{};
  Map? cursor;
  bool loading = false, more = true, error = false;
  bool get valid {
    if (!mounted || !widget.current()) return false;
    final m = ref.read(membershipProvider);
    final auth = ref.read(authProvider);
    final staff = ref.read(currentStaffProvider);
    return m.isOwner &&
        !m.revoked &&
        !m.leaseExpired &&
        (staff == null || staffIsAdmin(staff)) &&
        auth is SignedIn &&
        auth.user.uid == ref.read(reposProvider).db.getOwnerUid() &&
        identical(widget.transport, ref.read(syncContextProvider).transport);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (valid) load();
    });
  }

  Future<void> load() async {
    if (!valid || loading || !more) return;
    setState(() {
      loading = true;
      error = false;
    });
    try {
      final page = await widget.transport.historyPage(
        widget.hit.id,
        widget.hit.clinicId,
        cursor,
        token,
        activity: true,
        allClinics: widget.allClinics,
      );
      if (!valid) return;
      setState(() {
        for (final row in page.take(20)) {
          if (seen.add(row['item_key'] as String)) rows.add(row);
          cursor = row;
        }
        more = page.length > 20;
      });
    } catch (_) {
      if (valid) setState(() => error = true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  void dispose() {
    token.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(authProvider);
    ref.watch(currentStaffProvider);
    ref.watch(membershipProvider);
    ref.watch(syncContextProvider);
    if (!valid) return const Scaffold(body: Center(child: BackButton()));
    return Scaffold(
      appBar: AppBar(title: Text(widget.hit.name)),
      body: ListView.builder(
        itemCount: rows.length + 2,
        itemBuilder: (_, i) {
          if (i == 0) {
            return ListTile(
              title: Text(
                widget.allClinics ? 'جميع العيادات' : widget.hit.clinicId,
              ),
              subtitle: const Text('النشاط السابق • للقراءة فقط'),
            );
          }
          if (i <= rows.length) {
            final row = rows[i - 1];
            return Card(
              child: ListTile(
                leading: const Icon(Icons.history),
                title: Text('${row["description"]}'),
                subtitle: Text(
                  [
                    if (widget.allClinics && row['source_clinic'] != null)
                      row['source_clinic'],
                    row['visit_date'],
                  ].join(' • '),
                ),
              ),
            );
          }
          if (loading) {
            return const AppSkeleton(
              variant: AppSkeletonVariant.searchRow,
              itemCount: 3,
            );
          }
          if (more) {
            return TextButton(
              onPressed: load,
              child: Text(
                error ? 'تعذّر التحميل • إعادة المحاولة' : 'عرض المزيد',
              ),
            );
          }
          return rows.isEmpty
              ? const Center(child: Text('لا يوجد نشاط مرتبط بهذا المعرّف'))
              : const SizedBox.shrink();
        },
      ),
    );
  }
}
