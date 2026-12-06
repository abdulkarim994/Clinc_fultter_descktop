# Phase 4 implementation — Agent08: debt search lifetime and continuation

## Scope and contracts

- Read the Phase4 design, task08/global implementation constraints, and discovery09/03/06 before implementation. Changed only the two owned debt search files, `test/phase4_debt_search_test.dart`, and this report. No nested agents, Git mutations, dependency/Windows/production/financial-formula edits.
- Preserved the distinct debt session, positional transport constructor, debt-ID deduplication, date DESC/ID ASC raw keyset, criteria/status/date behavior, display-only search, and existing phone/dialog opening callbacks.
- Added optional constructor getters `transport`, `scopeKey`, `scopeValid`; `invalidate()`, `dispose()`, `refreshScope()`, and `retry()`. Initially-null transport can recover; transport/context replacement cannot reuse its predecessor's rows or cursor.
- Session invalidates synchronously on input intent, cancels only the active optional `CancellableDebtsCloudSearchTransport` request with Agent01's `PatientSearchCancellation`, and retains generation/disposal/scope fences for legacy/racing transports.
- Failed More retains existing rows and the complete attempted query/cursor. Retry is single-flight and resumes that exact cursor. Cursor comes from consumed raw rows rather than the last unique/visible result. Repeated/nonadvancing/unsorted pages and replies exceeding `query.limit` are explicit errors, not empty success or endless More. Page size is constrained to `1..49`, reserving the lookahead within 50 returned rows.

## Panel integration

- Uses Agent04's public `readPatientSearchScope` / `PatientSearchScopeSnapshot`; no duplicate membership parser. Live subscriptions cover repository/DB/context/account/auth/membership/staff/cloud/config changes; a lease timer also revalidates expiration. Selected clinic remains presentation criteria, not authorization.
- Old rows, debounce, and pending opens are invalidated on text/filter/clinic/context/permit changes and disposal. Transport is resolved from the live sync context, with a stable adapter per source. More and Retry use session APIs rather than resetting page one.
- Supplies Agent10's optional **ref-free** `isCurrent` predicate. It short-circuits liveness/intent before the helper invokes post-await WidgetRef callbacks; the panel then rechecks live provenance and permission before navigation. Exact clicked debt patient ID/name is still required; no patient-history fetch was added. Local and cold same-name cases retain the selected ID.
- Distinguishes available offline/thrown lookup evidence from unavailable/mismatched identity in the toast. The existing engine still masks some cold-search failures into an empty list; the panel does not claim it can recover a typed outcome that boundary does not provide.
- Applies permit filtering only for presentation, never before the session consumes a transport page. Terminal eligible-empty is shown only after a successful, nonloading, error-free search with no remaining raw continuation. A fully excluded nonterminal page keeps More reachable, and later allowed rows are reached using the excluded page's raw cursor.

## Ruling

Display-only remote debt provenance deliberately excludes ordinary local registry **revision** changes while retaining DB/repository/context/account/auth/transport identity, effective permits/staff values, selected clinic, validity, and lease expiry. This prevents the panel's own legitimate registry hydration from invalidating its pending open. Authorization/identity changes still retire the intent. These pages are not a local financial projection or a cross-page snapshot under concurrent edits.

## Verification actually run

All Flutter commands used only the serial runner and this owned test file:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent08-red -Tests test/phase4_debt_search_test.dart
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent08-green -Tests test/phase4_debt_search_test.dart
```

- Initial RED: an initial test-only `Json` alias compile error was corrected; the behavioral RED then had **13 failures**, including stale debounce publication, retained clinic/context rows, missing retry/lifecycle APIs, repeated-page nonprogress, and disposed-ref exceptions. Log: `.superpowers/phase4-verification/agent08-red-20261205-233916111.log`.
- Intermediate GREEN attempts exposed two owned compile mistakes (capability cast and nullable cascade), missing test fixture cloud configuration, and real-zone fake completion timing. Those were corrected without weakening assertions. One intervening run was blocked by a concurrently authored shared patient-session capability cast, subsequently fixed by its owner.
- Parent follow-up RED: **24 passed / 3 failed**, independently demonstrating the missing maximum page-size guard, oversized-reply guard, and permit-filtered terminal-empty UI. Log: `.superpowers/phase4-verification/agent08-red-20261206-000102882.log`.
- Final GREEN: **27 passed, 0 failed, exit 0**. Log: `.superpowers/phase4-verification/agent08-green-20261206-000154201.log`.
- `dart format` ran only on the three owned Dart files. `git diff --check -- lib/features/finance/debts_cloud_search.dart lib/features/finance/debts_cloud_search_panel.dart test/phase4_debt_search_test.dart` exited 0 with no output. Final self-review was source-based; no nested reviewer was spawned.

The 27 tests cover healthy 20→40→45 ordered IDs, failed-More exact-cursor retry and single-flight, repeated/duplicate-only advancing pages, oversized replies, input debounce fencing, stale error/spinner isolation, first/More scope switches and disposal, retained-result scope loss, initially-null transport recovery, transport replacement, mounted clinic/context/staff changes, supported request cancellation on unmount, actual panel continuation Retry, terminal excluded-page empty, excluded-page→allowed-page continuation, exact same-name local/cold opens, and stale/unmounted cold-open rejection.

## Integration gaps / compatibility notes

- Per the parent's explicit follow-up, `pageSize: 50` now throws. Two existing cases in `test/p4_debts_cloud_search_test.dart` construct that size for status/date fixtures (inspected around lines166/248); they were **not edited or run** because this worker may run only its owned test. Parent must reconcile those fixtures with the approved49+1 bound, without reducing their result assertions.
- No global analyzer, legacy/full suite, production SQL/backend, physical-device, desktop-host, or real-socket tests were run by this worker. Parent owns final integration verification.
- The existing name-based cold registry lookup can still omit a clicked ID beyond its server-side name cap; this implementation remains exact-ID/name **fail-closed**, not an exact-ID hydration transport or a history fallback. Unknown engine-masked network failures cannot be distinguished precisely from missing identity here.
- Cancellation tests prove request-token ownership and generation fencing, not SQL termination or platform socket-abort behavior. Debt transport response/file-code projection and backend migration evidence belong to Agent09.
