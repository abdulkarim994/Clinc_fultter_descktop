# Selective sync capability and rollout contract

This is an incremental, bounded owner-preview rollout, not a migration of an
existing local replica or certification that all application workflows support
selective data. A Supabase client negotiates `selective_sync_capability_v1`
before any sync engine call is admitted. The migration creates a read-only,
authenticated RPC; it does not enroll an owner, apply a production migration,
or change any canonical row. No production credentials or patient data are
needed for the disposable SQL witness.

A supported reply requires explicit private rollout enrollment, exact owner
identity (not a restricted clinic member), exactly one clinic, available and
authorized scoped RPCs, and strict split-control proof. Staff and legacy-only
configuration stay on the established path. Only a fresh local replica with no
legacy cursor, canonical patient/finance rows, pending queue, or upload/CAS
intent can adopt this protocol. A durable account marker records adoption.
Failures and removal of eligibility on an adopted replica block startup instead
of silently downloading the whole account; staged local changes remain intact.
An existing replica remains legacy pending a real replica migration plan.

Until the exact profile route is approved for automatic rollout, positive
enrollment additionally requires an explicit exact-profile preview build
switch (`PATIENT_EXACT_READ_ONLY_PREVIEW` or the coordinated
`CLINIC_STABILIZATION_PREVIEW` with an exact signed-in
match using exactly one of `CLINIC_STABILIZATION_PREVIEW_OWNER_UID` or
`CLINIC_STABILIZATION_PREVIEW_OWNER_UID_SHA256` (64 lowercase hex digits of
SHA-256 over the exact UID)). The latter never grants enrollment; see
`docs/stabilization/COORDINATED_PREVIEW_APK_AR.md` for a separate test APK. Without it the enrolled clean device stays blocked rather than
opening a legacy editor against a partial replica.

Do not enroll real accounts yet: exact profile mutation and attachment
coverage, current-month/annual finance, linked patient search, debt filters,
calendar/queue/dashboard coverage, shared clinics/staff and offline behavior need
end-to-end certification. Selective mode intentionally cannot claim global
coverage. No cache eviction/cleanup is enabled by this handshake. The schema
rollback only removes the handshake function. It does not remove or erase any
client marker, scoped cursor, or pending row; already adopted clients fail
closed until the original capability is restored or a safe migration exists.

Validation: run `node supabase/tests/run_selective_sync_capability_local.mjs
<path-to-pglite-module>` against a disposable synthetic database. Flutter
unit/widget tests cover clean enrolled startup, legacy/non-enrolled clients,
unknown negotiation, account change, late local mutations, and retention of
pending rows. No latency claim is made by these correctness tests.
