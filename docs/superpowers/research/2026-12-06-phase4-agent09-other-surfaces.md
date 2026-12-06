# Phase 4 discovery — Agent09: debt and auxiliary surfaces

## Scope and evidence

- Read-only source/test inspection against `docs/superpowers/specs/2026-12-06-phase4-search-discovery.md:5-15,30-36` and the approved roadmap `docs/REPAIR_ROADMAP_2026_12_AR.md:17-20`.
- Only this report is authored. No product/test/migration changes, execution of Flutter/analyzer/performance/test commands, nested agents, dependency changes, or Git publication operations.
- Findings below are source-grounded, not runtime reproduction or production SQL verification. Phase 3's uncommitted identity/opening changes are treated as the current frozen baseline.
- The existing source/test comments named “ف4”, “Phase 4.1”, “p4”, etc. predate this roadmap discovery; their names do not establish that the approved roadmap Phase 4 is accepted.

## Inventory and scope boundary

| Surface | Source/entry point | Contract and Phase 4 relevance |
|---|---|---|
| Phone cloud debts | `lib/features/finance/debts_section.dart:1047-1060` | Opens shared panel with a snapshot of `debtsClinicFilterProvider`; passes clicked `patientId`, name and clinic into shared profile opening. Relevant: same-name identity/file-number display, 20+20, cancellation, scope/error/retry. |
| Desktop cloud debts | `lib/features/desktop/screens/debts_desktop.dart:673-704` | Same panel in a dialog instead of a sheet. Same search session, no second desktop cloud implementation. |
| Shared cloud debt logic/UI | `lib/features/finance/debts_cloud_search.dart:20-125`; `lib/features/finance/debts_cloud_search_panel.dart:101-164,179-209,386-405` | Existing **debt-specific** session; debt IDs, date/ID cursor, name/date/status/clinic criteria; results are display-only and open a patient by its separate patient ID. |
| Local phone debt filter | `lib/features/finance/debts_section.dart:78-94,121-151,197-232,633-646,699-739` | Filters already-loaded active debts by raw name/ASCII phone digits + clinic; 280 ms debounce; no name deduplication and no remote paging. Local rows show name/treatment/payment, not registry file number. |
| Local desktop debt filter | `lib/features/desktop/screens/debts_desktop.dart:77-121,164-195,219-226,964-979` | Same raw-name/phone matching and active-debt/clinic rules, immediate controller filtering; selects a debt detail, not a patient-search hit. No registry file number on list row. |
| Treasury movement table | `lib/features/finance/treasury_tables.dart:195-220,283-314,604-619` | Local name/title + payment filter over supplied transaction rows. It also determines printed rows/totals; name tapping here reveals full text, not profile navigation. **Not** global patient discovery; do not impose patient 20+20 or alter finance calculations. |
| Treasury prosthetic cases | `lib/features/finance/treasury_tables.dart:887-903,1272-1278,1702-1718` | Local name filtering of supplied cases; printing uses the same filter. A separate name action opens shared patient profile with `c.patientId` and clinic. Phase 4 relevance is safe navigation/disambiguation only, not converting case filtering into patient search. |
| Analysis registry | `lib/features/finance/analyses_registry.dart:47-68,382-437,475-522,807,1085`; `lib/features/finance/analyses_filter.dart:37-55,148-157` | Local analysis-record filter, normalized name **or analysis/service**, with payment/clinic criteria. Default **50-row drawing window**, reset on query/payment/clinic change (`analyses_registry.dart:700-702,741-743`), is not a server patient-search page. Existing registry target resolver receives clicked patient ID + inherited identity. Preserve filter/totals/drawing semantics. |
| Phone daybook/daily income | `lib/features/records/daily_income_screen.dart:292-316,1046-1073`; `lib/features/records/home_logic.dart:1656-1712` | Raw-name local ledger filter plus clinic/payment/period; includes nonpatient expense rows. Shared target resolver protects profile opening. Not global patient search; do not modify mixed-payment projection/formulas. |
| Desktop daybook/daily income | `lib/features/desktop/screens/home_desktop.dart:314-318,386-393,512-518,1045-1059` | `DesktopDataTable` searches name + **registry-ID-derived file number** + clinic/service in supplied ledger rows. File numbers intentionally stay blank without exact patient identity. Shared target resolver/embedded host protects navigation. Existing desktop/phone filter breadth differs; record as parity context, not authorization to broaden finance behavior. |

