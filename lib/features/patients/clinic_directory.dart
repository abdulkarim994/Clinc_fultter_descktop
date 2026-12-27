import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../app/providers.dart';
import '../../data/cloud/supabase_transport.dart';
import '../../data/search/patient_search_session.dart' show PatientSearchHit;
import '../../data/sync/transport.dart';
import '../../widgets/app_skeleton.dart';
import '../staff/staff_session.dart' show currentStaffProvider, staffIsAdmin;
import 'archive_store.dart';
import '../../core/utils/ar_normalize.dart' show arNorm;
import 'patient_profile_identity.dart' show resolvePatientProfileSource;
import 'patients_logic.dart' show ClinicPatientRow, PatientAgg;
import 'clinic_scope.dart' show clinicScopedKey, medicalScopedKey;

typedef DirectoryCardBuilder =
    Widget Function(PatientSearchHit hit, VoidCallback? open);

extension DirectoryDisplay on PatientSearchHit {
  // Display only. Never use this projection for identity or money operations.
  ClinicPatientRow get displayRow => ClinicPatientRow(
    agg: PatientAgg(name, clinicId)..lastDate = lastActivity.split('T').first,
    hasDebt: false,
    hasPros: false,
    hasReport: false,
    phones: '',
  );
  String get directorySubtitle => [
    if (fileCode.isNotEmpty) 'ملف $fileCode',
    if (lastActivity.isNotEmpty) 'آخر نشاط ${lastActivity.split('T').first}',
  ].join(' • ');
}

typedef DirectoryRead =
    Future<List<PatientSearchRow>> Function(
      String clinic,
      PatientSearchRow? after,
      PatientSearchCancellation token,
    );

/// Scope and lifetime follow the currently visible clinic. No persistent
/// coverage markers, history fetches or local patient creation on scroll.
class ClinicDirectory extends ChangeNotifier {
  ClinicDirectory(this.clinic, this._read);
  final String clinic;
  final DirectoryRead _read;
  final hits = <PatientSearchHit>[];
  final _ids = <String>{};
  final _cursors = <(String, String)>{};
  PatientSearchRow? _after;
  PatientSearchCancellation? _flight;
  bool _disposed = false;
  bool failed = false;
  bool online = true;
  bool _resumePage = false;
  void connectivity(bool next) {
    if (online == next || _disposed) return;
    online = next;
    if (!online) {
      _resumePage = busy || failed;
      _flight?.cancel();
      _flight = null;
      failed = false;
    }
    notifyListeners();
    if (next && (hits.isEmpty || failed || _resumePage)) {
      _resumePage = false;
      unawaited(load(retry: true));
    }
  }

  bool more = true;
  bool get busy => _flight != null;
  bool contains(String id) => _ids.contains(id);

