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
import 'patients_logic.dart' show ClinicPatientRow;
import 'clinic_scope.dart' show clinicScopedKey, medicalScopedKey;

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
  bool more = true;
  bool get busy => _flight != null;

  Future<void> load({bool retry = false}) async {
    if (_disposed || busy || !more || (failed && !retry)) return;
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
      _flight = null;
      if (!_disposed) notifyListeners();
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
    .family<ClinicDirectory, (String, SupabaseTransport, int, String)>((
      ref,
      key,
    ) {
      final pager = ClinicDirectory(key.$1, key.$2.clinicDirectoryPage);
      scheduleMicrotask(pager.load);
      return pager;
    });

/// Historical identities are owner-only, just like the history search RPC.
/// Restricted users retain the existing membership-filtered local cards.
ClinicDirectory? watchClinicDirectory(WidgetRef ref, String clinic) {
  if (clinic.trim().isEmpty ||
      ref.watch(cloudConfigProvider) == null ||
      !ref.watch(onlineProvider)) {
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
      member.locked ||
      member.permissionLeaseExpired ||
      (staff != null && !staffIsAdmin(staff)) ||
      !ref.watch(clinicsProvider).contains(clinic)) {
    return null;
  }
  return ref.watch(
    _directoryProvider((
      clinic.trim(),
      api,
      ref.watch(accountEpochProvider),
      account.user.uid,
    )),
  );
}

class ClinicDirectoryList extends StatefulWidget {
  const ClinicDirectoryList({
    super.key,
    required this.directory,
    required this.controller,
    required this.local,
    required this.open,
    required this.opening,
    required this.hidden,
    required this.pending,
  });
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
      final localOnly = d.hits.isEmpty && (d.failed || !d.more)
          ? widget.local.keys.toList()
          : widget.pending.toList();
      final visible = hits.length + localOnly.length;
      final loading = d.busy || (d.more && d.hits.isEmpty && !d.failed);
      if (!loading && d.more && !d.failed) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(d, widget.directory)) _scroll();
        });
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
          final h = hits[index - localOnly.length];
          final native = widget.local[h.id];
          if (native != null) return native(context);
          final subtitle = [
            if (h.registered && h.fileCode.isNotEmpty) 'ملف ${h.fileCode}',
            if (!h.registered) 'سجل سابق',
            if (h.lastActivity.isNotEmpty)
              'آخر نشاط ${h.lastActivity.split('T').first}',
          ];
          return Card(
            key: ValueKey('directory-row-${h.id}'),
            margin: const EdgeInsets.symmetric(vertical: 4),
            child: ListTile(
              leading: CircleAvatar(
                radius: 18,
                child: Icon(
                  h.registered ? Icons.person_outline : Icons.history,
                  size: 19,
                ),
              ),
              title: Text(
                h.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              subtitle: subtitle.isEmpty
                  ? null
                  : Text(
                      subtitle.join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
              trailing: widget.opening == h.id
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.chevron_left_rounded),
              onTap: widget.opening == null ? () => widget.open(h) : null,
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
  );
}
