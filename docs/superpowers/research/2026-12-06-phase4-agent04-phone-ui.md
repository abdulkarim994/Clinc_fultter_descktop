# Phase 4 / Agent04 — phone search integration inventory

Date: 2026-12-06. Scope: phone records/patients/clinic search and its shared server-result section; desktop belongs to Agent05.

## Evidence and constraints

- Read-only discovery against the working-tree sources, not a clean committed baseline. No Flutter, analyzer, tests, performance probes, dependencies, generated files, staging, or commits were run/changed. Only this report was written. Findings below are source-traced reachable cases, **not newly executed reproductions**.
- Contract: `docs/superpowers/specs/2026-12-06-phase4-search-discovery.md:7-15,30-36`; roadmap `docs/REPAIR_ROADMAP_2026_12_AR.md:18`: unified identity, visible file number, 20+20, cancellation, pages/filters; no hidden same-name patient or cross-page loss/duplication.
- `patients_tab.dart` contains two NUL characters. The normal read tool rejects it as binary; inspected with read-only .NET `File.ReadAllText`, splitting on LF and preserving original bytes on disk. No encoding repair was attempted. Its line references below use the original file's LF boundaries. No `AGENTS.md` was found by the workspace glob.
- There is **no `clinics_tab.dart` or separate phone records search widget** in the checked `lib` inventory. The phone shell's `active == 'clinics'` (displayed as records) selects `PatientsTab`: `lib/features/shell/app_shell.dart:459-463`. `PatientsTab` chooses `_ClinicsLanding` or `ClinicPatientsScreen` using `openClinicProvider`: `lib/features/patients/patients_tab.dart:756-765`. This is the actual owning phone seam; do not implement against an assumed extra tab.

## Priority findings

### P1 — actual phone callers hide distinct same-name server patients

Both callers pass **normalized name + clinic**, not registry patient IDs:

- Landing: `lib/features/patients/patients_tab.dart:1252-1257`, from every displayed `LandingResult`.
- Clinic: same file `1955-1961`, from every displayed `ClinicPatientRow`.
- `unifiedLocalKey` constructs `normalizeSearchName(name)|trim(clinic)` (empty clinic becomes `*`): `lib/features/patients/unified_search_section.dart:43-48`.
- `_shownLocally` suppresses any server hit sharing that key; when the server clinic is blank it suppresses by any local clinic with that normalized name: same file `109-114,180-184`.

Reachable case: local patient A has a visit under name N/clinic C; server patient B has a different `id` and file code but the same normalized N/C. Local A is in `results`/`filtered`; both A's and B's server rows satisfy the same local key and disappear. Loading another server page never reveals B while A's local card remains. Phone/identity suffixes in the local cards do **not** affect this suppression. This is established caller wiring, not merely a suspicious helper or session-only behavior. It directly violates Phase 4's same-name acceptance criterion.

### P1 — one scroll view is not one ordered result set, nor 20+20 visible results

- The app session factory supplies **neither `localSearch` nor `onCancelInFlight`**: `lib/features/patients/unified_search_section.dart:59-73`. Thus production local cards are not `PatientSearchSession.hits` and its ID merge is not the phone integration merge.
- Landing builds local `results` independently (`patients_tab.dart:889-950`), renders all those cards first (`1154-1251`), and appends the server section (`1252-1258`). Clinic does the same with `filtered` (`1692-1699,1929-1962`). The server section iterates `session.serverHits`, not a globally merged/ranked list (`unified_search_section.dart:180-184,206-243`).
- Landing name/phone results stop at **15**, with no local continuation: `lib/features/patients/patients_logic.dart:1012-1016,1265-1269`. File-code results are prepended and may add cards beyond 15 (`patients_tab.dart:937-950`).
- Clinic name search uses `clinicQueryTopRowsProvider`, which invokes `clinicQueryRowsTop` with its default `need = 40`: `patients_tab.dart:654-670,1662-1675`; `lib/features/patients/scoped_list_rows.dart:300-350`. This is a candidate batch, **not an exact 40-card cap**: it initially fetches 80 ranked names, expands if filters require it, and returns all built cards; the screen does not `take(40)`. There is no local search continuation state. `_hasMore` is only the separate empty-query activity pager.
- Consequently a weaker local match can precede a stronger/exact server-only match. A server page can contribute zero visible new cards (name suppression or clinic filtering) while its cursor advances. The control means “next 20 fetched server rows”, not “next 20 visible unified matches”. The session's own `hits` order is server then remaining local (`patient_search_session.dart:152-171`), which is not what either phone caller renders.
- Clinic's header count is `filtered.length` (and local `totalNames` only in non-search paging), never the visible server count: `patients_tab.dart:1750-1753`. Server section has no loaded/total label.