The local debt filters currently neither normalize Arabic names nor fold Arabic/Persian phone digits, unlike unified patient search and normalized cloud debt name search (`debts_cloud_fake.dart:49-60`; latest debt SQL below). This is an existing **different matching contract**, not evidence that a same-name patient is deduplicated away. A normalization/file-number extension here needs an explicitly scoped acceptance decision; no finance-filter rewrite is necessary to fix the cloud debt findings.

## Grounded findings, prioritized

### D09-1 — Search-result scope is not tied to the active context (high; lifecycle gap)

**Evidence:** `debts_cloud_search_panel.dart:102,111-124` resolves and stores the transport only in `initState`; `:138-144` reads `widget.clinic` only when running a search. The panel does not watch/listen to context or repository changes and has no `didUpdateWidget`. `debts_cloud_search.dart:51-52,65-77,107-122` invalidates only by a new search generation, not account/tenant/membership/clinic epoch. `_open` checks context at **tap time** (`panel.dart:182-200`), not the context that produced the row.

**Consequence:** if the panel remains mounted across a context change, an old response can still populate visible rows, old rows remain available, and More/Retry continue through the latched transport. Rebuilding a panel with a changed clinic can also show a new clinic label (`panel.dart:262-265`) while retaining old rows until an explicit search. Normal entry points pass a clinic snapshot; that snapshot alone is not a bug if deliberate and labelled, but account/membership changes must still invalidate results. No claim here that a particular production logout flow keeps the dialog mounted; that needs a lifecycle acceptance test.

**Narrow fix/ownership:** debt panel/session owner binds row provenance and request lifetime to the established active-context/scope contract; invalidate/clear before accepting results, paging, retrying, or opening after scope changes. Coordinate scope semantics with Agent06. Editing `PatientSearchSession` alone cannot fix these debt paths.

**Acceptance:** gated first page and gated More; replace context/repositories or invalidate epoch before completion; no old rows or open callback; fresh scope starts at first cursor. Rebuild with clinic A→B during a request; do not append A rows under B. Test membership invalidation even if query text remains identical.

### D09-2 — Debounce delays invalidation; no in-flight cancellation/disposal contract (high for roadmap cancellation)

**Evidence:** `panel.dart:154-157` only schedules `_run` after 300 ms; generation advances at `debts_cloud_search.dart:65-67`, after the debounce. During that interval a previous request can finish as current and old rows remain clickable. `panel.dart:126-131` cancels only the timer/controller. `debts_cloud_search.dart:42-125` has no cancel/dispose operation; `debts_cloud_transport.dart:173-175,207-225` exposes no cancellation handle and posts an ordinary HTTP request.

**Consequence:** generation rejection works **after a replacement search starts**, not immediately when intent changes; dismissal cannot stop already-started work or mark its session disposed. `mounted` checks avoid the ordinary post-await `setState`, but do not cancel transport work. A delayed registry open can also complete for a row whose search criteria were replaced: `_open` validates context but does not compare a captured search generation (`panel.dart:179-208`).

**Narrow fix/ownership:** debt session/panel owner adds immediate invalidation on input intent and disposal; transport owner supplies the agreed cancellation mechanism where supported. Keep the debt result/cursor type, do not replace it with patient hit semantics. Coordinate shared cancellation vocabulary with Agent03; shared patient-session cancellation changes are not automatically wired here.

**Acceptance:** finish A's request between typing B and the 300 ms deadline (including B becoming unrunnable); A never becomes current. Close the panel with a request outstanding; no publication/navigation, and assert cancellation at the supported boundary. Replace criteria while a cold open awaits; specify and test whether the old selection is rejected (recommended) rather than silently navigating after the result list changed.

### D09-3 — Failed More cannot retry its cursor; “retry” clears successful pages (medium)

**Evidence:** `debts_cloud_search.dart:80-85` derives the next cursor from `rows.last`. `_fetch` preserves already-loaded rows on failure but sets `error = true; hasMore = false` (`:114-117`). UI retry calls `_run` (`panel.dart:218-229`), which invokes `search` (`:146-151`), clearing rows/seen/cursor state (`session.dart:65-72`). More is guarded off by `hasMore` (`:81-82`). While retry-More is pending, prior `error` is not cleared until success (`:93,113`), so state also cannot represent a clean continuation retry today.

**Consequence:** after 20/40 good rows and a transient continuation failure, the only offered recovery is restart from page one and re-walk already-seen pages. Empty is correctly distinct from error, but continuation recovery is incomplete.

