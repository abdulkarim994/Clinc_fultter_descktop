# Phase 4 discovery — Agent05 desktop search and embedded selection

Date: 2026-12-06. Scope: desktop callers, shared search tail, registry opener and existing test sources. Read-only investigation; this report is the sole authored file. No Flutter/analyzer/performance/test commands, product changes, Windows edits, dependencies, nested agents or Git mutations. Findings below are source-derived, not runtime/test results.

## Contract and change attribution

- Required outcome: unified identity, visible file number, 20+20, cancellation and page/filter review; no hidden same-name patient or lost/duplicated page-boundary result (`docs/REPAIR_ROADMAP_2026_12_AR.md:18`; discovery contract `docs/superpowers/specs/2026-12-06-phase4-search-discovery.md:9-15`).
- Preserve the Phase3 registry-backed opener and financial/isolation semantics. The inspected uncommitted corrective set does **not** modify RecordsDesktop, HomeDesktop, DetailHost, the search session or unified search section. Do not attribute their existing defects to the corrective work merely because that work is running.
- Read-only `git show bd18d37 -- <desktop/search paths>` establishes the checkpoint changed desktop opening to `resolvePatientProfileTarget` / `patientProfileForTarget`, and changed server-hit opening from full history fetch to `ensurePatientRegistryIdentity` plus registry search. Name/clinic suppression, missing query/clinic open invalidation, name-only tile keys and the boolean print host key predate that checkpoint. No newly introduced corrective desktop regression is established by this investigation.

## Desktop surface inventory and phone parity boundary

| Surface | Actual caller/data/behavior | Evidence |
| --- | --- | --- |
| Records gateway, all-patients list and clinic list | One `DesktopRecordsScreen`; local rows use shared clinic providers and `filterClinicPatients`; right list remains visible while left profile changes. | `lib/features/desktop/screens/records_desktop.dart:287-362`, `:929-951`, `:1039-1064` |
| Records name/phone query | `_onSearchChanged` immediately changes server session; local `_query` applies after 280 ms. Session has its own 300 ms default. | `lib/features/desktop/screens/records_desktop.dart:136-159`; `lib/data/search/patient_search_session.dart:90-98` |
| Records local filters | Clinic, phone mode, activity/name/etc. sorting, debt-only and archived; local filters run on rows before the server tail. Clinic change resets keyboard index and local page; other tools reset local page only. | `lib/features/desktop/screens/records_desktop.dart:355-362`, `:1001-1028`, `:1792-1845` |
| Records unified server tail | Same shared section as phone, appended inside one `CustomScrollView`; server local-match keys are normalized name plus clinic, not registry ID. Desktop callback selects the left pane instead of pushing a full-screen route. | `lib/features/desktop/screens/records_desktop.dart:980-993`, `:1471-1491`; `lib/features/patients/unified_search_section.dart:5-14`, `:43-48`, `:96-97` |
| Barcode/manual file-code submit | `dr-patient-search` submits to `handleFileCodeSubmit`, whose exact row callback selects the pane; USB sidebar focus uses the same field. No redesign needed. | `lib/features/desktop/screens/records_desktop.dart:842-853`, `:1655-1677` |
| Appointment-origin selection | `desktopPatientOpenRequestProvider` schedules `_selectScannedPatient` and consumes the request; passes row `id`/`patient_id`, phone and identity to the Phase3 resolver. | `lib/features/desktop/screens/records_desktop.dart:100-102`, `:394-408`, `:861-870` |
| Home daily ledger | Local `DesktopDataTable<LedgerRow>`, not a unified server search. Search string includes name, file code, clinic and service. Exact file-code lookup is batched by `LedgerRow.patientId`; column is explicit. Ledger row IDs are kind-prefixed record IDs. | `lib/features/desktop/screens/home_desktop.dart:314-318`, `:386-398`, `:511-533`, `:685-686` |
| Home open | Double-click/table Enter or context action opens a desktop panel containing `DetailHost`; child record/prosthetic `patient_id` plus legacy `navIdentityOf` resolve a live registry target. Expense rows cannot open a patient. | `lib/features/desktop/screens/home_desktop.dart:428`, `:915-922`, `:1020-1062` |
| Host/navigation lifetime | RTL master is first/right, detail is left; nested Navigator is keyed by host target. Shell switches widget type on tabs, rather than keeping an IndexedStack; screen disposal cancels search timer/session. | `lib/features/desktop/widgets/split_view.dart:80-84`, `:118-132`, `:191-209`; `lib/features/desktop/desktop_shell.dart:176-187`; `lib/features/desktop/screens/records_desktop.dart:262-268` |

