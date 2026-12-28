/// Bounded, read-only authorization/snapshot fence for thin patient searches.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show setEquals;

import '../../data/cloud/membership_transport.dart';
import '../../data/db/local_db.dart' show LocalDb;
import '../../data/repositories/repositories.dart' show Repositories;
import '../../data/sync/transport.dart' show PatientSearchRow;

/// Immutable search provenance. Database/repository/context/login/transport
/// identities are compared by identity, never by their revision or display name.
///
/// [allowedClinics] is authorization: null preserves unrestricted local/owner
/// behavior; an empty set denies. [selectedClinic] only narrows presentation.
/// A shared patient's home clinic need not be permitted: search repositories may
/// prove visibility through a linked permitted clinical context. Do not use the
/// registry home clinic alone as an opening authorization check.
class PatientSearchScopeSnapshot {
  PatientSearchScopeSnapshot._({
    required this.databaseIdentity,
    required this.repositoriesIdentity,
    required this.contextIdentity,
    required this.accountEpoch,
    required this.ownerUid,
    required this.authIdentity,
    required this.staffIdentity,
    required this.transportIdentity,
    required this._membershipKey,
    required Set<String>? allowedClinics,
    required this.selectedClinic,
    required this.filterKey,
    required this.serverEnabled,
    required this.localOnly,
    required this.isValid,
    required this.leaseExpiresAt,
  }) : allowedClinics = allowedClinics == null
           ? null
           : Set.unmodifiable(allowedClinics);

  final Object databaseIdentity;
  final Object repositoriesIdentity;
  final Object contextIdentity;
  final int accountEpoch;
  final String? ownerUid;
  final Object? authIdentity;
  final Object? staffIdentity;
  final Object? transportIdentity;
  final Object _membershipKey;
  final Set<String>? allowedClinics;
  final String? selectedClinic;
  final Object? filterKey;
  final bool serverEnabled;
  final bool localOnly;
  final bool isValid;

  /// Exact expiry boundary is still valid, matching membershipLeaseExpired.
  /// Re-read with a live clock on every dispatch/publication/retained-hit read;
  /// this snapshot is not a perpetual capability merely because no DB changed.
  final DateTime? leaseExpiresAt;

  bool permitsClinic(String clinic) =>
      isValid && (allowedClinics?.contains(clinic.trim()) ?? true);

  @override
  bool operator ==(Object other) =>
      other is PatientSearchScopeSnapshot &&
      identical(databaseIdentity, other.databaseIdentity) &&
      identical(repositoriesIdentity, other.repositoriesIdentity) &&
      identical(contextIdentity, other.contextIdentity) &&
      identical(authIdentity, other.authIdentity) &&
      identical(transportIdentity, other.transportIdentity) &&
      accountEpoch == other.accountEpoch &&
      ownerUid == other.ownerUid &&
      staffIdentity == other.staffIdentity &&
      _membershipKey == other._membershipKey &&
      setEquals(allowedClinics, other.allowedClinics) &&
      selectedClinic == other.selectedClinic &&
      filterKey == other.filterKey &&
      serverEnabled == other.serverEnabled &&
      localOnly == other.localOnly &&
      isValid == other.isValid &&
      leaseExpiresAt == other.leaseExpiresAt;

  @override
  int get hashCode => Object.hashAll([
    identityHashCode(databaseIdentity),
    identityHashCode(repositoriesIdentity),
    identityHashCode(contextIdentity),
    identityHashCode(authIdentity),
    identityHashCode(transportIdentity),
    accountEpoch,
    ownerUid,
    staffIdentity,
    _membershipKey,
    allowedClinics == null ? null : Object.hashAllUnordered(allowedClinics!),
    selectedClinic,
    filterKey,
    serverEnabled,
    localOnly,
    isValid,
    leaseExpiresAt,
  ]);
}