  Future<void> load({bool retry = false}) async {
    if (_disposed || !online || busy || !more || (failed && !retry)) return;
    final token = _flight = PatientSearchCancellation();
    failed = false;
    notifyListeners();
    try {
      final page = await _read(clinic, _after, token);
      if (_disposed || token.isCancelled) return;
      if (page.isNotEmpty) {
        final last = page.last;
        if (!_cursors.add((last.lastActivity, last.id))) {
          throw const FormatException('Directory cursor did not advance');
        }
        _after = last;
      }
      for (final row in page) {
        if (_ids.add(row.id)) hits.add(PatientSearchHit.fromRow(row));
      }
      more = page.length == 20;
    } catch (_) {
      if (!_disposed && !token.isCancelled) failed = true;
    } finally {
      if (identical(token, _flight)) {
        _flight = null;
        if (!_disposed) notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _flight?.cancel();
    super.dispose();
  }
}

final _directoryProvider = ChangeNotifierProvider.autoDispose
    .family<
      ClinicDirectory,
      (String, SupabaseTransport, int, String, int, int)
    >((ref, key) {
      final pager = ClinicDirectory(key.$1, key.$2.clinicDirectoryPage);
      pager.online = ref.read(onlineProvider);
      ref.listen(onlineProvider, (_, next) => pager.connectivity(next));
      scheduleMicrotask(pager.load);
      return pager;
    });

/// Historical identities are owner-only, just like the history search RPC.
/// Restricted users retain the existing membership-filtered local cards.
ClinicDirectory? watchClinicDirectory(WidgetRef ref, String clinic) {
  if (clinic.trim().isEmpty || ref.watch(cloudConfigProvider) == null) {
    return null;
  }
  final sync = ref.watch(syncContextProvider);
  final api = sync.transport;
  final member = ref.watch(membershipProvider);
  final staff = ref.watch(currentStaffProvider);
  final account = ref.watch(authProvider);
  if (api is! SupabaseTransport ||
      sync.isStaleEpoch ||
      account is! SignedIn ||
      account.user.uid != sync.db.getOwnerUid() ||
      !member.isOwner ||
      member.membership?.active != true ||
      member.membership?.tenantId != account.user.uid ||
      member.locked ||
      member.permissionLeaseExpired ||
      (staff != null && !staffIsAdmin(staff)) ||
      !ref.watch(clinicsProvider).contains(clinic)) {
    return null;
  }
  final directory = ref.watch(
    _directoryProvider((
      clinic.trim(),
      api,
      ref.watch(accountEpochProvider),
      account.user.uid,
      member.membership!.epoch,
      member.membership!.permissionEpoch,
    )),
  );
  // Preserve the full native, paginated list on an offline first open.
  return !directory.online && directory.hits.isEmpty ? null : directory;
}

class ClinicDirectoryList extends StatefulWidget {
  const ClinicDirectoryList({
    super.key,
    required this.buildCard,
    required this.directory,
    required this.controller,
    required this.local,
    required this.open,
    required this.opening,
    required this.hidden,
    required this.pending,
  });
  final DirectoryCardBuilder buildCard;
  final ClinicDirectory directory;
  final ScrollController controller;
  final Map<String, WidgetBuilder> local;
  final Set<String> hidden;
  final Set<String> pending;
  final ValueChanged<PatientSearchHit> open;
  final String? opening;

  @override
  State<ClinicDirectoryList> createState() => _ClinicDirectoryListState();
}

class _ClinicDirectoryListState extends State<ClinicDirectoryList> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_scroll);
  }

  @override
  void didUpdateWidget(ClinicDirectoryList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_scroll);
      widget.controller.addListener(_scroll);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_scroll);
    super.dispose();
  }

  void _scroll() {
    final scroll = widget.controller;
    if (scroll.positions.length != 1 || !scroll.position.hasContentDimensions) {
      return;
    }
    if (scroll.position.extentAfter < 250) unawaited(widget.directory.load());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.directory,
    builder: (context, _) {
      final d = widget.directory;
      final hits = [
        for (final h in d.hits)
          if (!widget.hidden.contains(h.id) && !widget.pending.contains(h.id))
            h,
      ];
      final localOnly = d.hits.isEmpty && (!d.online || d.failed || !d.more)
          ? widget.local.keys.toList()
          : widget.pending.toList();
      final offline = !d.online && d.hits.isNotEmpty
          ? widget.local.keys
                .where(
                  (id) =>
                      !d.contains(id) &&
                      !widget.pending.contains(id) &&
                      !widget.hidden.contains(id),
                )
                .toList()
          : const <String>[];
      final visible = hits.length + localOnly.length + offline.length;
      final loading =
          d.online && (d.busy || (d.more && d.hits.isEmpty && !d.failed));
      if (d.online && !loading && d.more && !d.failed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(d, widget.directory)) _scroll();
        });
      }
      if (!d.online && visible == 0) {
        return const Center(child: Text('لا توجد ملفات محفوظة على هذا الجهاز'));
      }
      if (!loading && !d.failed && !d.more && visible == 0) {
        return const Center(child: Text('لا يوجد مرضى في هذه العيادة'));
      }
      return ListView.builder(
        key: ValueKey(d),
        controller: widget.controller,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 88),
        itemCount:
            visible +
            (loading
                ? 20
                : d.failed
                ? 1
                : 0),
        itemBuilder: (context, index) {
          if (index >= visible) {
            if (d.failed) {
              return TextButton.icon(
                key: const Key('directory-retry'),
                onPressed: () => d.load(retry: true),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('إعادة تحميل قائمة العيادة'),
              );
            }
            return SizedBox(
              key: ValueKey('directory-skeleton-$index'),
              height: 80,
              child: const AppSkeleton(
                variant: AppSkeletonVariant.patientCard,
                itemCount: 1,
                height: 70,
              ),
            );
          }
          if (index < localOnly.length) {
            return widget.local[localOnly[index]]!(context);
          }
          final offset = index - localOnly.length;
          if (offset >= hits.length) {
            return widget.local[offline[offset - hits.length]]!(context);
          }
          final h = hits[offset];
          final native = widget.local[h.id];
          if (native != null) return native(context);
          final opening = widget.opening == h.id;
          return KeyedSubtree(
            key: ValueKey('directory-row-${h.id}'),
            child: Stack(
              children: [
                widget.buildCard(
                  h,
                  widget.opening == null ? () => widget.open(h) : null,
                ),
                if (opening)
                  const Positioned(
                    left: 16,
                    right: 16,
                    bottom: 4,
                    child: LinearProgressIndicator(minHeight: 2),
                  ),
              ],
            ),
          );
        },
      );
    },
  );
}