Phone-file investigation is intentionally left to Agent04. Parity comparison here rests on shared caller contracts: the shared section expressly serves phone gateway/clinic and desktop, but its desktop callback must continue selecting the embedded pane. Home ledger is a separate daily-row search, so do not replace it with a patient-search screen or force server 20+20 onto ledger table paging.

## Prioritized findings and reachable sequences

### P1 — Distinct server patient is hidden by a local namesake (old issue)

Evidence:

- Desktop emits `unifiedLocalKey(p.agg.name, p.agg.clinic)` for every visible local row (`lib/features/desktop/screens/records_desktop.dart:987-990`).
- The shared key folds the name and retains clinic; `_shownLocally` suppresses any server hit with that key, ignoring `h.id`, phone and file code (`lib/features/patients/unified_search_section.dart:43-48`, `:109-114`, `:180-184`). For a blank server clinic, **any** local same-name clinic can suppress it.
- Session-level ID merge is a different path: `_serverIds` deduplicates by ID (`lib/data/search/patient_search_session.dart:154-165`, `:332-342`). App factory does not install a `localSearch` callback (`lib/features/patients/unified_search_section.dart:59-73`), so session correctness does not protect the desktop's independently supplied local rows.

Reachable sequence: local patient A has treatment-derived card in clinic C; server patient B has a distinct ID/file code but the same normalized name and clinic C. Search yields A locally and B from server. B never gets a card, even though its ID is distinct. This also conceals a server file code that would otherwise distinguish the patients. Showing all same-name server cards without ID reconciliation would instead duplicate A: the fix requires shared identity evidence, not merely deleting suppression.

Minimal direction: thin local-row identity/file-code contract owned jointly with the identity/local-search investigators; replace the desktop input and shared suppression once that contract is settled. Never deduce equivalence from a name or use file code as unique identity.

### P1 — Late registry success opens a superseded desktop search hit (old lifecycle gap, still reachable after Phase3)

Evidence:

- `_open` captures hit/clinic and account context, awaits registry readiness, then checks `mounted` and registry result only before invoking `widget.onOpenSelected(h, clinicName)` (`lib/features/patients/unified_search_section.dart:116-153`). It captures neither search token/query nor clinic/scope at click time.
- A new query changes `PatientSearchSession.token`, but only `_fetch` uses that token (`lib/data/search/patient_search_session.dart:193-203`, `:226-240`, `:315-318`). `_open` is independent of that fetch path.
- The desktop constructs the same unkeyed `UnifiedSearchServerSection` for every nonempty query (`lib/features/desktop/screens/records_desktop.dart:981-993`). Query A → nonempty query B does not intentionally dispose its state.
- The old result's callback calls `_selectScannedPatient`, which sets selected target/ID, may switch clinic, and **clears the current query** (`lib/features/desktop/screens/records_desktop.dart:164-168`, `:428-444`).

Deterministic sequence: search A; tap cold hit A; hold registry lookup; type nonempty query B; complete registry A successfully in the same account. The pending callback can select A and erase B. Also investigate clinic-specific search → `dr-clinic-open-back` while lookup is pending: the query remains nonempty (`:1341-1343`, `:1001-1006`), but the callback can restore the old clinic (`:437-439`). This is a desktop-visible action race, not an assertion that session search replies lack token protection.

