# Phase 1 Money Integrity Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox syntax for tracking.

**Goal:** Close the audited zero-rate, snapshot trust, and failed-merge integrity gaps without silently changing historical accounting policy.

**Architecture:** Keep existing Flutter repositories, snapshot services, and commit-safe pull cursor. Add one forward SQL migration and real PostgreSQL regression tests; fail closed when parity or local completeness cannot be established.

**Tech Stack:** Flutter/Dart, encrypted SQLite, PostgreSQL/Supabase SQL, existing flutter_test.

**Spec:** `docs/superpowers/specs/2026-12-04-phase1-money-integrity-design.md`

**Superseding deployment finding (controller, user-authorized read-only inspection):**
Live-only0134b/c already emit calc_version2 with the legacy trust boundary. The
original version2 target was changed to **version3**; invalidate historical1 AND deployed2.
Historical migrations remain untouched. Repository rollback restores repo-v1,
not verified live optimized-v2; blind production rollback is prohibited. Controller
metadata-only inspection was the only production operation executed. The owner
subsequently authorized scoped phase-1 writes, but none were performed: live
definition backup/restore, staging, RLS and performance gates remain outstanding.
Workers remain offline from production; this plan does not approve deployment.

## Global Constraints
- Work only in isolated branch `2026-12-4-1`, based on `5476b4a618876165dbd255d85fd845c18c422079`.
- No worker production access or live credentials; no push, merge to another branch, deployment, or changes to the original dirty checkout. The controller's narrowly authorized metadata inspection is recorded above; no production writes have occurred.
- Preserve frozen rates, per-payment `_docAmount`, atomic payment/reversal behavior, audit events, and HLC merge rules.
- Preserve historical whole-unit doctor-share rounding and the current two-decimal accounting unit; no unapproved three-decimal currency migration.
- PostgreSQL monetary equivalence must use the actual SQL functions and the actual Dart calculator, not fake SQL or source-text assertions.
- No skipped/deleted tests, suppressed analysis rules, or added runtime dependencies. Test-only bootstrap substitutes must be explicitly documented.
- Use TDD for behavioral changes; record RED and GREEN commands and results. Make only scoped commits after verification.

## Review Focus
- Numeric `0`, string `"0"`, missing/blank/invalid rates, disabled feature, and a frozen nonzero rate must not be confused.
- Missing/null/malformed `_rateSnapshot` and frozen rows whose prosthetic payment helpers still use the live rate must invalidate on rate dependence.
- Old client-created snapshots and cached verdicts from calc versions 1 or 2 must not cross the new trust boundary.
- A one-cent disagreement, source mutation while parity is running, or logout/account switch while awaiting a response must fail closed.
- A failed middle row followed by valid rows must not advance any completeness marker, including after process/database reopen.

---

### Task 1: Unify general doctor-rate reads and pin historical rounding

**Files:**
- Modify: `lib/features/finance/money_snapshots.dart` (`moneyDoctorPctOf`).
- Modify: `lib/features/finance/profits_section.dart` and `lib/features/desktop/screens/profits_desktop.dart` (use that helper).
- Create: `test/finance/phase1_rate_and_rounding_test.dart`.

**Interfaces:**
- Consumes: existing `resolveDoctorPct`, `ratesFeatureEnabled`, `computeMonthMoney`, `getMonthlyReport`.
- Produces: `num moneyDoctorPctOf(Map<String, Object?> cfg, bool ratesOn)` with consistent zero-preserving semantics.

- [x] Step 1: Add parameterized tests for 0, '0', 100, clamp below/above bounds, absent/blank/invalid values (50 if enabled), and disabled (0). Add a legacy record amount 100 with no frozen rate at 0 => doctor 0; frozen 40 remains doctor 40. Characterize two clinics amount 1 at 50%: independent clinic shares sum 2 while the combined monthly doctor share is 1, preserving policy rather than rewriting it.
- [x] Step 2: Run `flutter test test/finance/phase1_rate_and_rounding_test.dart --reporter expanded`; capture the zero regression failing before changing production code.
- [x] Step 3: Implement the helper by delegating to the established rate resolver without inventing a new parser, honoring the explicit ratesOn argument. Route both screens through it, without visual/layout changes.
- [x] Step 4: Run focused finance tests and `flutter analyze --fatal-warnings`; check diff for unrelated formatting.
- [x] Step 5: Commit only this task's files with `fix: preserve explicit zero doctor rates in reports`.

### Task 2: Harden SQL snapshot generation and test it on real PostgreSQL

