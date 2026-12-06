# Desktop New Visit Implementation Plan

> **For agentic workers:** Use executing-plans to implement task-by-task in this session.

**Goal:** Apply the approved two-column desktop visit design without horizontal or vertical form scrolling, including prosthetics, debt and analyses together.

**Architecture:** Retain the existing form state and save pipeline. Recompose desktop widgets into identity, treatment and payment columns, and a fixed footer. Use a bounded anchored picker with Arabic search and pagination so long option lists also require no scrollbar.

**Tech Stack:** Flutter core, existing Riverpod providers and application theme; no new dependencies.

**Spec:** ../../design-preview/new-visit/DESIGN.ar.md, amended by the owner's approval and explicit no-scroll requirement.

## Global Constraints

- Work on `2026-12-6-1`; preserve unrelated in-progress changes.
- No horizontal or vertical form scrolling, no clipping fields or scaling down the whole form.
- All prosthetic fields and financial calculations remain available.
- Keep phone layout and existing persistence, permissions and save logic.
- Owner's approval authorizes implementation; execute directly without another process approval.

## Review Focus

- Prosthetics + debt + analyses + second phone must remain visible at 1366×768.
- Short desktop at 1100×650 must retain visible, hittable save controls.
- Long Arabic labels and 100+ picker options must remain searchable and selectable without scrolling.
- Changing laboratories must clear incompatible types and update dependent prices.
- Documentation visits must keep zero-value and no-debt rules; analysis payment stays independent.

## Task 1: Desktop selection

**Files:** Create `lib/core/widgets/desktop_choice_picker.dart`; modify desktop callers in `lib/features/records/add_record_screen.dart`; test `test/desktop_choice_picker_test.dart`.

- [x] Add tests for Arabic normalized search, paged results, keyboard selection, cancellation and empty results.
- [x] Run tests, implement `showDesktopChoicePicker<T>` with anchored bounded popup, search, keyboard navigation and explicit pages; rerun.
- [x] Route desktop clinic, treatment, laboratory and type selection through it, preserving callbacks and selected values.

## Task 2: Visit composition

**Files:** Modify `lib/features/desktop/widgets/add_record_dock.dart`, `lib/features/records/add_record_screen.dart`; extend `test/m146_panel_golden_test.dart`.

- [x] Add assertions for full field bounds, no scroll extents, worst-case at 1366×768, 1600×1000 and 1100×650; run failing test.
- [x] Expand panel width within workspace, simplify header, remove form scroll wrapper; recompose existing atoms into two columns and footer.
- [x] Render default, prosthetics + debt + analyses, documentation states in light/dark and enlarged text; inspect and fix material issues.

## Task 3: Verification

- [x] Run analyzer, picker tests, panel tests and relevant existing identity, financial and desktop regressions.
- [x] Review the scoped diff and capture final screenshots. Update design documentation and preview to match implementation.

## Execution ledger

- Ruling: use pagination in long option lists, replacing proposed internal list scrolling, to honor the owner's no-scroll requirement throughout this flow.
- Ruling: maintain current named branch and unrelated changes; no checkout, reset or blanket formatting.

- Task 1 complete: Arabic search, paging, selected-page restoration, button keyboard focus tested.
- Task 2 complete: full expanded bounds and equal identity heights passed at 1100×650,1366×768,1600×1000. Suggestions now overlay rather than add form height.
- Task 3 complete: 76 targeted tests passed; separate actual dark+1.15 scale fixture passed; scoped analyzer reports no issues. Read-only independent review identified suggestions scrolling and popup focus/initial selection issues, all corrected.
- Ruling: concurrent full-suite test runner held native DLL; task used a separate build directory through child-process-local Flutter config, leaving the running app and other test runner untouched.