Minimal direction: invalidate only pending **open intent** on witnessed query/scope changes, retaining the Phase3 exact-ID/name/context check. Shared section owns the awaited callback; parent desktop caller supplies/changes scope. Do not clear an already-open left pane whenever the user types: right-pane refinement with persistent details is existing master/detail behavior, not proof of a stale-open bug.

### P2 — Local records cards lack file code and stable patient-ID hooks (old issue)

- `_PatientTile` renders name, archive badge, visit/date, optional phone and money, but no file code (`lib/features/desktop/screens/records_desktop.dart:2622-2680`). Shared server cards already render `h.fileCode` (`lib/features/patients/unified_search_section.dart:224-231`). Home already has the file-code column and search input (`lib/features/desktop/screens/home_desktop.dart:391-393`, `:511-533`).
- `ClinicPatientRow` has no patient-ID/file-code field (`lib/features/patients/patients_logic.dart:1274-1292`); `PatientAgg` is name/clinic/phone-identity based (`:370-408`). The local click supplies those hints, not a row ID (`lib/features/desktop/screens/records_desktop.dart:369-377`). `resolvePatientProfileSource` refuses multiple candidates rather than guessing (`lib/features/patients/patient_profile_identity.dart:64-80`). Preserve that safe failure.
- All same-name local cards have the same finder key `dr-patient-card-<name>` (`lib/features/desktop/screens/records_desktop.dart:2576`), even when different phones distinguish them; selection highlight compares name/clinic/identity, not `_selectedPatientId` (`:1211-1214`). The key is inside separate wrapper parents, so this is **not** evidence of a duplicate-sibling-key assertion; it is an ambiguous identity/test hook and index-reused tile state (`:1217-1233`, `:1478-1483`, `:1495-1502`).
- Multi-selection/archive key remains `medicalScopedKey(name, clinic, phone)` (`:276-280`); do not switch archive storage semantics as incidental search work. Two IDs with the same phone cannot be safely differentiated by inventing UI-only archive keys.

Minimal direction: display file code from the agreed thin registry-ID mapping and use identity-safe card keys. No per-card full-history read. Leave unresolved or ambiguous local mappings explicit rather than picking the first namesake.

### P2 — Indexed keyboard target survives changed sort/filter (old issue)

- Records arrows retain `_keyboardIndex`; Enter selects `rows[idx].agg` (`lib/features/desktop/screens/records_desktop.dart:905-924`). Query debounce resets it, clinic change resets it, but phone-mode/sort/debt/archive changes do not (`:155-156`, `:1001-1028`).
- Home generic table stores `_focusIndex`, query changes reset only `_page`, and Enter opens `view[_focusIndex]` (`lib/features/desktop/widgets/desktop_table.dart:292-294`, `:313-319`, `:618-621`). Home query submit explicitly returns keyboard focus to the table (`:714-718`).

Reachable examples: focus local record row index 0, change sort and press Enter; or focus Home row index 0, search another name, submit and press Enter. A different patient now occupies the old index. Resetting focus on these actual view changes, or preserving an exact row ID, are bounded options; do not implement broad speculative selection guards. Parent should decide whether generic table scope belongs in this Phase4 slice because it affects many desktop screens.

### P2 — 20+20 is not necessarily 20 visible cards; server/local filters differ (old composition issues)

