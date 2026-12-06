# Phase 4 implementation — Agent02 / patient search transport

## Scope and consumed contract

Read the binding `2026-12-06-phase4-search-design.md`, implementation plan/global constraints/task02, and discovery reports Agent08 transport / Agent03 cancellation. Product edits are restricted to `lib/data/cloud/supabase_transport.dart` and `lib/data/sync/fake_server.dart`; owning tests are `test/phase4_search_transport_test.dart`. Consumes Agent01's exact optional `CancellablePatientSearchTransport` / `PatientSearchCancellation` interface; no shared DTO edits, nested agents, dependency changes, git mutations, Windows configuration edits, SQL execution, deployments or external/production requests. The authorized native HTTP witness binds only `127.0.0.1` on an ephemeral port.

## Implementation

- Both transports implement the optional capability with unchanged named arguments/default raw limit 21. Supabase's old `searchPatientsV2` API delegates with a fresh cancellation signal. Following parent review, the fake's legacy API delegates to a private base implementation; its cancellable wrapper calls the virtual legacy API to preserve existing subclass overrides without recursion.
- Supabase patient search alone uses `http.AbortableRequest`, shared-client `send`, and `Response.fromStream`. Each HTTP attempt has a scoped abort trigger combining caller cancellation and its own timeout; timeout covers headers **and** streamed body. The shared client is never closed. Existing `_rpc` behavior for unrelated operations is unchanged.
- Guards run before token acquisition, after token acquisition, before dispatch, before starting 401 refresh, after refresh and before retry/publication. Cancellation races only the search continuation; token/refresh source Futures stay observed and are not cancelled. An unrelated RPC can finish using the same refresh Future after the search is cancelled. At most one 401 retry is retained.
- Parsing is entirely inside the no-throw result boundary. Non-list payloads, oversized pages, any non-map row, missing/blank/non-string IDs, missing/non-integral/out-of-range buckets, missing/non-string cursor keys and non-string non-null display fields fail the **entire** page. No `whereType` filtering, shortened sentinel page, partial rows or malformed-success-empty. Valid empty arrays, additive columns, nullable/missing optional display fields, empty keys and buckets 0..3 remain accepted. Keys and IDs are returned untouched; sort keys are never interpreted or reconstructed.
- Invalid outgoing limits (outside 1..50) or cursors (bucket outside 0..3 / blank ID) fail before token/network work. A session page size 49 therefore still supports its raw 50-row request.
- Fake search now compares UTF-8 bytes for final tuple ordering, keyset continuation and fuzzy tie ordering. The independent U+E000 / U+1F600 fixture proves the prior UTF-16 ordering defect. Its approximate trigram algorithm is deliberately retained; no speculative SQL, authorization model or fuzzy-threshold rewrite was made.
- Ran `dart format` on the three owned Dart files only; this also introduces formatter-only changes in existing methods without changing their behavior.

## Verification ledger