**Narrow fix/ownership:** existing debt session + panel; retain attempted continuation cursor and distinguish initial/replacement retry from More retry. Preserve successful rows and do not change debt calculations or import results locally.

**Acceptance:** page one 20; More throws; Retry uses exactly the failed date/ID cursor and same criteria, keeps 20 visible, then reaches 40 unique rows. Repeated More/retry taps issue only one request. A filter change discards the failed cursor and starts a new query.

### D09-4 — File number can be borrowed from an unrelated same-name registry patient (high identity-display defect)

**Evidence:** latest checked-in definition `supabase/migrations/0124_isolation_other_functions.sql:768-792` returns `s.pid` unchanged but obtains `file_code` from a lateral join permitting **ID OR trimmed name**, choosing one patient by ID priority then `p.id`. Earlier source `0112_search_debts.sql:147-157` has the same fallback. Fake implements the same fallback at `lib/data/cloud/debts_cloud_fake.dart:122-141`. UI renders this as `ملف …` (`panel.dart:397-402`).

**Counterexample:** debt carries a nonempty missing/deleted patient ID P2, while live P1 has the same name and a file number. Row still targets P2, yet displays P1's file number. With a blank ID and multiple live same-name rows, one arbitrary file number is displayed even though registry opening later rejects the blank target. No amount of client name deduplication repair establishes that file number's identity.

**Narrow fix/ownership:** server-search/identity owner (coordinate Agent08/Agent01) must make file-code provenance identity-safe, with null/unavailable/ambiguity rather than borrowing another patient's code. A client can display an honest unavailable state, but cannot repair a wrongly attributed server code. Any future SQL change must follow approved migration ownership; this discovery does not modify or deploy SQL, and does not alter totals/status derivation/tenant filters. Latest checked-in definition uses `app_private.my_tenant()` (`0124:744,785`), not the older `auth.uid()` predicate; do not regress this while changing the projection.

**Acceptance:** exact P2 wins among same names; P2 missing/deleted never displays P1's code; blank ID + two same-name patients never invents one code; displayed nonempty file code always belongs to the row's verified patient identity. Cover fake and real SQL contract, not fake-only insertion order.

### D09-5 — Safe open correctly refuses a wrong ID, but a cold same-name target can be unreachable (medium; shared registry boundary)

**Evidence:** `panel.dart:184-208` calls shared `ensurePatientRegistryIdentity` with the clicked `row.patientId` and name, then opens only when ready. `lib/features/patients/patient_registry_open.dart:23-56` refuses empty ID/name, requires the exact registry ID and normalized name, and rejects stale context. The cold callback remains **name-only** (`panel.dart:195-196`; `lib/data/sync/engine.dart:624-640`; `lib/data/cloud/supabase_transport.dart:417-427`). Latest name RPC is raw `ILIKE`, ordered by txid and capped at 50 (`supabase/migrations/0124_isolation_other_functions.sql:357-376`); fake also caps 50 (`lib/data/sync/fake_server.dart:744-774`).

**Consequence:** a valid clicked debt's patient outside the first 50 same-name registry matches cannot be confirmed by repeatedly issuing this lookup. Raw spelling differences between historic debt name and live registry name can similarly fail a cold lookup although the helper's local normalized-name check would allow them. Current behavior fails **closed**, not a wrong-patient open; generic connectivity retry (`panel.dart:201-205`) may falsely suggest a retryable network issue for a deterministic missing/renamed/capped target.

**Narrow fix/ownership:** share exact-ID registry confirmation/hydration semantics with the existing patient-opening owner (Agent01/Agent05), preserving the Phase 3 registry-only/no-history-fetch rule. Do not fall back to a same-name patient, fabricate registry rows from debt data, or load full histories. A shared helper/hydration fix can benefit both surfaces; a `PatientSearchSession`-only paging fix cannot.

**Acceptance:** cold P51 among >50 identical names opens **P51** or gets a precise non-connectivity failure until exact-ID resolution is provided; no other same-name profile opens. Also missing ID, deleted target, normalized-name variation, account change during cold open, repeated taps, and zero history fetches. Distinguish real absence/identity mismatch from transport outage in retry messaging where outcome data is available.

### D09-6 — Non-list “success” is silently reported as zero matching debts (medium; error/empty boundary)

