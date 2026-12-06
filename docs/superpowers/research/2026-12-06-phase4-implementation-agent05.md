# Phase4 implementation — Agent05

## Scope and contracts

Exclusive writes: shared `lib/features/patients/unified_search_section.dart`,
`test/phase4_search_identity_widget_test.dart`, and this report. Read design,
implementation task05/global constraints, discoveries01/05/04/03 first. No nested
agents, git mutations, dependencies, production/Windows or Phase3-file edits.

Public widget API preserves all arguments and now defaults `localKeys = const {}`,
`hasLocalResults = false`; adds `bool showAllHits = false` and
`String? localOnlyLabel`. Parent compatibility follow-up also adds optional
`String? legacyCardKeyPrefix` (default null). Ordinary production callers must pass
`showAllHits: true` and not prepend legacy local cards. Factory is imported and
re-exported from Agent04's `patient_search_factory.dart`; old factory removed.
Agent10 supplies optional `isCurrent` to `ensurePatientRegistryIdentity`.

Ruling: compatibility name/clinic `localKeys` are ignored, not reinterpreted as
registry IDs. They prove no equivalence, including when remote clinic is blank.
Canonical deduplication/ranking comes from `session.hits`, not the legacy tier.
No new identity-key encoding, synthetic ID or financial regrouping is added.

## TDD and verification evidence

- Initial RED command failed to compile because the owning test omitted its
  `Json` typedef; fixed the test before product implementation.
- Behavioral RED via `.superpowers/phase4-run-tests.ps1 -Label agent05-red
  -Tests test/phase4_search_identity_widget_test.dart`: **1 passed /5 failed**,
  exit1, log `.superpowers/phase4-verification/agent05-red-20261205-233756036.log`.
  Same-name Clinic A and blank-clinic B were hidden; cold-await unmount produced
  Riverpod's disposed-WidgetRef StateError. Query/clinic pending-open tests also
  failed with that asynchronous lifecycle error. Those latter tests subsequently
  drain completion with `pumpAndSettle` to make lifetime assertions deterministic;
  their initial RED is not claimed as an independent query/clinic-race proof.
- Added actual mounted combined-list tests for local A/remote B with distinct
  file codes, same canonical ID once/server metadata, exact remote before fuzzy
  local, local/server origin icons and wrapped distinguishing/missing-code text.
- GREEN attempts could not load the test due to contemporaneous unowned-file
  compile errors (not behavioral GREEN/RED):
  - `agent05-green-20261205-234120518.log`: desktop `_MasterPanel` lacked
    `canonicalSearch`; debt cancellation interface had not yet integrated.
  - `agent05-green-20261205-234250344.log`: nullable `sort()` in debt panel205
    and missing capability promotion at debt session196. No unowned fixes made.
  - `agent05-green-20261205-234454242.log`: same remaining debt compile errors
    (then lines225/198); still no owning behavior executed in that attempt.
- Added owning actual-widget controls for duplicate codes, ID+known/unknown
  clinic representation, 20→21 rendered More, error/retry vs empty, local-only
  label, repeated cold taps, and wrong-ID/name/retired-context cold responses.
- First fully compiling pass, `agent05-green-20261205-234717470.log`, ran
  **14 passed /6 failed**. Investigation identified owning test-harness causes:
  `ensureVisible` needed a frame before an actual More tap; the cold completer
  created in outer `setUp` scheduled outside widget fake-async, leaving its
  spinner unsettled. Lazy gate allocation inside lookup and pumping after scroll
  corrected those boundaries; assertions were retained, not skipped/weakened.
- Final command: `powershell -NoProfile -ExecutionPolicy Bypass -File
  .superpowers/phase4-run-tests.ps1 -Label agent05-green -Tests
  test/phase4_search_identity_widget_test.dart`: **20 passed /0 failed**, exit0.
  Log: `.superpowers/phase4-verification/agent05-green-20261205-234906669.log`.
- Formatting verification: `dart format --output=none --set-exit-if-changed
  lib/features/patients/unified_search_section.dart
  test/phase4_search_identity_widget_test.dart`: exit0, **0 changed**.

## Implementation details

- `showAllHits` consumes `session.hits` directly, preserving its visible page
  budget/ranking and ID+clinic reconciliation. Compatibility mode renders all
  server hits; legacy normalized-name keys never hide a registry alternative.
- Stable Card keys contain exact `(id, trimmed clinic)`. Existing
  `server-hit-ID` hooks remain; local rows expose `local-hit-ID`. Local origin
  uses a storage icon; code/clinic/origin labels wrap without ellipsis and
  missing code/clinic are explicitly unavailable/unknown, never borrowed.
- Open captures session identity, token, query, clinic and monotonically owned
  intent. Listener/widget-mode/session changes expire only pending opens.
  Disposal expires intent before removing listeners. The helper receives
  `isCurrent`, whose mounted/intent checks precede scope/provider work; current
  context/repository and exact selected ID/name checks remain in the helper.
- Old completion never clears a newer spinner or invokes a superseded desktop
  callback. Existing already-open detail is not cleared by search refinement.
- Repeat taps lock before awaiting even for local registry readiness. Error
  messages remain distinct from empty success and have live-region semantics.

## Verification and limitations

Agent04 factory and Agent10 `isCurrent` were integrated before final GREEN.
Self-review covered the owning diff, exact ID+clinic keys, compatibility arguments,
mounted-before-provider ordering, repeated-tap lock and stale completion ownership.
Legacy keys are intentionally not deduplication evidence; retaining an old
external legacy tier may display duplicate representations rather than hide an
unrelated exact registry patient. Normal callers must use the canonical union.
Parent owns final source-frozen analyzer/full suite and actual phone/desktop
screen integration; these tests mount the real shared widget under Riverpod,
not the entire application screens or real network/backend/device.

## Parent compatibility follow-up — unique raw-name automation aliases

- Added optional `legacyCardKeyPrefix`, default null. Agent06 can supply
  `patient-card-`; Agent07 can supply `dr-patient-card-`. No caller/old test files
  were edited by Agent05.
- Counts exact raw names across `session.hits` (the full canonical visible page,
  including local hits even in compatibility server-tail mode). Only count1
  receives `Key('$prefix${hit.name}')` on a `KeyedSubtree` ancestor of the existing
  Card. Namesakes in the same/different/unknown clinics receive no alias.
- The wrapper adds no semantics, gesture or interactive affordance. Card
  `(id, trimmed clinic)` keys and local/server exact-ID ListTile keys are retained;
  tapping the alias hits the existing tile's unchanged exact-ID opener. No names
  are used for suppression, merging, identity, navigation or authorization.
- Added seven actual-widget cases: both caller prefixes tap/open B exactly once;
  no aliases for localA/remoteB namesakes in A/B/blank clinics; raw Arabic spelling
  is not normalized for alias uniqueness; aliases disabled by default. Existing
  twenty assertions/cases remain intact.
- Behavioral RED with API declared but no alias rendering: serial label
  `agent05-alias-red`, **24 passed /3 failed**, exit1; log
  `.superpowers/phase4-verification/agent05-alias-red-20261205-235619839.log`.
- GREEN after implementation and formatting: serial label `agent05-alias-green`,
  **27 passed /0 failed**, exit0; log
  `.superpowers/phase4-verification/agent05-alias-green-20261205-235820968.log`.
  Both commands use `-Tests test/phase4_search_identity_widget_test.dart` through
  the required `.superpowers/phase4-run-tests.ps1` wrapper.