All test invocations used only:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent02-red -Tests test/phase4_search_transport_test.dart
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent02-green -Tests test/phase4_search_transport_test.dart
```

1. Behavioral RED, `agent02-red-20261205-233713303.log`: compiled; **6 passed / 20 failed**. Reproduced malformed success/partial dropping, bucket cast escaping the result boundary, and reversed Unicode fake keyset ordering before implementation.
2. Expanded-interface RED, `agent02-red-20261205-233825978.log`: **compile failure**, not behavioral RED, because the owned transports did not yet implement `searchPatientsV2Cancellable`. Agent01's shared cancellation types had become available by this run.
3. First GREEN attempt, `agent02-green-20261205-234011356.log`: **33 passed / 2 failed**. Both failures were test-double teardown timeouts when no request had been dispatched: an unlistened stream controller's close Future could not settle. Replaced that test-only queue with explicit pending-request completers; did not weaken product assertions.
4. Expanded native witness run, `agent02-green-20261205-234412613.log`: **35 passed / 1 failed**. Flutter's suite-wide synthetic HTTP client intercepted the localhost request, yielding no server dispatch. The test now explicitly uses Dart's inherited native HTTP factory only for its localhost client; no global override is changed.
5. Final integrated owning run, `agent02-green-20261205-234709370.log`: **36 passed / 0 failed, exit 0**. Includes the localhost native IOClient witness, shared-client A/B/unrelated isolation and shared-refresh tests. `dart format --output=none --set-exit-if-changed` on the three owned Dart files subsequently reported 0 changed; scoped `git diff --check` reported no whitespace errors.

Coverage includes exact five RPC parameters, null first-page cursor, default 21, Arabic request/response UTF-8, opaque colon-bearing fuzzy cursor round-trip, all four buckets, malformed sentinel, valid empty, bounded request validation, abort-aware custom BaseClient A/B/unrelated isolation, pre-token cancellation, token-wait cancellation, obsolete-401 refresh suppression, cancellation during shared refresh, one identical-payload refresh/retry, stalled-body timeout abort and fake optional capability. The added localhost witness checks the underlying installed `IOClient.send` exception independently of the search's logical Future race and always closes its client/server/listener in `finally`.

## Exact supported guarantee / remaining integration work

- Custom abort-aware client tests establish per-request abort **signal wiring and isolation**, not sockets. The passing native localhost witness additionally establishes dispatch to a held local HTTP server and `RequestAbortedException` from the installed native `IOClient.send` after cancellation, independently of the transport's logical Future race. Neither proves that HTTP abort terminates a PostgreSQL statement already executing through PostgREST; **HTTP abort != SQL termination**.
- Unsupported clients can ignore the abort signal. Search cancellation still stops accepting the result and prevents subsequent search auth/retry continuation; actual I/O release is conditional on client support. A shared token/refresh already running may continue for other callers.
- Fake UTF-8 tuple ordering is repaired for valid Unicode fixtures, not a universal pg_trgm/normalization/tenant authorization parity certificate. No deployed function/version, browser/socket platform beyond the local IO witness, SQL cancellation or fixed-dataset backend witness was exercised.
- Session-level duplicate/nonprogress/page-draining/scope handling belongs to Agent01 and callers; transport validation here does not replace those guards.
- **Resolved in parent-review follow-up below:** inherited fake cancellable capability now respects subclasses overriding only legacy `searchPatientsV2`; no custom fixture needs a new override solely because of this capability. No other worker's tests were edited.
- Parent still owns serial cross-agent integration, analyzer and full suite / comparison with Phase3's 13 baseline failures. None was run or certified by this worker.

## Parent-review follow-up: preserve legacy fake overrides

Parent rejected requiring custom fake subclasses to implement the new optional API. Confirmed the defect: inherited `searchPatientsV2Cancellable` directly ran the base scan, bypassing a subclass that overrides only `searchPatientsV2`.

- Added a legacy-only subclass fixture and assertions for exact overridden IDs, cursor/query/limit forwarding, cancellation before the held source finishes, reply/cancel races, containment of override errors and observation of late source errors. No other test file or Supabase source was changed for this follow-up.
- First behavioral RED, `agent02-red-20261205-235025062.log`: **36 passed / 4 failed, exit 1**. Exact overridden IDs were missing and the legacy method was never called. The fifth late-error regression was added while that run was already compiling and is included in the next targeted run.
- Expanded behavioral RED, `agent02-red-20261205-235124840.log`: **36 passed / 5 failed, exit 1**, including the late-error test. These are behavioral failures, not missing interfaces or compile errors.
- Implemented nonrecursive dispatch: legacy `searchPatientsV2` calls `_searchPatientsV2Base`; the cancellable wrapper validates before dispatch, races cancellation against the virtual legacy method, contains synchronous/asynchronous override failures, and retains its post-await cancellation guard. Only the base implementation counts requests, delays and scans rows. A cancelled legacy source Future stays observed and may finish; the wrapper never claims physical abort of arbitrary overridden work.
- No Supabase change in this follow-up. Native HTTP abort, shared-client isolation, auth fences and unsupported-client continuation guards remain unchanged and are exercised again by the same complete owning test file.
- Final follow-up owning GREEN, `agent02-green-20261205-235305099.log`: **41 passed / 0 failed, exit 0**, via the required serial wrapper and owning test file only. The five new regressions all pass; original native IO abort, isolation, timeout, malformed-page and auth/cancellation tests remain green. Follow-up formatting verification reported 0 changed and scoped `git diff --check` reported no whitespace errors.