Map<ClinicPatientRow, String> directoryLocalIds(
  WidgetRef ref,
  List<ClinicPatientRow> rows,
) {
  final repos = ref.watch(reposProvider);
  final byName = repos.patients.directoryCandidates(
    rows.map((r) => r.agg.name),
  );
  final result = <ClinicPatientRow, String>{};
  for (final row in rows) {
    final agg = row.agg;
    final source = resolvePatientProfileSource(
      repos,
      name: agg.name,
      phone: agg.phone,
      identity: agg.identity,
      candidatesForName: byName[arNorm(agg.name)] ?? const [],
    );
    if (source.patientId case final id?) result[row] = id;
  }
  return result;
}

/// Adapt only the bounded native cards. Do not resolve the whole registry by
/// name. A matching primary key keeps the existing edit / print controls.
Widget directoryBody(
  WidgetRef ref,
  ClinicDirectory directory,
  ScrollController scroll,
  Map<String, WidgetBuilder> local,
  ValueChanged<PatientSearchHit> open,
  String? opening,
  DirectoryCardBuilder buildCard,
) {
  final repos = ref.watch(reposProvider);
  final archived = PatientArchiveStore(repos.settings).archivedKeys();
  final hidden = <String>{};
  if (archived.isNotEmpty) {
    final scoped = {
      for (final key in archived)
        if (key.contains('|')) key.substring(0, key.lastIndexOf('|')),
    };
    final byId = repos.patients.getByPatientIds([
      for (final h in directory.hits)
        if (h.registered &&
            scoped.contains(clinicScopedKey(h.name, directory.clinic)))
          h.id,
    ]);
    for (final h in directory.hits) {
      final base = clinicScopedKey(h.name, directory.clinic);
      if (archived.contains(base) ||
          (h.registered &&
              scoped.contains(base) &&
              archived.contains(
                medicalScopedKey(
                  h.name,
                  directory.clinic,
                  byId[h.id]?['phone'],
                ),
              ))) {
        hidden.add(h.id);
      }
    }
  }
  final pending = <String>{};
  if (local.isNotEmpty) {
    final owner = repos.db.ownerClause();
    final ids = local.keys.toList();
    for (final row in repos.db.query(
      'SELECT id FROM patients WHERE _deleted=0 AND _dirty=1 AND id IN (${List.filled(ids.length, '?').join(',')}) ${owner.sql}',
      [...ids, ...owner.params],
    )) {
      pending.add(row['id'] as String);
    }
  }
  return ClinicDirectoryList(
    directory: directory,
    controller: scroll,
    local: local,
    hidden: hidden,
    pending: pending,
    open: open,
    opening: opening,
    buildCard: buildCard,
  );
}