/// Shared public snapshot helper, also suitable for the debt panel. Reads only
/// three indexed sync_meta entries; never reads histories or writes metadata.
/// General data revisions intentionally do not retire remote/open-intent
/// provenance: explicit registry hydration must not invalidate its own click.
/// There is no cross-page snapshot guarantee under concurrent ordinary edits.
/// Call with the *current* clock each
/// time, not a clock captured at session construction. Live provider membership
/// and persisted membership are intersected conservatively during transitions.
/// Staff absence/empty clinics retain the existing all-clinics policy.
///
/// Identity and filter arguments must themselves be immutable/stable values.
/// [staffIdentity] should include staff id/role/permission values, not only a
/// mutable map reference. Closing over a WidgetRef after dispose is not safe;
/// lifecycle ownership belongs to the caller (see patient_search_factory.dart).
PatientSearchScopeSnapshot readPatientSearchScope(
  Repositories repos, {
  required Object contextIdentity,
  required int accountEpoch,
  Object? authIdentity,
  Object? staffIdentity,
  Iterable<String> staffClinics = const [],
  Membership? membership,
  bool membershipRevoked = false,
  DateTime? lastRenewedAt,
  required DateTime now,
  String? selectedClinic,
  Object? filterKey,
  bool serverEnabled = false,
  bool localOnly = false,
  Object? transportIdentity,
  bool contextValid = true,
}) {
  final owner = repos.db.getOwnerUid();
  final metadata = {
    for (final row in repos.db.query(
      "SELECT key,value FROM sync_meta WHERE key IN "
      "('membership.scope_hold','membership.cache','membership.revoked','membership.last_renewed_ms')",
    ))
      row['key']: row['value'],
  };
  final raw = metadata['membership.cache'];
  final revoked = metadata['membership.revoked'];
  final renewedRaw = metadata['membership.last_renewed_ms'];
  final renewedMs = int.tryParse('${renewedRaw ?? ''}');
  final cachedRenewed = renewedMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(renewedMs);
  var valid = contextValid && !membershipRevoked && revoked != '1' && metadata['membership.scope_hold'] != '1';
  Set<String>? allowed;
  DateTime? expiry;

  Object? cached;
  void applyMembership(Membership value, DateTime? renewed) {
    if (owner == null ||
        !value.active ||
        !value.permitsPatientActor(owner,cached) ||
        membershipLeaseExpired(
          membership: value,
          lastRenewed: renewed,
          now: now,
        )) {
      valid = false;
    }
    final last = renewed ?? value.lastRenewedAt;
    if (value.isMember && last != null) {
      final end = last.add(Duration(days: value.leaseDays));
      final previousExpiry = expiry;
      if (previousExpiry == null || end.isBefore(previousExpiry)) expiry = end;
    }
    if (value.isClinicScoped) {
      final clinics = value.clinics
          .map((c) => c.trim())
          .where((c) => c.isNotEmpty)
          .toSet();
      final previous = allowed;
      allowed = previous == null ? clinics : previous.intersection(clinics);
    }
  }

  if (raw != null && raw != '') {
    try {
      cached = jsonDecode(raw as String);
      applyMembership(
        Membership.parse(cached),
        cachedRenewed,
      );
    } catch (_) {
      valid = false; // Corrupt cache is not an unrestricted local capability.
    }
  }
  if (membership != null) {
    applyMembership(membership, lastRenewedAt ?? cachedRenewed);
  }
  final staff = staffClinics
      .map((c) => c.trim())
      .where((c) => c.isNotEmpty)
      .toSet();
  if (staff.isNotEmpty) {
    final previous = allowed;
    allowed = previous == null ? staff : previous.intersection(staff);
  }
  final clinic = selectedClinic?.trim();
  final selected = clinic == null || clinic.isEmpty ? null : clinic;
  // Retain the authorization set when only the presentation selection is
  // forbidden; the selection must never expand or redefine those permits.
  if (!valid) allowed = <String>{};
  final permits = allowed;
  if (permits != null &&
      (permits.isEmpty || (selected != null && !permits.contains(selected)))) {
    valid = false;
  }

  return PatientSearchScopeSnapshot._(
    databaseIdentity: repos.db.db,
    repositoriesIdentity: repos,
    contextIdentity: contextIdentity,
    accountEpoch: accountEpoch,
    ownerUid: owner,
    authIdentity: authIdentity,
    staffIdentity: staffIdentity,
    transportIdentity: transportIdentity,
    membershipKey: (
      raw,
      revoked,
      renewedRaw,
      membership == null ? null : jsonEncode(membership.toJson()),
      membershipRevoked,
      lastRenewedAt,
    ),
    allowedClinics: allowed,
    selectedClinic: selected,
    filterKey: filterKey,
    serverEnabled: serverEnabled,
    localOnly: localOnly,
    isValid: valid,
    leaseExpiresAt: expiry,
  );
}

