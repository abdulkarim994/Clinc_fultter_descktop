# Phase 4 Search Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use subagent-driven-development or executing-plans task-by-task. User explicitly requested ten modifying agents and finishing; do not start another design interview.

**Goal:** Repair identity-safe patient/debt search, real continuation, scoped cancellation and caller lifetime without altering finance.

**Architecture:** Extend existing sessions/optional transport capabilities and introduce a thin local repository plus bounded scope adapter. Shared UI renders the session's canonical union; rich local filters remain explicit local-only behavior.

**Tech Stack:** Existing Flutter, Riverpod, SQLite, http1.6.0; no dependencies.

**Spec:** `docs/superpowers/specs/2026-12-06-phase4-search-design.md`.

## Global Constraints

- Preserve all pre-existing uncommitted Phase3/user/generated changes. No reset, stage, commit, push, deployment, production SQL, dependency or Windows edits.
- One owner per file below; no nested agents. Parent integrates contracts and reviews all changes.
- Each worker writes its failing owning test before implementation and uses the serial test runner. Tests may initially fail on not-yet-integrated dependencies; distinguish compile failures from behavioral RED and rerun after integration.
- Parent alone runs global analyzer/full suite once source is frozen. Workers run only their owned targeted tests via `.superpowers/phase4-run-tests.ps1`.

## Review Focus

- Same-name/no-phone/colliding-code IDs: assert exact visible IDs and opening, not counts alone.
- Equal-revision DB swap/revocation without writes: invalidate cached and suspended results.
- Fully excluded/repeated raw pages: advance raw cursor or explicit protocol failure, never false exhaustion.
- Cancel during401/auth wait: no obsolete retry and no unrelated request abort.
- Unmount/query change during registry await: no ref access/navigation from the obsolete intent.

## Exclusive task/file ownership

| Agent | Owned product files | Owning tests |
|---|---|---|
| 01 | `lib/data/search/patient_search_session.dart`, `lib/data/sync/transport.dart` | `test/phase4_search_session_test.dart` |
| 02 | `lib/data/cloud/supabase_transport.dart`, `lib/data/sync/fake_server.dart` | `test/phase4_search_transport_test.dart` |
| 03 | `lib/data/repositories/patients_repository.dart`, new `lib/data/repositories/patient_search_repository.dart` | `test/phase4_local_search_test.dart` |
| 04 | new `lib/features/patients/patient_search_scope.dart`, new `patient_search_factory.dart` | `test/phase4_search_scope_test.dart` |
| 05 | `lib/features/patients/unified_search_section.dart` | `test/phase4_search_identity_widget_test.dart` |
| 06 | `lib/features/patients/patients_tab.dart` (preserve two NULs) | `test/phase4_phone_search_test.dart` |
| 07 | `lib/features/desktop/screens/records_desktop.dart` | `test/phase4_desktop_search_test.dart` |
| 08 | `lib/features/finance/debts_cloud_search.dart`, `debts_cloud_search_panel.dart` | `test/phase4_debt_search_test.dart` |
| 09 | `lib/data/cloud/debts_cloud_transport.dart`, `debts_cloud_fake.dart`; one NEW debt projection migration/rollback/witness if justified | `test/phase4_debt_transport_test.dart` |
| 10 | `lib/features/patients/patients_logic.dart`, `patient_registry_open.dart` | `test/phase4_search_association_test.dart` |

Each worker also owns only its `docs/superpowers/research/2026-12-06-phase4-implementation-agentNN.md` report. No shared old tests changed by workers; parent decides any compatibility adaptation after behavioral review. No incidental fixes in generic desktop tables, navigation shells, finance formula or Phase3 profile files.

## Per-task execution checklist (apply individually to each row)

- [ ] Read design plus corresponding discovery report; verify consumed/produced exact signatures in design before edits. Agent01 publishes DTO signatures first; Agent03/04/05 publish adapter APIs before caller integration.
- [ ] Add owning regression test: use independent ordered-ID oracles, gated requests and real screen/provider seams where assigned. RED must expose owned behavior, not only missing imports.
- [ ] Run `powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agentNN-red -Tests test/phase4_<owned>_test.dart` and record outcome.
- [ ] Implement only owned files to the design contracts; no stubs or silent limitation. Report interface conflicts to parent; do not overwrite another agent's file.
- [ ] Run owning test GREEN through same serial runner; format only owned Dart files. Record exact results and unresolved dependencies honestly.
- [ ] Review own diff for weakened guarantees, histories, finance/authorization drift and unbounded cache; submit report, do not commit.

## Parent integration and finish

- [ ] Reconcile interface changes and inspect each diff; request corrections from the same worker if necessary, no eleventh agent.
- [ ] Freeze Phase4 sources; run all new tests plus p1/local/identity/debt/screen and Phase3 regression tests serially. Diagnose failures without assertions/skips/threshold reductions.
- [ ] Run fatal global analyzer and full suite; compare all13 Phase3 baseline failures by identity, not only counts. Do not call new failures historical.
- [ ] Record actual results and remaining device/backend limitations in Arabic results/roadmap. Completion is evidence-driven, not automatic because ten agents returned. No push/deploy.
