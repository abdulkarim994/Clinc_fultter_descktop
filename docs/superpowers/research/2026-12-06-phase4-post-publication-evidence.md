# Phase4 post-publication stabilization evidence

Previous checkpoint: `5fd74e27c40ab33f687eee344ab4cecff4ee5529` (source checkpoint `796c7e2`). Source corrections below were subsequently published as `d3dcc75ee128eebe613efc817c7fc864442aca04` under explicit owner authorization. The second integrated run is now GREEN; earlier local/pending entries retain their historical boundaries. SQL/device/prior-phase gates remain open: no release, new production migration, main merge or final acceptance claim.

## Behavioral replacements for two obsolete guards

Only the removed full-map spelling check in `test/finance/m299_clinic_cards_scoped_test.dart` and removed empty-map initializer spelling check in `test/m470_clinic_cards_scoped_test.dart` are replaced. Financial calculations/reference assertions and other source guards are unchanged. Their shared real-screen fixture is `test/patient_search_guard_controls.dart`.

- Real SQLite registry with62 canonical rows; cold `Search 061` resolves `guard-061` first before broad enumeration.
- Broad search yields exact ordered20/40/60/62 IDs, three reachable continuation actions and truthful final exhaustion.
- Post-pagination query replacement still reaches the exact tail; bounded test scrolling reacquires the virtualized header rather than changing the product.
- Empty query shows actual configured clinic/search UI without constructing `patientMapProvider`; an explicit same-container positive read proves the spy is wired.
- Independent original05 review required the cold-tail assertion; parent added it. Canonical coverage does **not** certify unresolved-history completeness, all-history cost, SQL scan boundedness or Phase4 acceptance.

### Actual mutation sensitivity, harness only

The parent temporarily injected a delegating real-SQLite test proxy and a mounting Consumer, never changed product source or expected assertions. A copy of the temporary scaffold is retained only in local verification artifacts. All injection code was then removed from the test helper.

| Controlled fault | Actual failed assertion | Result / local log under `.superpowers/phase4-verification/` |
| --- | --- | --- |
| Hide `guard-061` from thin canonical projections | Cold-tail first ID expected `guard-061`, actual `guard-060` |7 pass /1 fail, exit1; `wave3-guard-mutation-tail-recheck-20261206-015718771.log` |
| Lose the21st lookahead row for broad query | Required `server-search-more` absent |7 pass /1 fail, exit1; `wave3-guard-mutation-lookahead-20261206-015812398.log` |
| Watch aggregate provider during mount | Aggregate map builds expected0, actual1 |13 pass /1 fail, exit1; `wave3-guard-mutation-eager-20261206-015840088.log` |
| Remove every injection and rerun both legacy files | Every original/new assertion passes |22 pass /0 fail, exit0; `wave3-guard-mutation-restored-green-20261206-020117355.log` |

The first mutation attempt had a parent scaffold compile error (`Row` import collision), not behavioral RED. The corrected tail run above is the actual behavioral evidence. Earlier helper import and offscreen-header failures likewise remain test-scaffold errors, not product result-loss evidence.

## Real registryless compatibility defect

Original06's source diagnosis establishes that ordinary search discovers only canonical registry rows; qualifying historical activity without a registry row has no separate discovery path. The unchanged `m3`/`m41` failures are real compatibility blockers, not obsolete fixtures. Automatic registry creation, synthetic PIDs and name-based editable-profile opening are rejected.

Parent authorized the same original06 to implement an explicitly local thin historical lane and exact-source-bound read-only destination, with new disjoint files recorded in the stabilization plan. Implementation is complete locally: `wave3-agent06-green-final-20261206-021232829.log` records33 new legacy regressions+16 unchanged phone tests+unchanged m3/m41=**55 passed/0 failed**. Behavioral RED preceded implementation; retained continuation callbacks also failed before lifecycle corrections. Parent matched all eight reported file hashes; patients_tab has16 additions/no deletions and both original NUL bytes. Canonical identity/session/opening and financial behavior stay unchanged. Independent original05 route review and final parent SQL/test review remain pending. Any intervening DB write invalidates a historical selection; open content polls external/direct changes every second, not synchronously. No fixture/assertion waiver or integrated acceptance follows.