**Files:**
- Create: `supabase/migrations/0135_money_integrity.sql`, `supabase/rollback/0135_money_integrity.sql`.
- Modify: `lib/data/db/schema_sql.dart` (calc version 3).
- Create: `tests/postgres/phase1_money_test.dart`, bootstrap/fixture SQL under `tests/sql/phase1_*` as needed, and a reproducible local test runner under `tool/` if needed.
- Create: `docs/PHASE1_MONEY_INTEGRITY_AR.md` (verification, rollout/rollback, accounting limitations).
- Modify only directly affected existing guards/fixtures that explicitly encode calc_version=1; do not weaken their assertions.

**Interfaces:**
- Consumes: Task 1 rate semantics; actual migrations 0128–0134 and `MoneySnapshotService.computeLive`.
- Produces: current SQL `compute_money_month`, `get_money_snapshots`, `build_money_snapshots` at calc_version=3; unchanged RPC return shape. `built_by IS NULL` identifies server generation only after client write access is revoked. Historical versions 1/2 are never re-labelled version 3.

- [x] Step 1: Build an isolated disposable PostgreSQL test database (never production) and tests that run the repository SQL. Test cases: legacy record 100 pct0 => doctor0/fallback=true; frozen40 => doctor40/fallback=false; null/absent/invalid snapshot; analysis-only; fallback-dependent prosthetic debt payments; two expenses 0.004 each => total0; two-clinic whole-unit rounding; mixed payments/prosthetics/debts/incomeDate; edits, deletion, tenant and clinic filtering. Compare every output field/clinic against actual Dart `computeLive`, and require zero-cent diffs.
- [x] Step 2: Prove the relevant regressions RED against 0134 before applying 0135. Bootstrap may provide the auth environment and cron scheduler stand-in only; do not replace money functions. Clearly state the scope of identity fixtures versus full Supabase RLS testing.
- [x] Step 3: Add 0135 with NULL-safe fallback detection consistent with Dart (including its conservative structural detection), per-row expense cents, calc version 3, and zero-preserving general-rate resolution. Revoke untrusted upsert execution from public/anon/authenticated; filter downloads to server-built/current-version snapshots. The builder skips only an entire valid server-built set and atomically replaces all month keys so removed clinics cannot survive. Restore request JWT settings after internal impersonation, including errors. Do not alter existing migration files.
- [x] Step 4: Add a repository rollback that restores earlier definitions explicitly, without deleting source financial rows. Document compatibility: old snapshots/trust invalidated; new client on old SQL falls back to raw data; app and migration rollout order; no claims of production reconciliation. It restores repo-v1, not live-v2; live recovery is not verified.
- [x] Step 5: Run the PostgreSQL tests with `flutter test --no-pub tests/postgres/phase1_money_test.dart --reporter expanded` using an explicit localhost-only test configuration, plus affected Flutter finance guards. Commit as `fix: harden server money snapshot provenance and fallback` (followed by reviewed conversion/version fixes).

### Task 3: Apply parity and race guards to downloaded snapshots

**Files:**
- Modify: `lib/features/finance/money_snapshot_sync.dart`, `lib/features/finance/money_snapshots.dart`.
- Modify: directly affected snapshot tests under `test/` and `test/finance/`.
- Create: `test/finance/phase1_snapshot_trust_test.dart`.
- Update: `docs/PHASE1_MONEY_INTEGRITY_AR.md`.

**Interfaces:**
- Consumes: Task 2 calc_version=3/server-only RPC; existing `ServerCalcOptions`, `serverCalcTrusted`, `verifyServerCalcParity`, `acceptServerRows`.
- Produces: downloaded snapshots served only after current-version parity succeeded; no eligible month/unavailable/untrusted => no snapshot acceptance, existing raw-data fallback remains. RPC shape unchanged.

- [x] Step 1: Add failing tests: current-looking downloaded fields without a parity verdict rejected; old verdict rejected; one-cent mismatch rejected; current trusted verdict accepted; unable to compare => no acceptance; valid raw fallback remains. Add invalid snapshot shapes/missing main fields/duplicates/non-integers; rejection must leave previous valid local data untouched.
- [x] Step 2: Capture RED using focused tests before implementing guards.
- [x] Step 3: Use one version-scoped parity policy for direct compute and stored downloads. Do not force-enable expensive compute by bypassing `ServerCalcOptions.enabled`; if no approved verification route is available, return no snapshots. Strengthen parity to compare matching pre/post fingerprints and local revision/dirty dependencies; invalidate trust or avoid caching on mutation. Capture owner/epoch and reject late responses after account switch. Validate required monetary fields before transactional storage.
- [x] Step 4: Update old fake-server tests to make parity preconditions explicit rather than preserving the untrusted acceptance path. Clearly separate fake transport tests from Task 2 PostgreSQL evidence. Run finance/snapshot suites and analysis.
- [x] Step 5: Commit as `fix: require verified parity before serving downloaded money`.