### P1 — local file-code suggestions discard the exact holder identity

- Landing gets registry `codeRows`, includes their names/IDs when building its map, then creates suggestions: `patients_tab.dart:892-908,937-949`.
- `fileCodeSearchResults` looks up **all aggregate cards by normalized name**, not the matched registry `id` or that holder's phone: `lib/features/patients/patients_logic.dart:937-960`.
- Reachable case: same name N, clinic C, two phone identities A/B, only A has code `150AB`. `extraNames` fetches the histories of N; `fileCodeSearchResults([A], map)` emits both aggregate cards A and B. Thus B can be suggested for A's file code. This is not incorrect registry navigation (unique phone resolution still protects opening); it is incorrect result membership before navigation. Same-name, same-phone, distinct registry IDs can instead collapse to one aggregate and later fail ambiguous opening.
- Existing `m392_ui_polish_test.dart:139-170` checks two **different names** sharing a code, duplicate input rows, and no-history omission. It does not witness this same-name/different-code case.

### P1 — local search cards have no visible file code or exact-ID contract

- `PatientAgg` carries name/clinic/conditional phone identity and money/history aggregates, but **no registry ID or file code**: `lib/features/patients/patients_logic.dart:370-474`; `LandingResult` adds only clinic (`965-970`).
- Landing local subtitle displays conditional phone, visit count and date, not file code: `patients_tab.dart:1183-1218`. Clinic local card does the same: `2034-2081`. A server row with that patient's real file code can be suppressed by its local card, removing the only search-result file-code display.
- Server cards correctly use the received `h.fileCode` only when nonblank: `unified_search_section.dart:224-231`. `PatientSearchHit.fileCode` defaults to `''`, not a fabricated number (`lib/data/search/patient_search_session.dart:44-68`). Missing code currently yields no “file” fragment; do not invent a value from ID, phone, index, or generator. A deliberate missing-code text policy is an implementation/design decision, not an existing value.
- Minimal data gap to solve: carry a uniquely resolved live registry identity + optional persisted code into the local result view model. Merely adding a file-code widget cannot distinguish aggregate cards that never retained the holder ID.

### P2 — clinic tools affect local results, not server result membership

- Local `debtOnly`/archive settings feed the local provider/filter (`patients_tab.dart:1669-1674,1692-1699,1832-1838`); the server section receives only session/localKeys/hasLocalResults (`1955-1961`). Its thin hit has no debt/archive field, and the session only filters clinic (`patient_search_session.dart:44-73,154-171`).
- Reachable: search for a locally archived patient with archive display OFF. Its local row is removed before generating `localKeys`; the same registry server hit is then shown unmarked. Likewise a no-debt server hit can appear while “debt only” is enabled. This is a filter-membership inconsistency, not a claim that clinic/account authorization is bypassed.
- Mode changes only `setState(phoneMode = ...)` (`patients_tab.dart:1083-1086,1832-1838`); server query/mode/page are not reset. Server search is intrinsically multi-field; a phone-mode query can still append a name/file match. Decide how the approved existing tools constrain unified search instead of silently applying a local-only contract.

## Actual sources, keys, and opening routes