## Historical failure comparison and focused diagnostic

Original10 compared all13 matched historical case signatures. One m390 literal guard has the same established direct spelling cause. Twelve widget causes remain unresolved from old logs, despite matching immediate assertion/stack blocks. The captured16-file Phase3 subset matches; whole-runtime source equivalence is not claimed.

Parent added temporary synthetic-fixture diagnostics only to `test/m101_profile_teeth_repro_test.dart`, then removed them. The original test's logical content is restored; no original assertions/data changed.

- `wave3-profile-diag-m101-20261206-015915917.log`: correct patient presentation opens, `pp-visits-page-error` exists, visible count1 but loaded0. This is not explained solely by a lazy row outside the viewport.
- `wave3-profile-diag-m101-error-20261206-020055977.log`: `PatientVisitsList` reports `pageError=Bad state: Patient scope changed during read`, `contextError=null`, `unavailable=false`, loaded0/count1; both original m101 cases still fail.
- Original10 resumed read-only scope/revision diagnosis. No shared profile/repository fix is authorized on this evidence alone, and no freshness/owner/member fence may be removed.

### m101 decisive live/rendered boundary evidence

`wave3-m101-live-rendered-v2-20261206-021906052.log` records both unchanged synthetic cases with a temporary delegating session factory. At frame0 the live session has exact `('r','r1')`, one context, fresh DB/owner/revision and no error; rendered list arguments still contain the prior scope rejection and zero rows. At frame1 the rendered list has the exact visit/context, count1 and no error, stable through frame6. Every original tooth assertion passes (2/0). The first diagnostic attempt read a frame timestamp during idle and failed in the scaffold; it is not a product failure.

Observed total_changes transitions are16→17→18 and14→15→16, data_version2 with unchanged DB/owner. Writer attribution was not captured: audit is a candidate, not a proved causal writer. Existing production recovery works in these two fixtures, so no canonical production change is justified by them.

All temporary factory overrides, subclasses, buffers, imports and prints were removed. Only a test helper import and two exact-rendered-readiness calls remain in m101; original seed/assertions remain. Helper fails closed on incorrect keys/context/count, errors, unavailable/loading or absent rendered list and advances at most six frames. The first helper-control run was3/7 because its negative-test harness started a guarded pump before expectLater; corrected only the harness to await and capture TestFailure before synchronous assertions, allowing unrelated exceptions to escape. `wave3-m101-readiness-harness-corrected-20261206-022325970.log`: **10 passed/0 failed**, including both real m101 cases and all eight helper controls. This does not authorize blanket historical-test adaptation.

### m390 real exact-ID header control

Parent replaced only the obsolete `patientRowFor(repos, name: name` source-call expectation with a mounted actual search/opener/profile witness. Two canonical rows share the same name/clinic but have distinct file codes. Clicking each exact result must show its own code, never the other's. Deleting the exact selected registry row, then changing its name while an old result remains visible, must each reject the stale result rather than borrow the namesake. All unrelated m390 assertions remain unchanged.

`wave3-m390-exact-header-control-20261206-020514356.log`: **30 passed /0 failed, exit0**. Independent original05 review approved the behavioral design with precise limits: stale deleted/renamed cases prove pre-navigation rejection, not profile-internal post-open loss handling. Parent also added exact mounted `PatientProfileScreen.patientId`, no-profile-after-rejection and non-null stale-tile onTap assertions.

Header-specific fault experiment, test scaffold only: a delegating DB proxy stayed unarmed through the actual opener, then a NavigatorObserver armed it after route push. It changed only returned selected-registry file-code metadata to the namesake's code, preserving exact ID/name/clinic and underlying storage. The actual profile opened with the selected ID; its header read displayed `902BB` instead of expected `701AA`. `wave3-m390-header-mutation-20261206-020852458.log` records **29 passed /1 failed, exit1**, with repeated post-push exact-row-read activation evidence and the intended own-code header assertion failure. Product source and expected assertions were not mutated.

The temporary proxy/observer/global flag/debug prints/import were saved only in local evidence and completely removed from the helper. Normal helper formatted; combined restored-GREEN run of all three adapted files completed **52 passed /0 failed, exit0**, `wave3-all-guard-controls-restored-20261206-021041894.log`. Explicit source-text check found no temporary mutation hooks; all three pre-existing generated Windows file hashes still match the frozen captured bytes. This focused control does not certify visit loading, general profile acceptance or the other12 historical failures.