- Local **browse** paging: only default activity/no query/no phone/debt/archive uses 20-name provider pages and scroll growth (`lib/features/desktop/screens/records_desktop.dart:239-248`, `:305-350`), with `dr-patients-more` skeleton (`:1187-1205`). Search server paging is separate and explicit.
- Server asks 21, retains 20, derives continuation from the unfiltered server page, then filters by current clinic (`lib/data/search/patient_search_session.dart:146-172`, `:303-307`, `:329-342`). UI suppression further reduces visible cards.
- `server-search-more` appears whenever session `hasMore`; while loading more it becomes a spinner; failure sets `hasMore=false` and shared retry restarts the query (`lib/features/patients/unified_search_section.dart:260-299`; `lib/data/search/patient_search_session.dart:215-224`, `:322-325`). No-results is deliberately suppressed while `hasMore` remains true (`lib/features/patients/unified_search_section.dart:185-190`).
- Therefore a first global page entirely outside the selected clinic, or shadowed by local keys, can show **zero server cards plus only “عرض المزيد”**. This is not evidence of exhausted results. A 20-hit session assertion cannot certify actual-screen 20+20 or same-name visibility.
- Desktop debt/archive/mode/sort are sent only to local filtering; shared server tail receives just session, local keys and callback (`lib/features/desktop/screens/records_desktop.dart:355-362`, `:983-993`). Session clinic filtering is live, not a new server cursor/query (`lib/data/search/patient_search_session.dart:146-165`). Cold hits do not contain debt/archive metadata (`:44-69`). Do not claim globally applied debt/archive filters or invent debt values for thin server cards. Hand off filter semantics to Agent06 and continuation policy to Agent02.

## Phase3 target and account safety: preserve, do not bypass

- Local selection stores `PatientProfileTarget`, exact target ID and `autoPrint`; scanned/server selection passes explicit ID to the same resolver (`lib/features/desktop/screens/records_desktop.dart:369-389`, `:394-432`). Home preserves child ID plus inherited identity (`lib/features/desktop/screens/home_desktop.dart:1024-1049`).
- Target construction requires a live registry identity and resolved clinic; resulting profile receives exact ID, clinic, normalized identity and autoPrint (`lib/features/patients/patient_profile_target.dart:40-79`, `:83-90`). Do not restore name-only fallback to make hidden namesakes appear selectable.
- Account safety is stronger than query safety: registry open compares context identity/epoch and repository identity after the cold await, validates exact row ID and normalized name (`lib/features/patients/patient_registry_open.dart:23-55`). Normal logout produces `SignedOut`, replacing the home subtree with LoginScreen (`lib/app/providers.dart:1695-1709`; `lib/main.dart:333-338`). Wipe raises account epoch and rebuilds sync context (`lib/app/providers.dart:1494-1508`, `:696-709`).
- Consequently no normal logout/login stale desktop selection is established here. A forced same-mounted repository/context replacement is a valid deterministic safety test, **not** evidence that the normal account UI preserves the pane. Do not add a shell epoch remount without a demonstrated caller path. Agent03/06 should inspect retained search-result account lifetime separately.

## Embedded pane and printing invariants

- Preserve the right master, left detail and nested Navigator (`lib/features/desktop/widgets/split_view.dart:80-84`, `:118-132`, `:191-209`). Search/open fixes belong in callers/shared tail, not a new navigation shell.
- Records context print uses `_select(agg, autoPrint:true)` (`lib/features/desktop/screens/records_desktop.dart:795-801`); target forwards that flag to the profile. Host key includes name/clinic/identity/exact ID/print boolean (`:1058-1063`). Home uses exact target ID and clinic in its panel host key (`lib/features/desktop/screens/home_desktop.dart:1054-1061`).
- Existing limitation: repeated “print same patient” while already in `autoPrint=true` leaves the same host key. Profile autoPrint runs during initial setup, not for another same-target boolean request (`lib/features/patients/patient_profile_screen.dart:753-757`, `:978-985`). The key comment promises more than this boolean achieves. This predates the checkpoint; avoid accidentally worsening normal false→true print remount, and triage repeat-print separately rather than redesigning it during search.
- Desktop preview-before-print is an existing contract, not permission to call the printer directly; m200 source assertions cover the central preview gate (`test/m200_windows_printing_test.dart:101-142`).

## Existing coverage read and what it does not establish

