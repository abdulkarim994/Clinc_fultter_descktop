# Phase 4 implementation — Agent04

## Ownership / constraints

Only new `lib/features/patients/patient_search_scope.dart`, new
`lib/features/patients/patient_search_factory.dart`,
`test/phase4_search_scope_test.dart` and this report are edited. No Git mutations,
dependencies, Windows files, production operations, nested agents or Phase3
source edits. Agent05 owns factory re-export/removal in unified_search_section.

## Public APIs (Agent08 can reuse directly)

```dart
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
});

PatientSearchSession createAppPatientSearchSession(
  WidgetRef ref, {
  String? Function()? clinicFilter,
  bool Function()? localOnly,
  Object? Function()? filterKey,
});

PatientSearchRow? projectPatientSearchRemoteRow(
  Repositories repos,
  PatientSearchScopeSnapshot scope,
  PatientSearchRow row,
);
```

`PatientSearchScopeSnapshot` is immutable with stable value equality; DB, repos,
context, auth and transport fields use identity comparison. Public fields:
`databaseIdentity`, `repositoriesIdentity`, `contextIdentity`, `accountEpoch`,
`ownerUid`, `authIdentity`, `staffIdentity`, `transportIdentity`,
`allowedClinics`, `selectedClinic`, `filterKey`, `serverEnabled`, `localOnly`,
`isValid`, `leaseExpiresAt`; method `bool permitsClinic(String clinic)`.
Its private equality fingerprint includes raw persisted membership/cache renewal
and live membership state. Callers can return the snapshot directly as scopeKey.
No current-clock instant or general data revision is included in equality.

The helper reads only the three indexed membership sync_meta entries and owner
metadata, never histories and never writes. It reuses `Membership.parse` and
`membershipLeaseExpired`, including the exact strict-`>` expiry boundary and
existing absent-renewal behavior. Persisted/live membership and staff clinics
are intersected. Null permits preserve local/owner/no-owner compatibility; empty
permits deny. Malformed/revoked/inactive/wrong-tenant caches fail closed.
Presentation clinic may narrow but never expand authorization. Shared registry
home clinic is not independently denied: Agent03's local repository proves and
projects a permitted exact-ID clinical context without materializing histories.

General data revisions deliberately do not retire remote/open-intent provenance:
explicit bounded registry hydration must not invalidate its own authorized click.
No cross-page snapshot completeness under arbitrary concurrent edits is claimed.

## Wiring / cleanup

Factory supplies the actual `LocalPatientSearchRepository.searchPage` seam,
current SyncContext transport/online gate and cloud/feature/localOnly gates.
Provider listeners use `WidgetRef.listenManual` outside build. Relevant provider
changes queue one microtask refresh (never synchronous notify during build).
Caller-owned selected-clinic/rich-filter changes call `session.refreshScope()`.
Lease timer schedules just after the exact valid boundary, independent of writes.
Agent01's `onDispose` hook marks the factory dead, cancels the timer and closes
all subscriptions. Every callback checks its captured BuildContext.mounted plus
the alive flag before reading WidgetRef; no asynchronous callback reads a dead ref.

## Verification evidence / current integration status

- RED: required serial runner `-Label agent04-red -Tests test/phase4_search_scope_test.dart`
  failed compilation because the new scope file did not yet exist (not a
  behavioral RED).
- Initial GREEN attempt: 5 passed / 1 failed. It exposed authorization-set loss
  when only selected presentation clinic was invalid. Fixed by retaining the
  intersected permit set while marking presentation invalid.
- Next GREEN attempt was compile-blocked by concurrent Agent08 sources:
  nullable cascade at debts_cloud_search_panel.dart:205 and unpromoted optional
  `searchDebtsCancellable` at debts_cloud_search.dart:196. Parent notified; no
  foreign edits made. The test file now also mounts the actual factory for local
  continuation, pending revocation/unmount, lease timer and staff/shared context.
- Only owning Dart files formatted. No global analyzer/full suite run by worker.
- Integrated owning test run then reached **11 passed / 0 failed**, serial label
  `agent04-green`, log `.superpowers/phase4-verification/agent04-green-20261205-234755819.log`.
  The prior intermediate 9/11 run exposed fixture misuse of patient `clinic`
  instead of the registry's actual `clinic_id`; fixture columns were corrected,
  not assertions weakened. Shared clinical links still use their actual clinic.
- After a final owned null-safety/style-only cleanup, the latest rerun was
  compile-blocked by a concurrent Agent01 edit at
  `patient_search_session.dart:425`: unpromoted optional transport's
  `searchPatientsV2Cancellable`. Log
  `.superpowers/phase4-verification/agent04-green-20261205-234930213.log`.
  Parent notified; the 11-pass evidence is not certification of this newer tree.

## Remote eligibility follow-up

Parent approved Agent01's optional
`PatientSearchRow? Function(PatientSearchRow)? remoteRowProjection` seam. Factory
now wires it; raw pages are never prefiltered. Null excludes only after raw
cursor/progress consumption, preserving bounded sparse-page draining.

`projectPatientSearchRemoteRow` rechecks snapshot/repository/DB/owner identity and
localOnly/server state. A nonempty permitted home clinic passes; a restricted
blank/disallowed home clinic needs a live owner-visible exact-patient-ID link in
records/prosthetics/debts. The probe projects only one actual clinic string with
LIMIT 1 and guarded JSON precedence. Only clinic metadata is projected: no
patient names, phones, financial fields or synthetic patient IDs, and clinical
histories are never materialized. It searches all matching contexts
before choosing an actual permitted context: an earlier disallowed clinic cannot
hide a proven shared ID. Server ID/name/code/bucket/sortKey stay unchanged.
Unrestricted, unselected searches preserve existing blank-clinic behavior.
Restricted shared remote IDs without local clinical evidence fail closed; this
is not a claim of backend-global shared-patient search completeness.

Behavioral follow-up RED (`agent04-red-20261205-235247124.log`) reached 11 pass /
2 fail: the first exposed unauthorized staff-A remote rows and the second lost
a proven shared row under selected B. Tests assert raw cursor `excluded-19`
after a fully excluded first page, allowed later row, staff intersection, blank
denial without exact proof, preserved shared context/file code, selected-clinic
authorization and no DB writes. Follow-up GREEN is pending serial runner below;
one foreground attempt timed out during loading after 120 seconds, with no
result claim. A background serial runner was started instead of polling.

Follow-up GREEN completed **14 passed / 0 failed**, label `agent04-green`, log
`.superpowers/phase4-verification/agent04-green-20261205-235903730.log`.
This includes the unrestricted blank/localOnly control and shared rows with
blank/outside homes, multiple exact local clinical contexts, no name inference,
staff-B intersection and a denied selected A. Projection errors are surfaced by
Agent01's atomic staging as `PatientSearchFailure.unreachable`; no cursor is
committed on a failed projection. Only owning files were formatted afterward;
the final post-format serial verification result is recorded below.

Final post-format GREEN: **14 passed / 0 failed**, exit 0, label `agent04-green`,
log `.superpowers/phase4-verification/agent04-green-20261206-000019766.log`.
Product/test sources are ready for parent source freeze and integration review.

No remaining Agent04 API blocker. Boundaries remain: no live backend or device
certification; no arbitrary-concurrent-edit snapshot completeness; restricted
remote shared IDs lacking exact local clinical evidence remain unavailable.