## R1 intent correction and permanent readiness verification

Original05's independent historical route review returned **request changes** for R1: rendered query strings are not live originating intent before the next caller frame, and A→B→A can revive old callbacks. Parent routed the supported finding to original06 only, approved its proposal after the diagnostic run barrier, and required behavioral RED before product edits. The prior55/0 is a pre-R1 focused baseline, not approval. Parent repository/test review found no additional SQL blocker, with explicit scan-cost and coverage limits in `wave3-parent-legacy-sql-review.md`.

Original06's R1 follow-up is now frozen: caller-owned monotonic text-intent generations, immutable per-render captures and pre-work tap/More rejection. The route's current-intent predicate remains ref-free; repository/destination/shared canonical sources were unchanged by R1. `wave3-agent06-r1-red-20261206-023018667.log`: **39 passed/19 failed**, genuine behavioral RED without scaffold/compile error, before production edits. `wave3-agent06-r1-green-initial-20261206-023139872.log`: **80 passed/0 failed** (58 legacy+16 unchanged phone+5 unchanged m3+1 unchanged m41). The original33 owning cases remain and25 were added. New controls cover both callers' pre-frame/post-replacement retained tap+More, A→B→A, zero immediate SQL/navigation, fresh positives, opened-route retirement, programmatic/external changes, own echo, filter/clinic/disposal boundaries, positive prosthetic projection, sticky staff restoration, exact ordered20/40/45 IDs and a cold phone tail. Parent independently matched all five frozen hashes and confirmed patients_tab69 insertions/0 deletions/two original NUL bytes. Independent original05 R1 re-review is pending. Intent expires synchronously, but destination rendering retires on the existing build/watch/lease/poll schedule; no synchronous external-DB observation or SQL scan-cost claim.

Fresh unchanged six-file historical reproduction: `wave3-historical-six-unchanged-red-20261206-022357805.log`, **62 passed/10 failed**, same ten remaining visit-dependent cases. Parent is tracing each fixture's rendered transition through six bounded frames without changing original data/assertions; results and any justified adaptation remain pending. Secondary Windows cleanup errors and existing drag hit-test warnings are retained, not suppressed.

That diagnostic is now complete: `wave3-six-render-transition-diagnostic-20261206-022611040.log`, **72 passed/0 failed** with every original assertion/data retained. All ten cases separately show frame0 stale scope rejection/zero rows, frame1 exact rendered keys+contexts/no error, stable through6:

| Fixture | Recovered exact rendered keys | Full count |
| --- | --- | --- |
| m10 frozen prosthetic edit | `('p','p1')` |1 |
| m104 Palmer and FDI | `('r','r1')` in each case |1 |
| m11 edit and linked-debt guard | `('r','r1')` in each case |1 |
| m28 three geometry cases | `('r','r2')`, `('r','p1')` |2 |
| m4 newly saved record | `('r', actual persisted generated ID)` |1 |
| m4c linked tooth-save | `('r','r1')` |1 |

Removed temporary diagnostic helper and every call/import/print, retaining scaffold copies/hashes only as local evidence. Added bounded exact-rendered helper calls only at these demonstrated boundaries. m4 captures the saved storage ID from its actual mounted repository immediately after save; it does not read an eventual rendered key to manufacture the expectation. Every pre-existing assertion/seed remains; no production profile/session/repository correction or causal-writer claim. Permanent adaptations await their own fresh run and independent original05 review. Original06 is now released for R1 TDD in its exclusive files; parent will not launch Flutter until its handoff/freeze.

Original05 independent readiness review completed: no helper blocker, but required m11 readiness to precede the unchanged absent-modified-badge assertion, so it cannot pass merely because no rows are rendered. Parent verified and applied that ordering correction. Exact key/context/count and six-frame fail-closed semantics remain; permanent six-file GREEN is still pending. Review: `wave3-agent05-readiness-review.md` in the original-worker ledger.