| Existing source | Relevant assertions already present | Gap for this desktop work |
| --- | --- | --- |
| `test/desktop_records_test.dart:57-154`, `:158-207`, `:270-367`, `:437-607` | Actual DentalApp desktop boot; local gateway/open/switch/search, barcode, sort/debt/archive; print action passes autoPrint and preserves shell. | No deferred unified-hit/query/filter race, distinct-ID local/server same-name mix, server paging button lifecycle, or repeated-print identity assertion. |
| `test/m151_home_desktop_test.dart:61-138`, `:228-298`, `:300-342` | Actual Home ledger boot; file-code column/lookup, selection toggle, monetary/analysis filters. | Does not prove same-name profile target propagation or changed-query keyboard focus correctness. |
| `test/m181_identity_isolation_test.dart:82-108`, `:137-149`, `:274-291` | Phone-identity split, no-phone legacy identity and inherited payment navigation. | Logic-level fixtures, not the desktop callback/embedded widget route. Keep these semantics while adding exact-ID UI coverage. |
| `test/m200_windows_printing_test.dart:80-142`, `:145-173` | Source-level preview/result handling assertions; separate PDF generation cases later. | Not a server search/open or actual Records→autoPrint flow. |
| `test/p1_unified_search_session_test.dart:103-169`, `:221-261`, `:304-342` | Session 20/40/45 and duplicate boundary IDs; stale query replies; ID merge; clinic filtering. | No `UnifiedSearchServerSection`/RecordsDesktop rendering: cannot catch name-key suppression, hidden-page button state, or pending registry-open races. |
| `test/phase3_patient_open_test.dart:132-182`, `:204-222` | Target preserves clinic/normalized identity/autoPrint and rejects ambiguity; factory copies fields. | Helper/factory tests do not exercise actual desktop selection or DetailHost. |
| `test/phase3_patient_registry_open_test.dart:53-132`, `:135-173` | Deferred exact-ID registry success, name mismatch and context invalidation; source checks for registry route and pre-await repeated-tap lock. | No changed query/clinic while a real shared section remains mounted. |
| `test/phase3_patient_cards_test.dart:10-20`, `:23-53` | Projected adapter equivalence and thin data. | No file-code/registry identity display or desktop opening assertion. |
| `test/phase3_patient_profile_corrective_widget_test.dart:100-147`, `:171-201`, `:334-409`, `:413-489` | Existing overridable history, fonts, PDF-ready/export seams; embedded actual profile and suspended-export safety cases. | Embedded host fixture is a Row, not RecordsDesktop or HomeDesktop/DetailHost; use it as a seam reference, not proof of desktop wiring. |

`test/m399_ui_identity_test.dart:78-127`, `:137-165` is an additional useful actual-Records harness with explicit registry IDs and a navigation observer. Its same-name duplicate-code tests are a FileCodesSection flow (`:372-421`), not search-tail coverage.

## Minimal proposed ownership (after shared contract agreement)

1. **Desktop implementer:** `lib/features/desktop/screens/records_desktop.dart` plus a new dedicated `test/phase4_desktop_search_test.dart`. Owns local ID/key/file-code plumbing, open-intent scope input and local keyboard reset; preserve scanner, archive keys, context menus and panes.
2. **One shared search UI implementer, not parallel desktop/phone writers:** `lib/features/patients/unified_search_section.dart` plus shared section test. Owns identity-based suppression and stale awaited-open invalidation. Agent04/05 submit callers to this owner; neither independently edits the shared file.
3. **Identity/local-data owner:** shared `ClinicPatientRow`/thin identity enrichment contract and providers/adapters, selected from Agent01/07 evidence. Desktop consumes it; do not preload histories or patch aggregation heuristics here.
4. **Session/scope owner:** session/continuation and account/filter invalidation as agreed by Agent02/03/06. No overlapping edits with desktop/shared section owner.
5. **Optional isolated follow-up only if approved:** `lib/features/desktop/widgets/desktop_table.dart` plus `test/phase4_desktop_home_search_test.dart` for existing Home keyboard retargeting; `lib/features/desktop/screens/home_desktop.dart` needs no confirmed opening rewrite. `split_view.dart` requires no redesign or defensive changes for the demonstrated races.