/// Apply a fresh snapshot to one already-consumed remote row, never to a raw
/// transport page. ID, name, file code and server rank/cursor values are retained.
/// A blank/disallowed home clinic under restrictions needs an exact-ID clinical
/// link; equal names, registry home guesses and a first permitted clinic are not
/// authorization. SQL returns at most one clinic string, not clinical histories.
/// Callers must obtain [scope] with the live clock immediately before this call.
PatientSearchRow? projectPatientSearchRemoteRow(
  Repositories repos,
  PatientSearchScopeSnapshot scope,
  PatientSearchRow row,
) {
  if (!scope.isValid ||
      scope.localOnly ||
      !scope.serverEnabled ||
      !identical(scope.repositoriesIdentity, repos) ||
      !identical(scope.databaseIdentity, repos.db.db) ||
      scope.ownerUid != repos.db.getOwnerUid()) {
    return null;
  }
  final selected = scope.selectedClinic;
  final allowed = scope.allowedClinics;
  final home = row.clinicId.trim();
  if (selected == null && allowed == null) return row;
  if (home.isNotEmpty &&
      (selected == null || home == selected) &&
      (allowed == null || allowed.contains(home))) {
    return row;
  }
  if (row.id.trim().isEmpty || (allowed != null && allowed.isEmpty)) {
    return null;
  }

  final uid = scope.ownerUid;
  final ownerSql = uid == null ? '' : ' AND ${LocalDb.ownerPredicate('h.')}';
  final links = <String>[];
  final parameters = <Object?>[];
  for (final (table, fallback) in [
    ('records', 'h.clinic'),
    ('prosthetics', 'h.clinic_id'),
    ('debts', 'NULL'),
  ]) {
    // Preserve explicit JSON clinic override semantics, including nontext/null
    // denial. Never inspect money, phone, names, parent aliases or full payloads.
    final clinic = '''CASE WHEN json_valid(h.data) THEN
      CASE WHEN json_type(h.data, '\$.clinic') IS NOT NULL THEN
        CASE WHEN json_type(h.data, '\$.clinic') = 'text'
          THEN json_extract(h.data, '\$.clinic') END
        ELSE $fallback END ELSE $fallback END''';
    links.add(
      'SELECT trim($clinic) AS clinic FROM $table h '
      'WHERE h.patient_id = ? AND h._deleted = 0$ownerSql',
    );
    parameters.addAll([row.id, ?uid]);
  }
  final permits = allowed == null ? null : (allowed.toList()..sort());
  final linked = repos.db.query(
    'SELECT clinic FROM (${links.join(' UNION ALL ')}) '
    "WHERE clinic IS NOT NULL AND clinic <> '' "
    '${selected == null ? '' : 'AND clinic = ? '}'
    '${permits == null ? '' : 'AND clinic IN (${List.filled(permits.length, '?').join(',')}) '}'
    'ORDER BY clinic COLLATE BINARY LIMIT 1',
    [...parameters, ?selected, ...?permits],
  );
  if (linked.isEmpty) return null;
  return PatientSearchRow(
    id: row.id,
    name: row.name,
    fileCode: row.fileCode,
    clinicId: linked.single['clinic'] as String,
    bucket: row.bucket,
    sortKey: row.sortKey,
  );
}
