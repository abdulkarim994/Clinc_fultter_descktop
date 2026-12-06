# Phase 3 Corrective Parallel Implementation Plan

> **For agentic workers:** Execute five explicitly authorized parallel workstreams; one owner per production file. Parent coordinates integration and verification. Do not spawn further agents.

**Goal:** Resolve R1–R6 and attempt the unchanged Phase 3 acceptance gates without sacrificing financial equivalence, isolation or existing work.

**Architecture:** Keep the existing Flutter/Riverpod/SQLCipher architecture. Separate history-status ownership from aggregate reads, fence asynchronous export, fail closed on stale page/context results, and optimize the existing derived reader before considering UI integration. No persisted financial summaries or server changes.

**Tech Stack:** Existing Flutter/Dart, Riverpod, SQLite/SQLCipher; no new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-05-phase3-patients-visits-design.md`; existing acceptance requirements in `2026-12-05-phase3-patients-visits.md`; R1–R6 in the Slice 8 review and Arabic results.

## Global constraints

- User explicitly requested five agents and immediate execution on 2026-12-06. Parallel ownership replaces the previous sequential-slice execution method, not its correctness gates.
- Baseline: `bd18d37f5a13c789833af4a129d9fcd7bf199b60`; current worktree is already isolated. Preserve the three pre-existing Windows generated-file changes and their recorded hashes.
- No force push, merge, deployment, production SQL, new packages, weakened assertions or acceptance thresholds. Workers do not stage, commit or push.
- First displayed page remains 20 visits; no full-history fallback disguised as paging. Complete local reads remain allowed for explicit actions/print only.
- Aggregate UI wiring remains forbidden until the original strict performance probe demonstrates improvement beyond sample noise at all three scales.
- Write failing tests first, demonstrate the behavioral failure, implement, then record exact focused verification results. No claims of actual-device performance without measurements.

## Review focus

1. Audit/history writes change revision without changing target: preserve capped/offline outcomes and do not load a rejected summary.
2. Owner/database/membership changes while print, more or context work is suspended: do not publish/export stale data, including embedded hosting.
3. Context failure after rows succeed: expose retry; never silently compute labels from the full historical tables.
4. Legacy identity without a safe registered owner scope: use an explicit safe compatibility policy; do not invent registry entries or infer another account.
5. Optimized SQL must retain JSON precedence, typed identifiers, source-order raw `num`, first-debt semantics and malformed storage behavior.

## Five workstreams and interfaces

### A — History/session repair (R1, R2)

**Owner:** Worker 1: `patient_profile_session.dart`, its existing session tests and a new history-session regression test file.

- [x] Reproduce revision-changing history completion losing source outcome.
- [x] Add a history-only mode/session that cannot call the summary/page loaders during recovery. Keep existing explicitly requested snapshot behavior compatible.
- [x] Preserve outcome across same-target revision recovery; reject changed owner/DB/target/dispose completions. Tell Worker 5 the exact screen integration contract.
- [x] Run owned tests and record RED/GREEN in a worker report.

### B — Fresh export fence (R4)

**Owner:** Worker 2: new `patient_profile_export_guard.dart`, new export-fence tests, existing print test only if necessary. No screen edits.

**Interface:** `PatientProfileExportFence` captures originating repositories/scope/target; `permits(...)` checks current repositories, current scope, target, request authorization and live scope validation. Consume `assertPatientProfileReadScope` supplied by C.

- [x] Reproduce suspended export surviving account/DB/membership changes at the owning boundary.
- [x] Implement the guard with fail-closed error handling and no extra full-history reads.
- [x] Supply exact screen integration instructions to Worker 5, including fresh checks after awaits and immediately before export. Test 41-row complete-local print remains intact.
- [x] Record focused results; distinguish guard tests from an actual PDF integration witness.

### C — Context errors, action readers and compatibility policy (R1, R5, R6)

**Owner:** Worker 3: `patient_profile_reads.dart`, `patient_visits_list.dart`, new uniquely named context-session/action tests. Do not edit the repository or screen.

**Interface:** expose `void assertPatientProfileReadScope(Repositories repos, PatientReadScope scope)` for B; provide context retry/error state to E; remove rejected aggregate dependence from explicit treatment detail reads.

- [x] Reproduce hidden context error and stale async publication.
- [x] Add bounded context retry and live scope checks, without legacy full-table label fallback.
- [x] Validate treatment groups from explicit local action tables rather than the rejected aggregate candidate; preserve raw money and stale-group checks.
- [x] Document a safe legacy policy and implement only what existing bounded APIs can safely support. If registry-less/unowned compatibility requires changing the domain contract, report it explicitly rather than loosening scope validation.
- [x] Run focused tests and provide E exact UI wiring instructions.

### D — Derived read performance (R3/performance)

**Owner:** Worker 4: `patient_read_repository.dart`, `patient_read_functions.dart`, `patient_read_fold.dart`, performance diagnostic probes except the unchanged strict gate; new uniquely named optimization regression tests.

- [x] Identify the actual SQL/UDF bottleneck with evidence from the retained benchmark and focused profiling.
- [x] Implement a semantically equivalent optimization; no cached raw history, stored financial summaries or threshold changes.
- [ ] Run equivalence/cost/page/context tests; then run the original strict `phase3_patient_read_probe.dart` unchanged at all three scales, saving the complete log.
- [x] Report exact gate outcome; no UI wiring permission until all gates pass. Preserve public scope validation and DTO contracts; coordinate any interface need with parent.

### E — Screen integration and regression witnesses

**Owner:** Worker 5: `patient_profile_screen.dart`, `patients_tab.dart` only after D passes, existing profile widget tests and new uniquely named actual-screen integration tests. Sole screen writer.

- [x] Add actual-screen tests for history revision/source status, context retry, and suspended print revocation where feasible; demonstrate behavioral RED before repair.
- [x] Integrate A's history-only session, B's export fence and C's context error/retry; eliminate screen callback calls to the rejected aggregate using explicit already-required action tables.
- [x] Do not remove the legacy build/header path or wire aggregate cards until D's full gate is confirmed. If confirmed, complete bounded profile/card integration with owning tests; otherwise retain partial status honestly.
- [x] Preserve financial formulas, audit, embedded desktop, autoPrint, stable keys and action completeness. Coordinate helper contracts through reports, not overlapping file edits.

## Parent integration and final gate

- [x] Read all five reports/diffs and resolve API mismatches without overwriting worker/user work.
- [ ] Run focused Phase 3 tests, named regressions and fatal analyzer on the integrated tree; then one recorded full suite after final fixes.
- [ ] Verify protected hashes and diff hygiene; independently review security/financial boundary changes.
- [ ] Update Arabic results with fresh evidence and remaining blockers. Keep Phase 3 unaccepted unless every original gate is proven; device measurements remain explicitly unavailable if no device is provided.
- [x] Do not automatically push this follow-up work; the previous upload request applied to the preceding checkpoint.

## Handoff status — 2026-12-06

- User subsequently closed the Phase 3 workstream and authorized ten agents to start Phase 4. This is a partial handoff with deferred blockers, NOT technical acceptance or an aggregate-wiring waiver. Phase 4 agents are read-only during the remaining Phase 3 full-suite run.
- Integrated focused verification: **169 passed / 0 skipped / 0 failed**, exit 0; named regressions **245 passed / 1 skipped / 0 failed**, exit 0; fatal global analyzer **No issues found**, exit 0. Final full suite **FAILED: 4776 passed / 73 skipped / 13 failed**, exit 1, 1111.078s. Eight failing files are inventoried in the Arabic report; no claim that focused success establishes global regression safety. Do not substitute historical 4719 results.
- All five workers handed off. R1/R2/R4/R6 changes are integrated, with 14 actual-screen corrective witnesses. Worker counts are overlapping evidence, not unique totals.
- D's equivalence/cost/page/context/optimization tests passed (60), but end-to-end diagnostics remain noncompetitive. The unchanged strict three-scale/10-sample probe was NOT rerun; its new pass remains unproven, so D's combined test/probe checkbox is intentionally open. Aggregate UI wiring remains forbidden (R3).
- Unique registered name-only resolution is tested. Registry-less/unowned compatibility (full R5) still requires an approved bounded authorization contract; no weakening of scope validation.
- Parent reproduced both m103 failures, proved one extra rendered frame restores the full teeth/editor/three-copy witness, then made the test opening helper wait for asynchronous fenced recovery with `pumpAndSettle`. Both existing tests now pass unchanged assertions; associated temporary-DB cleanup failures disappeared.
- Integrated serial verification completed against the source/test freeze. Full-suite failures remain unresolved at user-directed partial closure/Phase4 transition. Script startup originally met PowerShell execution policy before Flutter ran; the retry used `-ExecutionPolicy Bypass` only for that child process, without changing machine/user policy.
- Protected generated Windows SHA256 values match the baseline. No corrective commit, push, merge, deployment, actual-device measurement, or acceptance claim.
