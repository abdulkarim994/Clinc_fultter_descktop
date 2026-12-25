/// Thin identity-bearing local/server search cards, continuation and status.
/// Ordinary search renders one ranked union; display never loads history.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart'
    show
        clinicsProvider,
        reposProvider,
        syncContextProvider,
        syncEngineProvider;
import '../../core/search/normalize.dart' show normalizeSearchName;
import '../../core/widgets/app_toast.dart' show showAppToast;
import '../../widgets/app_skeleton.dart'
    show AppSkeleton, AppSkeletonGate, AppSkeletonVariant;
import '../../data/search/patient_search_session.dart';
import '../../data/cloud/patient_visit_view.dart'
    show PatientExactSummaryTransport, PatientVisitViewTransport;
import '../../data/sync/transport.dart' show PatientSearchFailure;
import 'open_patient_profile.dart' show openPatientProfileByName;
import 'cloud_patient_profile.dart' show patientExactReadOnlyPreviewProvider;
import 'patient_profile_target.dart'
    show PatientProfileTarget, patientProfileForTarget;
import 'patient_registry_open.dart'
    show PatientRegistryOpenResult, ensurePatientRegistryIdentity;
import 'patient_search_factory.dart' show createAppPatientSearchSession, explicitOwnerClinicDirectoryMode, explicitOwnerDirectoryClinics;

export 'patient_search_factory.dart' show createAppPatientSearchSession, thinDirectoryAvailable, explicitOwnerClinicDirectoryMode, explicitOwnerDirectoryClinics;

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
    this.onOpenThinTarget,
  });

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

  /// Server-validated exact identity. No local registry hydrate just to view.
  final ValueChanged<PatientProfileTarget>? onOpenThinTarget;

  @override
  ConsumerState<UnifiedSearchServerSection> createState() =>
      _UnifiedSearchServerSectionState();
}

class _UnifiedSearchServerSectionState
    extends ConsumerState<UnifiedSearchServerSection> {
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
    } else if (oldWidget.showAllHits != widget.showAllHits ||
        oldWidget.localOnlyLabel != widget.localOnlyLabel ||
        (_openingScope != null && _openingScope != _scope)) {
      _expireOpen();
    }
  }

  @override
  void dispose() {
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
    final transport = contextAtStart.transport;
    if (explicitOwnerClinicDirectoryMode(ref) &&
        (h.isLocal ||
          !ref.read(patientExactReadOnlyPreviewProvider) ||
          transport is! PatientExactSummaryTransport ||
          transport is! PatientVisitViewTransport ||
          !explicitOwnerDirectoryClinics(ref).contains(clinicName.trim()))) {
      // A designated multi-clinic reader never falls back to a legacy
      // registry hydration or a name-derived opening when exact view fails.
      showAppToast(context, 'تعذّر تأكيد العرض السحابي للملف في العيادة المحددة');
      return;
    }
    if (!h.isLocal &&
        ref.read(patientExactReadOnlyPreviewProvider) &&
        transport is PatientExactSummaryTransport &&
        transport is PatientVisitViewTransport) {
      // The hit came from an authenticated, scope-fenced thin RPC. Re-read
      // current provenance and exact visible object before constructing the
      // navigation target; the profile will verify the live ID on its RPC.
      // Never hydrate the registry by name (it may have empty-phone namesakes).
      final clinic = clinicName.trim();
      if (!isCurrent() ||
          contextAtStart.isStaleEpoch ||
          !identical(contextAtStart.repos, repos) ||
          !identical(contextAtStart.db, repos.db) ||
          h.id.trim().isEmpty ||
          h.name.trim().isEmpty ||
          clinic.isEmpty ||
          clinic != h.clinicId.trim() ||
          !session.serverHits.any((current) => identical(current, h))) {
        showAppToast(context, 'تعذّر تحديد ملف المريض بدقة');
        return;
      }
      final target = PatientProfileTarget(
        name: h.name,
        patientId: h.id,
        clinic: clinic,
        identity: '',
        autoPrint: false,
      );
      final select = widget.onOpenThinTarget;
      if (select != null) {
        select(target);
      } else {
        _openingScope = scope;
        _openingClinic = clinic;
        _opening = h.id; // Ignore rapid repeat taps while the profile is open.
        await Navigator.of(context).push(
          MaterialPageRoute(builder: (_) => patientProfileForTarget(target)),
        );
        if (isCurrent()) setState(_expireOpen);
      }
      return;
    }
    final needsColdSearch = repos.patients.getById(h.id) == null;
    _openingScope = scope;
    _openingClinic = h.clinicId.trim();
    // Lock before awaiting, including the already-local registry fast path.
    _opening = h.id;
    if (needsColdSearch) setState(() {});
    final result = await ensurePatientRegistryIdentity(
      repos: repos,
      contextAtStart: contextAtStart,
      isCurrent: isCurrent,
      currentContext: () => ref.read(syncContextProvider),
      currentRepos: () => ref.read(reposProvider),
      patientId: h.id,
      patientName: h.name,
      searchCold: (name) =>
          ref.read(syncEngineProvider).searchColdPatientsNow(name),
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
    if (s.query.isEmpty && !s.directoryActive) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodySmall?.color?.withValues(alpha: .75);
    final visible = widget.showAllHits ? s.hits : s.serverHits;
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
                    h.isLocal ? Icons.storage_outlined : Icons.cloud_outlined,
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
                    h.fileCode.trim().isNotEmpty
                        ? 'ملف ${h.fileCode.trim()}'
                        : 'رقم الملف غير متاح',
                    clinicDisplayName(h.clinicId, clinics).isNotEmpty
                        ? clinicDisplayName(h.clinicId, clinics)
                        : 'العيادة غير محددة',
                    h.isLocal ? 'على هذا الجهاز' : 'من الخادم',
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
        if (s.hasMore && !s.loadingFirstPage)
          Center(
            child: s.loadingMore
                ? const Padding(
                    padding: EdgeInsets.all(10),
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        semanticsLabel: 'جارٍ تحميل المزيد من النتائج',
                      ),
                    ),
                  )
                : TextButton(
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