## Deterministic actual-screen test seams to add later (not run)

- Mount real `DesktopRecordsScreen` under `UncontrolledProviderScope`/RTL MaterialApp at 1600×1000, following `test/m399_ui_identity_test.dart:103-127`; seed explicit registry IDs and child rows. Use a separate full DentalApp smoke following `test/desktop_records_test.dart:57-154` to retain DesktopShell assertions.
- Existing production seams suffice: override `reposProvider`, `localDbProvider`, `transportProvider` (used by `syncContextProvider`, `lib/app/providers.dart:696-705`), `cloudConfigProvider` and `syncEngineProvider`. Enable/reset `syncFlags.coldNameSearch` deliberately (`lib/data/sync/feature_flags.dart:56`, `:83-88`, `:136`). A deferred fake engine pattern already exists at `test/phase2_record_save_test.dart:111-121`; for real merge integration, gate `ColdPatientReadTransport.searchPatientsByName`, called at `lib/data/sync/engine.dart:624-639`. No new product dependency or test-only screen replacement is necessary.
- **Identity visibility:** local A + remote B/C with equal normalized name, same clinic and distinct exact IDs/file codes; assert A/B/C each shown once, correct code per card, no history call during display. Repeat with a same-ID local/server A to assert one card. Include remote blank clinic to exercise the wildcard suppressor. Inspect actual profile widget `patientId`, clinic and identity on each click, not just its displayed name.
- **Open-intent race:** hold registry completer after tapping `server-hit-A`; enter nonempty B through `dr-patient-search`, pump beyond 280/300 ms, then release A. Assert B remains in the field and target A is not newly selected. Repeat clinic-open → `dr-clinic-open-back` and a supported live scope change. Control case: unchanged query/scope opens exact A in the existing left DetailHost. Repeat taps should start one registry request.
- **Context safety:** with the real section mounted, hold registry lookup, replace/invalidate context/repositories, release lookup and assert no selection. Also exercise normal logout separately through the app, asserting the Records widget unmounts; do not confuse those two lifetimes.
- **20+20 visible state:** return 21 thin hits initially, gate continuation; inspect `server-search-more`, tap, assert spinner/no second concurrent request, release and assert expected ID set. Include equal-name distinct IDs, boundary overlap, an entire off-clinic page and an entire locally suppressed page. Assert More remains reachable until true exhaustion and no false no-results while continuation exists; add offline/error/retry separately.
- **Selection/key stability:** seed two same-name phones, identify cards by agreed exact-ID hooks, verify only clicked identity is highlighted and each opens its own profile. Focus row, change sort/debt/archive, press Enter and assert cleared or identity-retained focus per agreed contract. Cover Home query-submit-Enter using `desk-search-home.ledger` (`lib/features/desktop/widgets/desktop_table.dart:714-718`) rather than a helper-only table filter test.
- **Pane/print compatibility:** actual Records context print must yield exact profile ID/identity/clinic and `autoPrint=true` while master search stays present. Verify normal patient switch resets nested navigation but does not push a root route. For PDF effects reuse existing `patientProfilePdfExporterProvider`/font/history seams from the corrective widget fixture, retaining real profile construction. m200 preview behavior remains unchanged. Treat repeated same-target print as its separately triaged old limitation.

## Parent handoff

Priority: (1) ID-safe local/server visibility, (2) superseded registry-open intent, (3) visible local file code and deterministic identity hooks, (4) actual-screen paging/filter state and keyboard focus. Account stale-context checks are existing protections to preserve, not a reason to add a parallel opener. All listed tests are proposals/source inventory only; this report makes no execution, passing-suite or performance claim.
