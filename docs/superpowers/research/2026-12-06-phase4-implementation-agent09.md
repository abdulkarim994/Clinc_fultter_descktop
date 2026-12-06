# Phase 4 implementation — Agent09 debt transport

## Contract and ownership

Read the Phase4 design, implementation Task09/global constraints, discovery09
and discovery08 before edits. Own only the debt transport/fake, owning regression
test, this report and one new migration/rollback/witness set. No nested agents,
git mutation, dependency/Windows changes, network, production or SQL execution.

- Preserve the existing `searchDebts` API. Add optional
  `CancellableDebtsCloudSearchTransport.searchDebtsCancellable(query, cancellation)`
  using Agent01's `PatientSearchCancellation` from `data/sync/transport.dart`.
- Scope cancellation to a single HTTP request; never close a shared client.
- Malformed successful payloads are atomic failures, not empty/partial success.
  Blank/missing legacy patient IDs remain valid; debt IDs must be nonblank text.
- Preserve `safeDebtNum`, `effectiveDebtStatus`, date/status/tenant/RLS behavior.
- Latest checked-in debt RPC is 0124, not original 0112. Discovered 0136 unused
  after migrations through 0135. The only planned SQL function change is its
  file-code lateral projection: require exact nonblank patient ID, never name.
- Ruling: record execution in this exclusively owned report; do not create shared
  workflow ledgers or worktrees because parent explicitly forbids other writes.

## RED evidence

`powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent09-red -Tests test/phase4_debt_transport_test.dart`

First serial run: **6 passed / 16 failed**, exit 1, log
`.superpowers/phase4-verification/agent09-red-20261205-233848266.log`.
Behavioral failures included all 14 malformed HTTP payload/row cases and missing
P2/blank-ID debts borrowing same-name P1's code. The new migration source test
also failed because its approved new files did not yet exist. This was not a
compile-failure-only RED.

Second serial RED (after adding cancellation/deleted-row regressions): **7 passed
/ 23 failed**, exit 1, log
`.superpowers/phase4-verification/agent09-red-20261205-234115885.log`.
The six cancellation tests failed on the absent optional capability (runtime
NoSuchMethodError, not compilation); the deleted exact-patient test reproduced
the old code projection. The first behavioral RED above remains the defect proof.

## Implementation

- Real and fake implement the optional capability; base API remains unchanged.
  Real HTTP uses `http.AbortableRequest` and its own cancellation signal, with
  cancellation checks/races around token wait, response and refresh. Canceled
  attempts cannot start obsolete refresh/retry, even with a client ignoring abort.
- Complete response decoding is atomic: non-list/non-map/malformed text/blank
  debt identity throws `FormatException`; `[]` remains successful empty. Numeric
  parsing and absent/blank patient-ID compatibility are unchanged. Unknown
  additive fields remain accepted. Raw IDs are validated, never rewritten.
- Fake file-code lookup requires the exact nonblank live patient ID, never name.
  Same-name distinct IDs and duplicate code holders keep all distinct debt rows.
- Authored `0136_debt_file_code_exact_identity.sql` under migrations/rollback and
  `witness_0136_debt_file_code_exact_identity.sql` under witnesses. New function
  differs from 0124 **only** in the lateral projection predicate/order. Rollback
  restores precisely the previous function and grants, not a broader schema.
- Own Dart files formatted; self-review inspected the owned diff. No change to
  `safeDebtNum`, `effectiveDebtStatus`, or fake date/status/money computations.

## Verification

First GREEN attempt: **29 passed / 1 failed**, exit 1, log
`.superpowers/phase4-verification/agent09-green-20261205-234431511.log`.
All transport/fake/cancellation checks passed. The source comparison failure was
traced to historical CRLF versus new LF, not a SQL-expression mismatch. Normalize
only EOLs in the source comparison helper; all function/grant text still compared.

Final serial GREEN: **30 passed / 0 failed / 0 skipped**, exit 0:

`powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent09-green -Tests test/phase4_debt_transport_test.dart`

Log: `.superpowers/phase4-verification/agent09-green-20261205-234617471.log`.
Includes actual injected HTTP malformed map/null/non-map/malformed-sentinel
replies versus legitimate `[]`, UTF8/eight RPC params, debt identity validation,
legacy patient-ID preservation, request abort isolation, late401/refresh/token
cancel races, legacy401 retry, exact fake projection, duplicate code holders and
new SQL function/rollback text preservation. All 30 tests ran; none disabled.

SQL is **unapplied**; source witness is **NOT EXECUTED PostgreSQL**, not server
parity or RLS proof. Parent owns integration/analyzer/full-suite verification.

## Remaining boundaries / handoff

- Agent08 consumes the optional interface using the shared Agent01 cancellation
  type; sessions still need generation/scope guards for unsupported/racing abort.
- Injected HTTP tests prove per-request abort signal delivery and no client close,
  not real socket/resource release or termination of PostgreSQL statements.
- Deployment is deliberately unchanged. Until separately reviewed/applied, the
  actual backend can still return the old namesake-derived file code. The client
  cannot establish provenance of a code already wrongly projected by that RPC.
- Witness fixture/role assertions are authored for a separately authorized
  disposable database. No deployed-schema, grants, tenant/RLS behavior or financial
  runtime parity has been executed/certified here. Source comparison proves the
  new definition preserves those expressions/checks, not their runtime results.
- Fake remains a single-owner fixture, not a tenant/RLS implementation. Its
  optional `_deleted` patient marker models live/deleted projection only.
- No other owners' files/old SQL/tests were modified; no commits/staging/resets,
  deployment, network requests, SQL application, dependencies or Windows edits.

## Parent-review follow-up — request deadline and fake virtual dispatch

Source inspection confirmed both follow-up findings: `send().timeout(timeout)`
could report a deadline without completing an HTTP abort trigger, and the inherited
fake capability called private `_search` rather than a subclass's overridden
legacy `searchDebts`. The planned repair keeps the public API and SQL untouched.

Tests authored before product edits: four `testWidgets` virtual-time cases cover
legacy/cancellable requests stalled in headers/body, a separately timed concurrent
request remaining usable, unchanged caller cancellation flags and no client close.
Three fake regressions cover legacy-only override results/query forwarding,
cancellation while that override is gated, and an override delegating to `super`
without recursion/bypass.

Follow-up serial RED: **30 passed / 7 failed**, exit 1, log
`.superpowers/phase4-verification/agent09-red-20261205-235214891.log`.
All four deadlines returned `TimeoutException` without an observed abort signal;
all three fake cases demonstrated bypass of legacy overrides. Original tests
remained green. No compile-only failure or assertion reduction.

Repair: each real HTTP attempt now owns `timedOut = Completer<void>()`; its abort
trigger races only that future with an optional caller cancellation future.
`onTimeout` completes **only** the request-owned signal and throws the deadline
error. Caller cancellation objects and shared clients are never closed/canceled.
The fake capability races cancellation against virtual `searchDebts(query)`;
the base legacy method uses private `_search` and cannot recurse through the
capability. Arbitrary overridden/gated fake work may finish after cancellation,
but its obsolete result is not returned by the canceled call.

Follow-up serial GREEN: **37 passed / 0 failed / 0 skipped**, exit 0:

`powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent09-green -Tests test/phase4_debt_transport_test.dart`

Log: `.superpowers/phase4-verification/agent09-green-20261205-235330905.log`.
All four deadline/abort-isolation cases and all three fake-override cases passed,
along with the prior 30 tests. Own Dart files formatted and self-reviewed. No
assertions were weakened and no other owner's files were edited.

This remains HTTP signal evidence, **not** proof of socket resource release or SQL
termination. No SQL artifacts were edited/applied in this follow-up; migration
0136 remains unapplied and its PostgreSQL witness remains unexecuted.
