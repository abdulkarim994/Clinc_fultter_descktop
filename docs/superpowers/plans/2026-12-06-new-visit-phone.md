# Phone New Visit Implementation Plan

> **For agentic workers:** Use executing-plans to implement each checked task; independent picker work may be delegated.

**Goal:** Extend the approved visit redesign to the phone and keep the sheet header stationary when the keyboard opens or closes.

**Architecture:** Keep the existing AddRecordScreen controllers, defaults, calculations, guards and save pipeline. A fixed safe-area sheet uses Scaffold to resize its internal content for keyboard insets; the compact form owns one content viewport with a separate header and save footer. Add a dedicated searchable mobile choice sheet without changing the existing short action menus.

**Tech Stack:** Flutter, Riverpod, existing GlassColors/Qomra, no new dependencies.

**Spec:** User phone screenshots and extension of docs/design-preview/new-visit/DESIGN.ar.md.

## Design and constraints

Use the approved product palette and restrained borders. Put date and file code in equal-height frames; give clinic, name, phone and treatment readable widths. Group patient details, treatment/prosthetics and payment. Keep the two save actions visible. Mobile content may scroll vertically when keyboard, text scaling or prosthetics requires it; never move the entire sheet to evade the keyboard and never introduce horizontal scrolling. Retain all prosthetics fields, debt, second phone, medical, teeth and optional analysis controls. Fullscreen legacy entry and desktop remain compatible. Concurrent database and worker changes are outside scope.

## Alternatives

Moving the entire content-hugging sheet is the current defect. Multiple mandatory steps add taps to routine entry. The chosen adaptation is one stable near-fullscreen sheet, readable form groups and an internal viewport.

## Review focus

- Android keyboard 0 → 300 → 0 must not change header position or clear input.
- Focused lower fields and save controls remain reachable above the keyboard.
- 360px, long Arabic labels and enlarged text must not overflow horizontally.
- Selected lab changes must preserve dependent type/price behavior.
- Repeated save and save-more retain existing identity and financial guards.

## Tasks

- [x] Reproduce the real sheet route with simulated keyboard insets and capture baseline.
- [x] Replace the content-hugging outer inset with a fixed shell and internal keyboard resizing.
- [x] Implement compact phone layout with unified frames and fixed save footer.
- [x] Add searchable mobile pickers and focused picker tests (delegated, separate files).
- [x] Verify keyboard geometry, expanded prosthetics/debt/analyses and real save behavior.
- [x] Render and inspect normal, expanded, keyboard and dark/enlarged phone fixtures; rerun desktop regression and static analysis.
