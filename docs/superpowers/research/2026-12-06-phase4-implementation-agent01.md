# Phase4 implementation Agent01 — session / transport DTO

Authority: phase4-search-design.md and task01 of phase4-search-implementation.md.
Only owned session, transport DTO, owning test and this report are writable.
No nested agents, commits, deployment, dependencies, full-suite/analyzer or Windows changes.

## Contracts and rulings

- Exact planned names/signatures retained: PatientSearchCancellation,
  CancellablePatientSearchTransport.searchPatientsV2Cancellable,
  LocalPatientSearchPage, localPageSearch, scopeKey, scopeValid, refreshScope.
- The binding spec/plan replaces a new design interview. Existing shared dirty
  worktree is required; no separate ledger/worktree/script artifacts are created.
- Parent owns integration review/global verification. No worker completion claim.
- Cursor sort keys remain opaque; no normalization or UTF-16-equals-SQL claim.

## Evidence

- Owning tests written before product changes. Initial behavioral RED requested
  with `powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent01-red -Tests test/phase4_search_session_test.dart`.
- Initial behavioral RED completed: exit1, **0 passed /5 failed**, all intended
  behavior assertions (combined order/budget, current-page retry, repeated raw
  page, constructor limit, token-before-cancel); no compile dependency failure.
  Log: `.superpowers/phase4-verification/agent01-red-20261205-233626399.log`.
- First GREEN: exit0, **19 passed**, log
  `.superpowers/phase4-verification/agent01-green-20261205-234131722.log`.
  Further regressions were subsequently added; this is not the final snapshot.
- Parent ruling incorporated: optional synchronous `onDispose` runs once after
  invalidation/cancel; getter-driven scope loss defers notification; local
  callback failures remain visible errors; cursor validity uses equality rather
  than approximate Unicode ordering. Presentation comparisons are not SQL proof.
- Stable scope value combines caller `scopeKey` with clinic presentation filter;
  validity is independently compared, including unchanged query text.
- Final commands/results and limitations are recorded below as runs finish.

## Follow-up RED/GREEN

- First disposal witness emitted a caught Flutter foundation assertion while the
  test runner still exited0 (24 tests). This was **not** accepted as clean RED:
  the test now captures FlutterError details and asserts none were reported.
- Genuine follow-up RED: exit1,22 passed /2 failed (listener disposal and skewed
  speculative-prefetch/buffer regression),
  `.superpowers/phase4-verification/agent01-red-20261205-234354305.log`.
- Follow-up GREEN: exit0,24 passed,
  `.superpowers/phase4-verification/agent01-green-20261205-234506274.log`.
- The two-stream independent numeric ordered universes contain45 local IDs and
  45 remote IDs plus a canonical overlap, assert20/40/60 exact IDs, and include
  both fully skewed and interleaved keys. Source-frontier scheduling precedes
  speculative promotion; source queues have a one-page invariant assertion.
- Synchronous notifier disposal defers only ChangeNotifier's listener-array
  teardown until dispatch unwinds; invalidation/cancel/onDispose happen at once.
- Final edge-case RED: exit1,24 passed /2 failed, six-page excluded cursor cycle
  and delimiter-colliding exact IDs,
  `.superpowers/phase4-verification/agent01-red-20261205-234842197.log`.
  Fixes use constant-space checkpoint cycle detection and a typed `(id, clinic)`
  record key (no delimiter encoding collision).
- A subsequent GREEN attempt failed compilation after an attempted removal of
  the explicit optional-capability cast. Dart requires that cast between these
  unrelated interfaces; it is restored. This is **not behavioral RED** and not
  an external dependency failure. Log:
  `.superpowers/phase4-verification/agent01-green-20261205-235019125.log`.
- Projection behavioral RED: exit1, **26 passed /3 failed**, all intended
  assertions (post-raw sparse eligibility, retry-current-page after projection
  exception, rejection of synthesized identity/reconstructed rank),
  `.superpowers/phase4-verification/agent01-red-20261205-235340883.log`.
  The same run confirms the preceding cycle/record-key fixes behaviorally.
- Projection GREEN: exit0, **29 passed**, log
  `.superpowers/phase4-verification/agent01-green-20261205-235802033.log`.
  Parent subsequently requested an atomic oversized-page guard with local and
  remote continuation retry regressions; those tests are added before the guard.
- Oversized-page behavioral RED: exit1, **29 passed /2 failed**, both local and
  legacy-interface remote seams accepted22 rows for requested21 before the fix,
  `.superpowers/phase4-verification/agent01-red-20261205-235935071.log`.
  The guard now rejects before progress/heads/cycle checkpoints are mutated.
- Oversized-page GREEN: exit0, **31 passed**,
  `.superpowers/phase4-verification/agent01-green-20261206-000119382.log`.
- Final author review identified a same-action scope-boundary risk: public
  More/query change could perform an initial scope restart read and then start
  another initial drain (or leave a queued initial drive). Two owning sparse
  scope-change tests were added before adjusting that scheduling/accounting.