| Surface | Actual local result source | Display identity / Flutter key | Opening identity |
|---|---|---|---|
| Phone records landing | `patients_tab.dart:879-950`: DB flag → `buildLandingSearchMap`; null/disabled → `buildLandingSearchFallbackMap`; `landingSearchResults`; optional `byFileCodePrefix` + `fileCodeSearchResults` prepended | Name + clinic; phone only for split aggregate, then visit/date/money. `patient-card-name` if unique raw name, otherwise `patient-card-name|clinic[|identity]` (`1162-1168`); key changes when same-name membership changes, not immutable patient ID | `resolvePatientProfileTarget(name, phone, clinic, identity)`; **no patientId** (`1228-1247`); unresolved/ambiguous → toast, no navigation |
| Clinic search | Empty default activity view uses 20-name pages (`1637-1661`); nonempty name query uses `clinicQueryTopRowsProvider` (`1662-1675`); phone/fallback uses `clinicRowsProvider` (`1677-1679`); final `filterClinicPatients` | Name, optional phone, history/money, archive badge; `patient-card-name[|identity]` (`1984-1987`), no immutable ID | `_openProfile(name, phone, identity)` (`1992-1998`) → resolver + current clinic, no ID (`2481-2501`); ambiguity → toast |
| Shared appended server rows | `PatientSearchSession.serverHits`, client-filtered clinic, then `_shownLocally` suppression | Name + optional **received** file code + clinic + server origin; stable `server-hit-${h.id}` key (`unified_search_section.dart:206-241`) | `_open`: exact hit ID/name → registry-only hydration/verification, then `openPatientProfileByName(... patientId: h.id, clinic: clinicName)` (`116-162`). No eager history import |

Local source details:

- `buildLandingSearchMap` starts with registry name/phone hits plus activity names, reads matching financial children by names and `patient_id`, constructs `buildPatientMap`, removes orphan-only groups, and expands candidate limit 40→160→640 until sufficient aggregate cards: `patients_logic.dart:1065-1136`. Fallback is scoped too, initially limited to 60 candidates, and returns an empty map on caught failure (`1142-1193`). This is **not** a thin registry-hit adapter into the session.
- Registry-only patients without aggregate-producing visits/prosthetics/debts do not get invented local aggregate cards, even for code suggestions (`fileCodeSearchResults:947-949`; guarded in `test/m392_ui_polish_test.dart:165-170`). A thin server card may still show such a patient online.
- `clinicRowsProvider` uses scoped clinic-name rows when paging is enabled; `clinicQueryTopRowsProvider` watches patient/finance/appointment revisions and supplies archive/debt flags: `patients_tab.dart:577-597,654-671`. Shared local helpers are `lib/features/patients/scoped_list_rows.dart:223-287,300-350`.
- The resolver requires a **unique** live registry candidate after name/phone/identity matching, not first-name selection: `lib/features/patients/patient_profile_identity.dart:20-86`; target creation requires a live exact row and known clinic: `lib/features/patients/patient_profile_target.dart:31-79`. Existing safety should be preserved; lack of ID in local cards is a visibility/openability gap, not authorization to choose an arbitrary same-name row.
- Server registry opening checks account context/repository identity, exact returned ID and normalized name: `lib/features/patients/patient_registry_open.dart:14-56`. It cannot authorize a different result ID returned by the name-based cold lookup. `unified_search_section.dart:120-145` locks repeat taps before await and reports failure with a toast. Its awaited open only checks mounted/account context, not current query/clinic generation; coordinate any pending-selection invalidation with Agent03/Agent06.
- Submitted file codes are a separate exact-holder path: `patients_tab.dart:1008-1023` → `file_code_scan.dart:114-156`; exact row opening carries ID, phone, clinic and identity (`file_code_scan.dart:61-93`). This is safer than suggestion membership and must not be replaced by name-first opening.

## Query, reset, disposal, and 20+20/status behavior

### Wiring