### Task 4: Prevent failed row merges from certifying completeness

**Files:**
- Modify: `lib/data/sync/pull.dart`.
- Modify only if required: callers under `lib/data/sync/` that mark coverage after merge.
- Modify: `test/m215_phase1_data_loss_test.dart` (replace its obsolete silent-skip expectation with explicit incomplete-page semantics).
- Create: `test/phase1_merge_completeness_test.dart`.
- Update: `docs/PHASE1_MONEY_INTEGRITY_AR.md`.

**Interfaces:**
- Consumes: existing `mergePage(SyncContext, List<PullRow>) -> int`, `pullOnce`, commit-safe `cursorKey`, `pullResumeKey`, and range/window coverage APIs.
- Produces: same success signature; explicit typed failure when any row cannot merge. Valid rows can still commit in fallback; callers cannot mark the page/window complete on error. Retry uses existing cursor/keyset, no new bounded retry queue.

- [x] Step 1: Write real SQLite tests with a temporary trigger rejecting one middle record. Assert valid rows survive, merge reports failure, cursor/resume do not move past failure, and range/window money coverage is not marked complete. Reopen the DB, remove rejection, retry: all rows arrive exactly once and markers then advance. Include prior resume marker, failed terminal page, missing IDs, stale epoch, and unchanged successful/noop behavior.
- [x] Step 2: Capture RED against old merge behavior.
- [x] Step 3: Keep row-by-row salvage, remember only non-sensitive failed keys for diagnosis, then propagate a typed incomplete-page error. Invalid identifiers cannot count as complete. Keep metadata save/coverage marks after successful merge only; preserve local dirty rows and HLC rules. Document the availability tradeoff: later pages wait for repair rather than silently certifying a partial replica.
- [x] Step 4: Run focused sync tests, finance coverage tests, full Flutter tests, and analysis. Review changed call sites for swallowed exceptions followed by success markers. Execution complete; the full suite remains non-green on the recorded pre-existing CRLF guard.
- [x] Step 5: Commit as `fix: stop sync completeness markers after failed row merges` (plus test-only coverage hardening).

## Final verification and review
- [x] Controller reviews each task diff and final branch; send findings back to implementer.
- [x] Run all Flutter tests and static analysis; run actual PostgreSQL tests and verify no-cent diff. Record toolchain and any baseline/environment failures honestly. Full-suite execution is complete, not a green gate.
- [x] Inspect branch diff for scope, credentials, generated files and original checkout preservation; never push/deploy.
- [x] Prepare final Arabic handoff with branch/worktree, commits, tests, accounting-policy deferrals and production acceptance still outstanding; deliver with the final documentation commit reference.

## Final local evidence — 2026-12-05

- Tested/reviewed code ref: `60ea700f2e64ae2c9e3f43fdf186c3d5d45d577f`; unchanged from start to end of integrated verification. A subsequent documentation-only commit does not represent a second runtime run.
- Independent reviews of all four slices and the integrated branch: spec PASS / quality approved, no unresolved Critical/Required findings. Controller reviewed the slices and cross-slice integration separately.
- Full Flutter: **4498 passed / 73 existing skipped / 1 failed**, exit 1, 12m23s. Sole failure: unchanged `test/r2_and_sql_0133_guard_test.dart` norm_name LF/CRLF substring assertion. No tests/SQL were normalized, skipped or weakened to hide it.
- Actual PostgreSQL 17.7/SQL0135: **47/47 passed**, exit 0, 31s. Strict Flutter analysis: **no issues**, exit 0, 5.3s. Toolchain Flutter 3.44.8 / Dart 3.12.2. No release build, CI success or production validation claimed.
- Original checkout's ten recorded SHA256 hashes match. No runtime dependencies, old migrations or generated Windows files entered the committed repair delta. Selected secret-pattern scan clean, not an exhaustive credential audit.
- Retained follow-ups: optional direct persisted-cache corruption tests; pre-existing raw RPC decoder truncates/defaults metadata, so typed fixtures do not prove rejection of all malformed raw JSON. Historical false completeness markers are not automatically repaired.
- Deployment remains gated on live definitions/ACL backup and tested recovery, staging, full signed-JWT/RLS, representative performance and actual financial reconciliation. Local correctness does not prove a production latency fix; repository rollback is not live optimized-v2 recovery.
