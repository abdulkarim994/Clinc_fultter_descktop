# Phase 2 Startup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Correct safe recovery and remove evidenced startup/save delays without weakening security, financial integrity or local durability.

**Architecture:** Keep the existing Flutter gate, Riverpod providers and SQLite sync engine. Retire obsolete sync contexts before recovery, persist explicit hot-replay intent, share startup work, and preserve completeness boundaries. Use deterministic delayed transports and real-SQLite failure injection before source changes.

**Tech Stack:** Flutter 3.44.8, Dart 3.12.2, Riverpod, SQLite/SQLCipher, existing Supabase transport; no new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-05-phase2-startup-design.md`

## Global Constraints

- Preserve authentication, minimum version, license, cold-start lock, tenant/clinic membership, account switching and stale-account fences.
- Preserve phase1: no cursor/resume/coverage advance after incomplete merge; no change to historical rounding, frozen shares or financial calculations.
- Preserve pending local rows/tombstones/uploads/shadows/quarantine, HLC/device/security metadata, coverage/floor/eviction evidence and filecode.server_floor.v1.
- No new dependencies, historical migration changes, production SQL, merge, push or deployment. Keep synchronous=FULL.
- Existing Windows generated-file modifications are protected: never overwrite, stage or commit them.
- Serialize Flutter commands on Windows; fresh implementer then independent reviewer per task. No concurrent implementation in this shared worktree. Arabic comments, English identifiers, existing error reporting; no print/debugPrint.
- Every behavioral change starts with a reproduced RED test, then GREEN. Never skip existing failures or lower thresholds. Baseline is 4498 pass / 73 existing skips / 1 historical CRLF guard failure, not all green.
- Synthetic results are not production/device speed evidence. No new numeric speed promise without an observed baseline.

## Review Focus

- Late timed-out pull or bootstrap after repair must not restore old positions or write into a new account (Task 1).
- Offline restart and rejected merges must retain durable recovery intent without claiming archive completeness (Task 1).
- Settings-first paging must retain the first high_water and delay completion metadata until background success (Task 2).
- Enforced cached startup must retain lock and late security revocation; unknown accounts must never enter setup (Task 3).
- Double submit, cancellation and post-commit follow-up failure must not duplicate a visit or falsely report an uncommitted/committed outcome (Task 4).

## File boundaries and order

Task 1 owns recovery storage, context retirement, pull/bootstrap recovery integration and only the gate's repair method. Task 2 follows and owns bootstrap phase ordering. Task 3 follows and owns gate startup/welcome; it must retain Task 1's repair behavior. Task 4 owns record save/UI only. Task 5 verifies the integrated result. No worker edits another task's files concurrently.

### Task 1: Safe read-position recovery, end to end

**Files:** create `lib/data/sync/recovery_reset.dart`, `test/phase2_recovery_reset_test.dart`, `test/phase2_recovery_integration_test.dart`; modify `lib/data/sync/context.dart`, `pull.dart`, `window_bootstrap.dart`, and `lib/features/auth/post_login_gate.dart` (`_repairAndRefetch` only); `lib/app/providers.dart` only if necessary for controlled context replacement.

**Interfaces:** produce synchronous `void resetSyncReadPositions(LocalDb db)`, `bool isHotReplayPending(LocalDb db)` and `void SyncContext.invalidate()` (permanent for that instance). Durable key `sync.recovery.hot_replay.v1` in sync_meta, value `1`. Existing account epoch remains independent and authoritative.

- [ ] Write real-SQLite RED tests: seed cursor/resume in sync_meta, preserve snapshots of all listed protected state; reset removes both actual positions and sets replay intent atomically. A trigger rejecting deletion must rollback all three effects and propagate an error. The next pull requests lower=0, no page key or pinned upper bound.
- [ ] Write delayed-response RED tests: invalidate old context before stopping its engine; release a pull/bootstrap response after reset and verify zero old-response writes. Include a simulated timeout, a queued forced cycle, account switch during stop, and reset failure. Explicitly enable fastFirstSync; prove replay bypasses window bootstrap and does not clear intent on failure, offline, budget yield or rejected merge.
- [ ] Run `flutter test test/phase2_recovery_reset_test.dart test/phase2_recovery_integration_test.dart --reporter expanded`; save genuine failing assertions, not merely a compile error.
- [ ] Implement direct transactional SQL reset (not best-effort setters). `isStaleEpoch` also recognizes permanent local invalidation; every existing stale check therefore rejects the retired context. Do not reuse or revive it. At the gate capture UID, DB identity and account epoch, invalidate old context, await stopEngine, recheck all captured identities, reset, then invalidate/rebuild syncContextProvider. On reset failure rebuild only for the unchanged account and surface the error. Keep `_repairing` true through preparation; clear cached startup readiness/futures when retrying. Never reset a newly selected account.
- [ ] Skip selective window bootstrap while replay intent exists. Clear the marker only in the same successful terminal-pull transaction as durable cursor/resume completion, after every page merged; preserve phase1 salvage-and-fail behavior. A successful hot replay is not cold archive restoration. Change repair copy to describe re-reading available server data while preserving local changes, not restoring every archive.
- [ ] Run focused tests plus `flutter test test/phase1_merge_completeness_test.dart test/m301_pull_resume_test.dart test/p2_logout_safety_test.dart test/r4_bootstrap_stages_test.dart --reporter expanded`. Review changed retirement checks after each network await and test exact error handling. Stage only task files for an atomic local commit after review; no push.

### Task 2: Deliver settings before patient bootstrap pages

**Files:** modify `lib/data/sync/window_bootstrap.dart`; create `test/phase2_bootstrap_settings_first_test.dart`; retain existing staged-bootstrap tests.

**Interfaces:** keep runWindowBootstrap signature and existing core/background events. Core phase order becomes `[1,0,2,3,4,5,7,8]`; background order and final completion transaction remain unchanged.

- [ ] Write RED counting-transport tests asserting phase1 settings are merged before a blocked/multipage phase0 patient request; every request retains the first response's high_water. Include first-response file-floor metadata, settings failure, patient merge failure and unsupported-RPC fallback.
- [ ] Run `flutter test test/phase2_bootstrap_settings_first_test.dart --reporter expanded` against old phase order and record the failure plus delayed-settings baseline.
- [ ] Reorder only the core phases. Preserve tenant/server filtering assumptions, pagination keys, file sequence handling, replay bypass and final cursor/floor/coverage transaction. No SQL migration changes.
- [ ] Run the new test plus `test/r4_bootstrap_stages_test.dart` and `test/phase1_merge_completeness_test.dart`; record settings-ready before/after with identical injected delays, background still pending and no early cursor. Independent review, then a task-only local commit.

### Task 3: One startup load and a nonblocking welcome

**Files:** modify startup/welcome sections of `lib/features/auth/post_login_gate.dart`; create `test/phase2_startup_flow_test.dart`; extend `test/post_login_fast_resume_test.dart` only for enforced-license coverage.

**Interfaces:** gate-local startup Future is scoped to captured UID/DB/engine/decision attempt; restoration and welcome consume the same work. No change to global manual syncNow(force:true) semantics or engine coreReady's general public contract.

- [ ] RED tests for all four paths: explicit login, restored cold session, empty/new device and warm valid cache/resume. Count transport cycles after releasing all blocked futures. Restoration plus welcome must not enqueue a second forced cycle; complete local setup must not issue an unused account probe. Record deterministic old welcome baseline of 300+2800+500 ms separately from actual data time.
- [ ] Add enforced-license cached-entry tests with pending archive/network, enabled lock, late minimum-version block/revocation, expired/clock/device-invalid cases, failed probe and restore timeout. Missing settings must remain unknown/retry, not setup. Validate clinic entitlement against restored settings before opening.
- [ ] Run `flutter test test/phase2_startup_flow_test.dart test/post_login_fast_resume_test.dart --reporter expanded` and preserve RED output.
- [ ] Start loading before welcome delays and share its captured future. Retain one restoration request; welcome joins rather than forces another. Start account probe only without sufficient local setup evidence, still overlapping empty-device security checks. Keep version/license side effects sequential.
- [ ] Remove the 2800 ms reading minimum, retaining 300 ms entrance and 500 ms exit. Valid local setup can use local readiness after mandatory security gates; a new device needs actual current-bootstrap core readiness or successful normal-pull completion. Subscribe to current attempt's bootstrap progress before starting/joining work; do not accept a previously completed lifetime coreReady as a fresh readiness witness. Settings alone is not a core-completeness signal. Reject obsolete attempt/account/engine callbacks, dispose listeners on completion/retry/unmount, and preserve Task 1 reset behavior.
- [ ] Run new tests plus `test/m86_cold_start_lock_test.dart test/m273_min_version_gate_test.dart test/m199_second_device_setup_test.dart test/m323_setup_step_monotonic_test.dart`. Replace misleading wrong-table test setup with production reset only where it exercises repair. Report cycle counts, settings/core/shell/unlocked timestamps separately. Independent review, task-only commit.

### Task 4: Fast, single-submission durable save confirmation

**Files:** modify `lib/features/records/add_record_screen.dart`, `record_saver.dart` only for typed post-commit outcome reporting, and `lib/data/db/local_db.dart` only for a read-only transaction-state getter; create `test/phase2_record_save_test.dart`; reuse fixtures from `test/m399_visit_identity_ui_test.dart`, `test/m341_multi_add_pins_test.dart`, and `test/perf/m222_counting_db.dart`.

**Interfaces:** retain saver financial inputs/transaction semantics. Add read-only `bool LocalDb.get isInTransaction` backed by existing transaction depth and `String SaveRecordResult.followUpWarning` defaulting to `''`. Capture outer-transaction presence before save: if archive reactivation fails after standalone commit, return a successful SaveRecordResult with a distinct warning and recordError; display saved-with-warning rather than silently swallowing it or inviting duplicate retry. Failure inside an outer replacement transaction still propagates and rolls back the whole replacement. Do not change LocalDb.transaction internals.

- [ ] RED tests on mobile/desktop: double-trigger unchanged-date replacement edit across an await boundary; assert one save/callback/live replacement, correct debt/payment/audit and original tombstone. Invalid input produces zero cold-name requests; selected/local identity produces zero requests with production flags enabled. Keep protected new-name consultation and its existing timeout policy.
- [ ] RED closing-versus-persistent-form tests: after counters reset following mount, closing add must not generate a next-entry candidate; save-and-add-another and standalone form must still reset/generate/focus. Do not remove current-save identity validation or allocation.
- [ ] RED fault tests: failed transaction gives no success; standalone archive follow-up failure after commit reports saved-with-warning, not not-saved; code-assignment/preference/UI follow-up failures preserve truthful committed status. Outer replacement failure retains original and produces no replacement. Close/reopen the DB after success and verify entry/debt/payment/audit/dirty flags while ordinary sync remains blocked.
- [ ] Run `flutter test test/phase2_record_save_test.dart --reporter expanded` and record RED timing/SQL/callback counts.
- [ ] Add a per-form in-flight guard before any await, release in finally on cancellation/validation/error, and disable both submit buttons while saving. Reuse existing pure validateRecordInput before server/dialog work and again before commit. Avoid duplicated validation rules; extract form input construction only if needed. Skip only discarded-next-form reset after a successful closing add. Separate committed state from post-commit follow-up errors without weakening the saver transaction or swallowing rollback errors.
- [ ] Run new tests plus `test/m399_visit_identity_ui_test.dart test/m341_multi_add_pins_test.dart test/m66_transaction_atomicity_test.dart test/finance/speed_scale_financial_integrity_test.dart test/t2_lazy_registry_test.dart`. Report add/edit separately: submit/preflight/commit/success-frame times, SQL rows/calls and actual cycles. Independent review, task-only commit.

### Task 5: Integrated verification and honest delivery

**Files:** create `docs/PHASE2_STARTUP_RESULTS_AR.md`; update `docs/REPAIR_ROADMAP_2026_12_AR.md` status only. Keep diagnosis/brief/review evidence in this plan's ignored workspace.

- [ ] Recheck protected Windows hashes against `C:/Users/TIGER-2/AppData/Local/Temp/opencode/phase2-controller-baseline.json`; compare tracked changes against baseline 39f2ee2 and inspect all task diffs.
- [ ] Run all phase2 and relevant security/sync/finance tests sequentially, then `flutter test --reporter expanded` and `flutter analyze --fatal-infos --fatal-warnings`. Record actual pass/skip/fail totals; diagnose any new failure without deleting or weakening a check. Keep historical CRLF failure visible if still present.
- [ ] Run `git diff --check`; obtain a fresh whole-phase review of code, spec coverage and test evidence. Resolve important findings and rerun affected tests before asserting completion.
- [ ] Document deterministic before/after scenarios and exact command outcomes, remaining production/staging/device measurements, no production SQL/push/deploy, and unimplemented candidates. No production latency percentage from synthetic tests. Mark phase2 locally implemented only when all preceding task gates have evidence.

## Explicit deferrals and acceptance limits

No speculative parallelization of version/license, main() initialization rewrite, lifecycle scheduling refactor, or analysis identity-closure query rewrite. Measure analysis-on/off and fast/overlapping resume cycles; a demonstrated residual bottleneck needs its own tested follow-up, not a silent claim of resolution. Profile in-place edit false-success is a separate known correctness candidate, not measured replacement-edit improvement. Real encrypted Release/Profile device timings, staging and affected-account measurements remain required before production performance acceptance. This plan does not authorize production writes or a new push.