- Landing creates session/controller in `initState`, reseeds a saved query (`patients_tab.dart:825-832`), sends raw text to session immediately, but applies the local query/provider after **280 ms** (`810-821`). External provider changes synchronize controller and schedule session `setQuery` post-frame (`850-863`). Dispose cancels local debounce, disposes session/focus/controller (`835-840`).
- Clinic lazily owns one session whose clinic callback reads `widget.clinicName`; query goes to session immediately and `_query` after 280 ms (`1513-1527`). Controller/listener lifecycle is `1573-1584`.
- Therefore while editing there can be a 280 ms interval of old local cards/keys and a new session query. The UI is not atomically driven by one applied query. Server itself debounces another 300 ms and drops stale responses by token (`patient_search_session.dart:193-203,226-274,315-318`). No actual transport-cancel hook is wired by the app factory; stale-result rejection is not proof of cancelled network work.
- Ordinary clinic navigation **does** reset by unmount: card sets `openClinicProvider = c.name` (`patients_tab.dart:1335-1337`), back sets null (`1713-1717`), changing the child type in `PatientsTab:761-764`. New clinic gets new controller/query/session/page offset.
- There is no `didUpdateWidget` or clinic-keyed child, and `_pageOffset` is initialized once (`1541`) rather than reset on tool/query changes. If a mounted `ClinicPatientsScreen(A)` is directly updated to B, local rows immediately use B but session same-query short-circuit (`patient_search_session.dart:193-196`) does not restart/fetch B; retained raw server pages are merely refiltered by the live callback. **Conditional lifecycle gap**, not a demonstrated ordinary back→choose-B defect: the visible phone route normally passes through landing/unmount. Add a widget witness for direct scope replacement if Phase 4 supports it.
- Shell/account reset has separate existing coverage (`test/m36_ui_state_reset_test.dart:72-188`); do not describe factory `ref.read` closures as complete account cancellation. Agent06 owns the cross-account audit.

### Query type/length distinctions

- Blank trimmed query disables server section entirely (`unified_search_section.dart:175-176`); server starts only at two runes (`patient_search_session.dart:268-270`; `lib/core/search/normalize.dart:98-99`). One-character local search can still render up to 15 landing cards; there is no instruction saying more characters are required and no local-more affordance.
- Name local candidates: registry/activity **contains** search, with existing Arabic normalization (`patients_repository.dart:355-415`); final aggregate fuzzy ranking is local-specific (`patients_logic.dart:1255-1268`). Server bucket order is independent. Do not change normalization to solve UI identity.
- Local phone query strips to ASCII `[0-9]` in landing and clinic helpers (`patients_logic.dart:1077-1080,1241-1250,1438-1443`), unlike server `normalizeSearchPhone` using `normPhone` (`lib/core/search/normalize.dart:81-92`). All-Arabic-digit phone input can yield no local rows but valid server hits; mixed digit forms can search only the ASCII fragment locally. This is a reachable offline/local-vs-online inconsistency. Clinic matches its concatenated `p.phones` with spaces removed, whereas landing normalizes all phone fragments; preserve/explicitly test rather than assume parity.
- Landing code suggestions require `!phoneMode` and `looksLikeFileCodePrefix` (`patients_tab.dart:892-893,937-939`). Prefix recognition is ASCII, nonzero-leading digits, length ≥2; letters are allowed after digits (`patients_logic.dart:910-927`). Prefix query returns max 25 registry rows, sorted by code, no continuation (`patients_repository.dart:799-815`). Arabic digits/QR prefixes/hyphens are not recognized by this suggestion gate, though **submission** accepts normalization and conflict handling (`file_code_scan.dart:109-156`).
- Clinic search has only `onChanged`, no code-suggestion branch or code-submit binding (`patients_tab.dart:1768-1810`). Its local default is name matching, but the shared server may still match a file code/phone. Do not promise equal phone landing/clinic capabilities without an explicit scope decision.

### Server paging and state presentation