The final permanent run is complete: `wave3-permanent-profile-readiness-20261206-023516734.log`, **82 passed/0 failed, exit0** across the helper controls, m101 and the six adapted files, including the corrected m11 loaded-card absence assertion. Two pre-existing m4c drag hit-test warnings remain visible; no exception, `[E]` or cleanup error was found in that log. This is the permanent helper's first-ready-frame behavior, not merely the earlier six-frame diagnostic soak. It is not an ordering oracle or general authorization/performance acceptance.

## Remaining gates

Original05's frozen R1 re-review is complete: **R1 resolved, no further source correction requested and no new supported blocker**. Report `wave3-agent05-legacy-r1-rereview.md` matches the frozen hashes, verifies immutable capture/pre-work gates/monotonic ABA handling/ref-free predicate and confirms m11 readiness placement. It records observation latency, query-trace seam limits, absence of an explicit extra own-echo poll and untested scope/timer permutations; these remain limits, not new supported defects. The reviewer did not run Flutter or grant integrated acceptance; its runtime-pending wording reflects that review boundary, while the parent permanent82/0 is recorded above.

Parent launched `.superpowers/phase4-integrated-verify.ps1` with its default full suite, **without `-SkipFullSuite`**, after the final review and source freeze, shell `sh_24937cd89001axpVkoeO9Pxeyg`. Prior manifests/freeze/comparators were preserved as timestamped `pre-wave3-integrated-*` copies. The verifier includes all adapted guards, unchanged m3/m41, all historical failing files and helper controls, fatal analyzer and full suite, with source-drift checks after each serial job. No source/test edits during the run; completion and actual full-suite comparison are pending. Latest completed published full-suite result remains5016 passed /73 skipped /17 failed, exit1; focused82/0 and80/0 are not replacements for it. Authentic SQL schema-only witness prerequisites, physical-device/profile-release performance and unresolved Phase3 gates remain open.

### First post-publication frozen integration — completed, not accepted

The above run completed all five jobs, with **zero source drift in every job**:

| Job | Result | Local log under `.superpowers/phase4-verification/` |
| --- | --- | --- |
| Phase4 |301 passed/0 failed, exit0 | `integrated-phase4-20261206-023847.log` |
| Phase3 |169 passed/0 failed, exit0 | `integrated-phase3-20261206-023922.log` |
| Search regressions |457 passed/1 failed, exit1 | `integrated-search-regressions-20261206-024106.log` |
| Strict analyzer |1 curly-braces info, exit1 | `integrated-analyze-20261206-024339.log` |
| Full suite |5098 passed/73 skipped/1 failed, exit1 | `integrated-full-suite-20261206-024447.log` |

Parent ran the baseline comparator against the actual completed manifest. All13 historical cases are absent from this run's failing cases; the sole failure is new `m263_clinic_rows_memo_test.dart:310`, the global phone-source ban on `query: searchCtl.text`. It matches exactly two separate historical-section arguments, not the delayed local financial filter; financial scoped-provider and filter calls still use `_query`. Existing memoization, field-by-field financial parity and runtime debounce controls passed. This is not a waiver: unchanged isolated m263 reproduction is **14/1**, `wave3-m263-unchanged-red-20261206-030511000.log`. Parent is replacing only that overbroad phone guard with a scoped actual-filter check and stronger mounted pending-query/clear/unrelated-rebuild deadline controls; independent original05 review and focused result pending. Desktop guard and all unrelated assertions remain.

Original06 corrected only the missing braces around the existing selected-card table/revision rejection, preserving condition/SQL/semantics. New repository SHA256 `E0EBE9EDE73CCBA8D78431D22BA082D0E7340974E59071CC1C1273566F710EF3`; all caller/R1 hashes remain unchanged. It did not run analyzer; parent must verify. Before further edits, the completed first-run freeze/manifest/comparators were preserved as `wave3-first-integrated-<timestamp>-*`, with a compact summary in `wave3-first-integrated-summary.json`. The first frozen run remains failed; focused post-correction success, if obtained, cannot retroactively certify it. Authentic SQL/performance/Phase3 acceptance gates remain open.