**Evidence:** `lib/data/cloud/debts_cloud_transport.dart:238-245` maps any non-list RPC response to `const []` and silently skips non-map entries in a list. `debts_cloud_search.dart:108-113,118-122,59-60` then marks the search completed successfully and can show no-results. HTTP errors do throw (`transport.dart:226-234`), so this issue concerns malformed successful responses, not ordinary offline exceptions.

**Narrow fix/ownership:** debt transport owner validates response shape and reports a protocol/unreachable failure, preserving empty array as the legitimate empty result. Do not modify `safeDebtNum` or financial fields as part of shape validation.

**Acceptance:** actual `[]` → empty, thrown offline/HTTP failure → error + retry, successful `{...}`/null/non-row payload → error rather than “no matching debts”. Decide row-validation strictness explicitly; do not silently certify an incomplete page as complete.

### D09-7 — Duplicate-only server pages can leave More stuck on the same cursor (medium; defensive progress)

**Evidence:** `debts_cloud_search.dart:83-84,108-111` calculates `hasMore` from raw length, deduplicates by **debt ID**, but derives the next cursor only from the final **visible** row. Existing adversarial `_SamePageTransport` ignores the cursor (`test/p4_debts_cloud_search_test.dart:156-163,279-294`) and proves only that row count stays 20. When that transport repeatedly returns 21 already-seen rows, `hasMore` stays true and the cursor remains unchanged indefinitely.

**Narrow fix/ownership:** debt session owner specifies forward-progress/repeated-page behavior and tests it. Preserve correct `(date DESC, debt id ASC)` ordering; do not introduce patient-name deduplication or deduplicate different debts for the same patient. Coordinate common progress invariant with Agent02, not a replacement patient cursor.

**Acceptance:** repeat full same page or overlap a boundary; no duplicate debt rows, no unbounded identical More request loop; expose a bounded retryable protocol failure or use a validated advancing raw cursor. On a healthy immutable 45-row dataset retain 20→40→45, including tied dates and empty dates.

### D09-8 — Initially missing transport is permanently latched even after recovery (medium; retry lifecycle)

**Evidence:** `_session` is `late final`, constructed from `_resolve()` once (`panel.dart:102,111-123`); session `_transport` is final (`debts_cloud_search.dart:43-46`). Retry invokes `_run`, not `_resolve` (`panel.dart:225-228,146-151`). A null transport always throws (`session.dart:92-95`).

**Consequence:** when the initial engine/channel resolution is unavailable but becomes available while the panel remains mounted, Retry cannot recover without closing/reopening it. This does **not** mean ordinary offline→online fails when a valid reusable transport was already resolved.

**Narrow fix/ownership:** debt panel/session owner resolves against the current allowed context for a new attempt, coordinated with D09-1, not an unguarded transport swap across scopes.

**Acceptance:** mount with unavailable channel, first search errors without empty; make channel available in the same permitted context; Retry obtains it and succeeds. Change context while doing so; old results/transport must not be reused.

## What is already correct and must not regress

- Cloud debt identity deduplication uses **debt ID**, not normalized patient name (`debts_cloud_search.dart:49-50,110-111`). Two same-name patients and multiple distinct debts for the same patient must all remain visible. Do not reuse patient-ID deduplication for debt rows.
- Default request is 21 rows, displays 20 and infers continuation by lookahead (`session.dart:43,105-109`; `transport.dart:33-34`). Healthy server keyset is date descending then debt ID ascending (`0124_isolation_other_functions.sql:799-803`); More passes date and ID together (`session.dart:83-84`).
- New explicit search resets rows/seen/hasMore, so status/date changes via `_run` reset paging (`session.dart:65-77`; `panel.dart:166-177,299-307,329-332`). Old generations are ignored after a new search starts, including errors/finalization (`session.dart:107,115,119-122`).
- Empty state requires completed successful runnable search (`session.dart:36-39,59-60,73-76`); null channel/thrown failure gets error instead (`:95,114-122`). Offline and other failures currently share one honest generic error; they are **not** separate typed offline/unreachable outcomes. Preserve error≠empty and do not call intentional idle “no results”.
- Results are display-only; neither search nor More imports debts/patients. Profile opening uses the frozen shared exact-registry check, and call sites carry the clicked patient ID (`panel.dart:188-208`; `debts_section.dart:1055-1059`; `debts_desktop.dart:679-683`). Current shared opener/target resolver refuses ambiguous targets rather than selecting the first same-name patient (`lib/features/patients/open_patient_profile.dart:46-67`; `patient_profile_target.dart:29-52`).