- Default `pageSize=20`, requests 21 for lookahead, retains first 20, advances cursor from the raw page's last row, deduplicates fetched IDs (`patient_search_session.dart:96-98,303-307,329-342`). Clinic filtering is after the page is fetched, not passed to transport (`154-171,303-307`). No compensation fetch guarantees 20 visible clinic rows.
- `server-search-more` appears whenever session `hasMore`; press calls `loadMore`; during more-loading the button becomes a small progress indicator (`unified_search_section.dart:284-300`). Section does not auto-fetch more when suppression leaves zero cards.
- First-page loading (including debounce) shows an `AppSkeletonGate`, delayed 180 ms, when no visible server rows (`244-259`). Local results remain separately visible.
- Error always displays for `failure != null`, distinct offline text, plus `server-search-retry` (`260-283`). More-page failures retain already accumulated hits but set `hasMore=false`; retry calls `runNow(query)`, clears all server hits/cursor and restarts from page one (`patient_search_session.dart:223-241,322-326`). It is not “retry only failed next page”. No explicit “previously loaded results retained/reset” explanation exists.
- Empty text only appears when no local cards, no visible server rows, not first-loading, no failure and **no more raw pages** (`unified_search_section.dart:185-190,301-310`). This avoids a false definitive empty during error, but a clinic page with no scoped matches can show only scope notice + More, with no explanation that unseen matches may be in later global pages.
- Local helper failures can collapse to empty maps/lists (`patients_logic.dart:1135-1136,1191-1193`; `patients_repository.dart:310-312,814-815`), whereas section only knows server failure. Thus “no results” is not proof of successful local querying; do not conflate these error channels in a new unified model.

## Existing test witnesses versus source guards (read, not rerun)

| Existing file / line | Kind and what it really witnesses | What it does not prove |
|---|---|---|
| `test/m10_records_section_test.dart:443-499` | **Actual phone screen widget flow**: clinic entry, local debt filter toggled, return to landing, local landing search opens profile | No live unified server section, same-name local/server dedup, 20+20 button, visible code |
| `test/m47_records_identity_test.dart:169-227` | **Actual phone clinic widget**: header/search/tools layout, menu options, typed local query | Menu membership is not server filter membership; the 250 ms pump is shorter than current 280 ms local debounce and assertion only asks existing name is present |
| `test/m43_debt_card_search_test.dart:108-123` | **Actual phone landing widget**: shared hint and phone mode menu/keyboard hint | Does not enter/search a phone or validate normalized phone result membership |
| `test/m90_same_name_same_clinic_test.dart:170-251,332-349,395-422` | **Actual app/clinic-card widget flows**: two local phone-split names visible, separate profile identity opens; fixtures stamped at `232` | Not local+server same-name visibility or opaque duplicate registry IDs; no global unified ordering |
| `test/m36_ui_state_reset_test.dart:72-188` | **Actual account/shell widget flow**: logout/login resets tab/open clinic and doesn't show old clinic | Not same-query in-place clinic replacement or delayed server-result teardown |
| `test/m399_ui_identity_test.dart:158-160,174-249` | **Actual `ClinicPatientsScreen` widget** for patient editing success/failure | Not unified search widget behavior |
| `test/m410_patient_identity_guard_test.dart:261-288` | **Actual profile widget**: explicit PID isolates same-name/same-phone/clinic visit rows | Does not click either phone search result or assert its displayed code |
| `test/m438_patient_identity_test.dart:112-220` | Resolver calls followed by **direct profile widgets**, code/financial consistency after explicit ID | Comment says records source; test constructs resolver/profile directly, not actual landing/clinic search cards |
| `test/p1_unified_search_session_test.dart:103-218,221-348,351-380` | Session/fake-server logic: 20/40/45, ID dedup, ranks, stale completion, errors, phone/file, local merge, clinic; `testWidgets` at `351` uses tester only as fake clock | **Does not mount `PatientsTab`, `ClinicPatientsScreen`, or `UnifiedSearchServerSection`**, so cannot detect caller name suppression, file labels, More reachability, local/server ordering |
| `test/app_skeleton_and_pagination_test.dart:678-709` | Session cancellation-hook injection test | Factory does not supply that hook; test is not production cancellation wiring |
| `test/phase3_patient_registry_open_test.dart:31-133,135-173` | Helper unit tests for ID/name/context; source guards for shared cold open and repeat-tap lock | No shared-section widget click/indicator/error witness |
| `test/m384_file_code_scan_test.dart:83-134,138-231` | **Source guards** for landing submit binding/shared hint/conflict/no-match/read-only behavior | Explicitly described as UI integration in comments, but source assertions are not actual field-submit widget behavior |
| `test/m392_ui_polish_test.dart:139-170,215-249` | Suggestion helper unit tests + source wiring/QR geometry guards | No same-name different-holder-code result membership or rendered local code witness |
| `test/m473_search_equiv_test.dart:177-203,219-243` | Local helper/reference parity + debounce/provider source guards | Not actual local+server screen or visible merged order |
| `test/b1_search_top_parity_test.dart:76-122` | Scoped helper parity, first-40 contract/candidate reads | Not screen continuation or reaching every local search match |
| `test/finance/m315_page_grows_test.dart:90-109,153-193`; `test/app_skeleton_and_pagination_test.dart:400-500` | Repository/provider non-search clinic pagination coverage | Not tapping `server-search-more` or phone unified 20+20 |
| `test/m234_patients_paths_test.dart:212-246`; `test/m470_clinic_cards_scoped_test.dart:420-488` | Source guards: no full-table reads in build, scoped/memoized clinic card wiring | Do not relax these when repairing integration; they do not prove search identity/order |