Original05 reviewed the actual m263 correction and supports the narrowed guard, with one test-scaffold finding: the local-only label requires nonempty text, so asserting it before typing is invalid. The first focused attempt `wave3-m263-scoped-guard-green-20261206-030634152.log` therefore completed **74/1**, with the single new-case label assertion failing before timing checks; this is not a new product failure. Parent verified the label's actual condition and moved that same expectation after query entry+100ms pumping, retaining every pending-query/clear100/279/280ms assertion. Original15 cases/fixtures and58 legacy cases remain. The pure in-memory raw-filter/missing/duplicate source controls establish structural guard sensitivity only, not a runtime product-mutation RED. Report: `wave3-agent05-m263-review.md`.

### Corrected focused verification and second integrated launch

The corrected focused run completed **75 passed/0 failed, exit0**:17 m263 cases plus58 legacy cases, `wave3-m263-scaffold-corrected-20261206-030808887.log`. No `[E]`, framework exception or cleanup error was found in that log. This includes real mounted rich-mode pending query and clear controls with an unrelated provider-revision rebuild at100ms, unchanged rows at279ms, and the expected filter/restoration at280ms. It does not establish runtime product-mutation sensitivity, all provider sinks, every rich-mode permutation or desktop equivalence. The review's draft hash is historical; the corrected final m263 SHA256 is `507D49AFD681EAAEE46FEDD4AE339195303C5CB2E7156B9117C904AF5479BE5B`.

Parent then launched the **second default integrated verifier without `-SkipFullSuite`**, shell `sh_249537a6a0013Jn3zmLSPZG6Gd`. Prelaunch checks preserved the frozen R1 sources, corrected repository, all three pre-existing generated Windows files and immutable0136; m263 whitespace check passed and its final hash was captured in `wave3-m263-final-freeze.json`. First-run manifests/freeze/comparators were preserved again as `pre-wave3-second-integrated-<timestamp>-*`. All owners remain frozen: no product/test changes, polling or duplicate Flutter/analyzer jobs while the verifier runs. Completion and comparison against the actual second completed full-suite manifest are pending. No new commit/push, production action, release or Phase4 acceptance follows from75/0.

### Second integrated verification — completed GREEN, limited acceptance boundary

The second verifier completed at2026-12-06T03:36:44.7730399Z, exit0. Parent inspected the actual completed five-job manifest and executed the baseline comparator against it:

| Job | Result | Log under `.superpowers/phase4-verification/` |
| --- | --- | --- |
| Phase4 |301 passed/0 failed, exit0 | `integrated-phase4-20261206-030859.log` |
| Phase3 |169 passed/0 failed, exit0 | `integrated-phase3-20261206-030938.log` |
| Search regressions |460 passed/0 failed, exit0 | `integrated-search-regressions-20261206-031121.log` |
| Strict analyzer |No issues, exit0 | `integrated-analyze-20261206-031356.log` |
| Full suite |5101 passed/73 skipped/0 failed, exit0 | `integrated-full-suite-20261206-031435.log` |

Every job reports zero source drift. The actual completed-manifest comparison finds zero current failures and all13 historical cases not failing this run; raw-name/encoding classification alone is not a root-cause proof. Prior case-by-case diagnosis and reviewed test changes remain the causal evidence. Preserved the second freeze/manifest/comparators as `wave3-second-integrated-<timestamp>-*`; the failed first run remains separately preserved. This closes the recorded test/analyzer failures for this frozen snapshot, not authentic SQL witness/device/performance or unresolved Phase3 acceptance gates. Skips were not converted into successful execution.

### Owner-authorized publication / Phase5 transition

Owner requested Phase4 publication followed by Phase5 with ten workers. Parent staged only19 reviewed product/test paths and non-force pushed source commit **`d3dcc75ee128eebe613efc817c7fc864442aca04`**. Independent `ls-remote` matched at **`2026-12-06T03:36:09.0279461Z`**. Source secret-pattern and staged whitespace checks found no blocker; all **1091** frozen hashes still matched after commit/push. Generated Windows edits, raw verification/runtime/credential files and the0136 application script remain excluded. The full run completed afterward without drift. This is an owner-authorized WIP checkpoint, not final acceptance or an application release. Phase5 means **server profit summaries** under the repair roadmap, not older scale-plan numbering; no financial formula change, production-calculation enablement, production migration or waiver of previous gates follows.