- Scope-boundary behavioral RED: exit1, **31 passed /2 failed**; More performed6
  reads and changed text5 reads in one sparse action before the fix,
  `.superpowers/phase4-verification/agent01-red-20261206-000255731.log`.
  Changed text now begins directly in the live scope; More/retry on scope change
  starts the new initial budget and counts its synchronous local page. A queued
  scope restart does not drive again after another entry point finished it.

## API handoff / limits to retain during integration

- `PatientSearchCancellation`: synchronous idempotent cancel, immediate flag,
  normally completing `Future<void> whenCancelled`.
- Optional `CancellablePatientSearchTransport.searchPatientsV2Cancellable` keeps
  the original query/after/limit arguments plus required cancellation. Existing
  `UnifiedPatientSearchTransport` and `onCancelInFlight` remain compatible.
- `LocalPatientSearchPage(String query, PatientSearchCursor? after, int limit)`
  is synchronous and returns `PatientSearchResult`; production callers should
  provide this thin source rather than completeness claims for legacy hints.
- Optional constructor `scopeKey`, `scopeValid`, `onDispose`; `refreshScope()`
  only restarts on changed value/validity. Presentation clinic is included in the
  scope snapshot; clinic filtering never substitutes for authorization.
- Parent-requested projection seam is now declared as optional constructor
  `PatientSearchRow? Function(PatientSearchRow)? remoteRowProjection`. Null
  excludes a consumed remote row; a returned row can supply its permitted
  presentation clinic. Raw cursor/lookahead/replay checks use untouched rows.
  Projection failure is an honest page error and retry uses the same attempted
  raw boundary, preserving prior hits. Agent04 wires this in its own factory;
  no factory file is edited by Agent01.
  Projections may change presentation clinic only; changing exact ID, raw
  name/file code or bucket/opaque key fails the page. This preserves the sorted
  stream frontier and prevents a callback from synthesizing a patient identity.
- Canonical replacement uses exact ID **and presentation clinic**, preserving
  clinic contexts. Different IDs never merge by name/phone/file code.
- Failed-page retry retains current visible budget, raw cursor and previous
  hits. Offline remote failure does not block a healthy local continuation.
- At most four raw pages per explicit action, including initial local read.
  Sparse/unknown frontiers yield a reachable continuation, not final no-results.
- No database writes/history reads or additional unbounded hidden hit cache.
  Legacy callback output itself is caller-owned and may still be capped hints;
  the session only retains bounded slices and does not turn it into exhaustive
  local search. Retained visible rows grow only with explicit More.
- Cancellation does not promise SQL termination or prompt settlement of a
  legacy transport Future that ignores cancellation. Generation/scope checks
  still reject its eventual success/error. Actual HTTP abort/auth retries are
  Agent02's ownership; actual repository/screen wiring belongs to other workers.
- This worker does not run global analysis/full suite, real PostgreSQL or device
  tests. Parent integration must verify those independently; no Phase3 waiver.

## Final verification / self-review

- Only the four owned files were written (plus approved runner-managed logs).
- `git diff --check -- lib/data/search/patient_search_session.dart lib/data/sync/transport.dart`
  exits0; only the repository's Windows line-ending warning is emitted.
- Owned Dart files formatted. Incidental formatter-only finance DTO changes in
  transport.dart were removed; finance DTO behavior/content is unchanged.
- Author self-review covers generation-before-cancel/reentrant callbacks,
  bounded queues/drain/frontiers, exact record identity keys, honest local and
  projection failure, and getter-side scope invalidation. Parent retains fresh
  integration review; no independent reviewer/nested agent was spawned.
- Raw endpoint equality/replay/cycle checks do not certify arbitrary malformed
  descending server pages or PostgreSQL collation. No local key normalization
  or approximate ordering is used as cursor validity proof. The static ordered
  source contract is still required; no concurrent-edit snapshot guarantee.
- Parent review requested rejecting a raw result larger than `pageSize + 1`
  atomically, including optional/legacy custom transports and local page seams.
  This intentionally treats the old p1 `_DupBoundary` fixture's22-row reply to
  limit21 as invalid. Parent owns any compatibility-fixture adaptation; no old
  tests are edited here. Duplicate boundaries within the requested limit remain
  tolerated while progress uses the last consumed raw tuple.
- Frontier mutation candidate (not executed by this worker): replace the final
  `_needsPage` frontier comparison with false, or restore promote-before-fetch.
  The owning `two-stream ordered oracle 20/40/60 skew=false/true` exact-ID tests
  and skewed one-remote-page assertion must reject those mutations. Genuine
  pre-fix RED for the speculative-promotion regression is recorded above.
- **Final targeted GREEN: exit0,33 passed /0 failed /0 skipped**,
  `.superpowers/phase4-verification/agent01-green-20261206-000345772.log`.
  Command: `powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent01-green -Tests test/phase4_search_session_test.dart`.
- Product/test files are frozen for parent integration review at this handoff.
  No global analyzer/full-suite or Phase4 completion claim is made.