Search across `test` for `UnifiedSearchServerSection`, `server-hit-`, `server-search-more`, and `unifiedLocalKey` found **no mounted shared-section widget witness**. The shared file is referenced by Phase 3 source guards only. This is an inventory conclusion from the checked tree, not a test-pass claim.

## Minimal owning integration seam / next acceptance witnesses

1. **Phone owner:** the two callers in `patients_tab.dart` (`_ClinicsLanding` and `_ClinicPatientsScreen`), not a new records/clinics tab. Coordinate shared changes in `unified_search_section.dart` with Agent05 rather than fork phone/desktop search.
2. **Small cross-layer boundary:** identity-bearing thin local-result adapter/view model (live registry ID when uniquely known, persisted optional file code, clinic, rank, explicit unresolved identity), joined with the existing session by **patient ID**, not normalized-name suppression. Keep existing aggregate financial values/providers unchanged; unresolved legacy groups must not become proof that every same-name server hit is already present. Agent01/Agent07 should own resolution/search-source contract details.
3. Choose and document **one actual rendered rank/paging contract**; attach local cards to that contract rather than independently prepend 15/candidate batches and call the footer unified. Avoid eager history import or adding a parallel search stack. No schema/dependency change is established as necessary by this phone inventory.
4. Explicitly define tool scope (name/phone/file, debt/archive, clinic) and query/filter generation reset. Ordinary clinic remount behavior is already valid; preserve it. Do not drop safe exact-ID opening merely to keep old name-based keys/tests green.
5. Add **actual phone widget witnesses** before claiming acceptance: (a) local A plus cold/server B same normalized name/clinic, distinct IDs/codes, both visible and B opens B; (b) exact code A never suggests same-name B with different code; (c) local/cold file code and genuinely missing code without invented value; (d) rendered 20→40→last under suppressed/scoped raw pages, no gap/duplicate and usable More; (e) clinic/debt/archive/mode changes during delayed first/more requests; (f) Arabic phone and short query offline/online; (g) first-page versus more-page error/retry; (h) dispose/in-place clinic update with pending selection.

### Search-specific accessibility/error notes (no broad redesign)

- Shared errors/empty/results use ordinary `Text` with no explicit live-region semantics (`unified_search_section.dart:265-279,301-309`); spinner states have no explicit semantic label/value (`233-239,286-293`). Widget semantics witness should verify announcements on async loading/error/added-results rather than assuming visible text is announced.
- Existing landing QR action is an icon-only `InkWell` with 38×36 content and no tooltip/explicit semantic label (`patients_tab.dart:1051-1069`); clinic back similarly uses icon-only `InkWell` (`1713-1725`). Relevant to reaching search/scanning, but not a reason for broad phone restyling. Preserve documented geometry/source guards when adding accessible names or effective targets.
- Same-name rows with missing file codes can render indistinguishable name/clinic/server-origin labels; stable `server-hit-ID` keys alone are not user-visible disambiguation. Do not substitute the ID as a fabricated file number. Decide an honest secondary label only with the identity/data contract.
- More-page retry currently restarts and can visually remove already loaded server rows; current error text does not describe this. Preserve error/offline vs definitive-empty distinction while deciding resumable retry behavior.