## Coverage inventory (inspection only)

| Existing test | What it covers / limit |
|---|---|
| `test/p4_debts_cloud_search_test.dart:97-131` | Display-only search/More; local counts unchanged; file code from an existing exact ID. Does not challenge missing explicit ID plus same-name fallback. |
| `test/p4_debts_cloud_search_test.dart:133-163` | 20→40→45 unique debt IDs; repeated-page negative checks row count only, not progress/cursor termination. |
| `test/p4_debts_cloud_search_test.dart:165-225,247-275` | Status/clinic/date filters, initial error≠empty, null channel, unrunnable query, late A after explicit B search, query parameter normalization. No panel debounce-window, disposal/cancellation, context invalidation, continuation retry, or transport-recovery coverage. |
| `test/app_skeleton_and_pagination_test.dart:712-747` | Debt pageSize+1 sentinel, exactly 20 and 21 rows. Patient cancellation assertions immediately above (`:700-705`) concern **PatientSearchSession**, not debt cancellation. |
| `test/phase3_patient_registry_open_test.dart:31-133,135-173` | Shared helper local/cold exact identity, normalized name, mismatch and stale context; source guards ensure both debt/unified use registry search and lock repeated taps. Not a mounted debt-panel race/scope/UI test or >50-match cold target test. |
| `test/m43_debt_card_search_test.dart:108-169` | Records patient-search name/phone menu and profile debt-card fields/installments. Despite filename, it does not exercise debt-list filter or cloud panel search. |
| `test/m475_server_search_test.dart:60-119` | Separate patient paged-search, phone/file lookup and offline/cache behavior, not the debt RPC/session. |
| `test/p1_unified_search_session_test.dart:103-163,221-302,331-380` | Unified patient paging/duplicate/stale/error/retry/offline/clinic/debounce contract; useful shared acceptance patterns, but does not execute DebtsCloudSearchSession. |
| `test/p4_orphan_debt_cards_test.dart:1-17,162-210` | Patient-card creation/orphan filtering and financial parity. Keep as regression protection; do not change full debt/identity-context rules to fix search. |

## Proposed narrow ownership / acceptance handoff

1. **Debt session + shared panel owner:** `lib/features/finance/debts_cloud_search.dart`, `debts_cloud_search_panel.dart`; extend existing debt session, not a third search stack. Own immediate intent invalidation/disposal, result-scope binding, continuation retry/progress, channel recovery, phone/dialog parity. Extend `test/p4_debts_cloud_search_test.dart`; add a dedicated mounted-panel widget test file only after the freeze is lifted and ownership assigned.
2. **Debt transport/server owner:** `lib/data/cloud/debts_cloud_transport.dart`, `debts_cloud_fake.dart`, and any later explicitly approved SQL migration/rollback. Own cancellation boundary/response validation and identity-safe file-code projection; retain latest tenant isolation and all finance expressions verbatim. Agent08 coordinates server ownership; no discovery SQL edits or execution.
3. **Shared registry-opening owner:** `lib/features/patients/patient_registry_open.dart` and the already-approved registry-only hydration boundary, coordinated with Agent01/Agent05. Exact-ID confirmation and outcome clarity benefit both unified patient and debt entry points. Do not opportunistically broaden `engine.dart`, fetch full histories, or change financial linkage rules.
4. **Local surface owner, only if parent includes this in Phase 4 acceptance:** phone/desktop debt file-number display should use the established exact-registry-ID batched lookup pattern (desktop daybook reference `home_desktop.dart:314-318`), not name lookup. Cover two identical names in the same clinic, distinct file codes/IDs, missing code honest state, selecting each exact profile. No new finance formulas, global repository scans per keypress, local 20+20 conversion, or changed name/phone semantics without an explicit decision.
5. **Do not expand this phase:** treasury transaction/prosthetic-case, analysis name/service, and daybook row filters remain local domain filters. Reuse the shared safe patient-opening target where they navigate, but leave totals, print scope, payment projection, analysis 50-row draw window, and full debt-context rules intact. Profit/server-finance work belongs to roadmap Phase 5, not this repair.

**Decision summary:** a patient-session fix alone addresses none of the debt-session lifecycle/paging/transport issues. Repair the **existing separate debt session** using aligned invariants. Shared identity/registry-opening improvements can be reused; debt keys, debt pagination, finance filters and display-only behavior must remain domain-specific.
