# Phase 4 / Agent 01 — search identity and deduplication

Date: 2026-12-06. Baseline: shared worktree HEAD `bd18d37`, including existing uncommitted Phase 3 corrections. Investigation only; this report is my sole write. No Flutter, analyzer, tests, performance processes, migrations, dependencies, nested agents, commits or Windows-file changes were run/made.

## Mandate and evidence limits

- The approved roadmap requires unified identity, visible file numbers, 20+20, cancellation and page/filter review, with **no hidden same-name patient and no page-boundary loss/duplication** (`docs/REPAIR_ROADMAP_2026_12_AR.md:18`). Discovery preserves registry-safe opening and existing normalization/isolation (`docs/superpowers/specs/2026-12-06-phase4-search-discovery.md:9-15,30-32`).
- Findings below are static, concrete source-path deductions, **not executed reproductions**. I read the existing tests; I do not claim they pass. Phase 3 verifier/source freeze remains untouched.
- Historical comparison used read-only `git show cfa7675:...` / `git diff cfa7675 -- ...`; `cfa7675` precedes the Phase 3 implementation checkpoint. There is no evidence here of live-account prevalence or runtime measurements.

## Executive finding

**High confidence: the session's ID deduplication is not the deduplication actually used between local cards and the server tail.** All three UI callers submit only normalized-name/clinic keys, with no local registry IDs in that comparison. Consequently a valid, distinct server patient is silently hidden by any visible same-name local card in that clinic. A blank server clinic broadens this to *any* local clinic. This is pre-existing behavior, not introduced by Phase 3.

## Findings, in priority order

### F1 — P1: different IDs in the same clinic are hidden by name-only equivalence

Evidence:

- `lib/data/search/patient_search_session.dart:154-165` merges local/server hits by `h.id`; `:329-342` removes repeated server IDs across pages. Distinct IDs survive the session regardless of equal names.
- `lib/features/patients/unified_search_section.dart:43-48` instead defines `unifiedLocalKey(name, clinic)`, with **no ID, phone identity or file code**.
- Its `_shownLocally` at `:109-114` suppresses a hit solely on that key, and `:180-184` filters the rendered tail using it.
- Callers: phone landing `lib/features/patients/patients_tab.dart:1252-1257`; phone clinic `:1955-1961`; desktop `lib/features/desktop/screens/records_desktop.dart:980-993`.
- The app factory `lib/features/patients/unified_search_section.dart:59-73` does **not** inject `localSearch`; UI local cards are independently built, not the session's `_local`. Therefore fixing or testing `PatientSearchSession.hits` alone cannot fix F1.

Concrete reachable source scenario:

1. Local live registry `patient-a`, name `أحمد علي`, clinic `A`, phone `0911`; one local record with that exact `patient_id`, same name/clinic/phone. This produces a local card under ordinary name search.
2. Server returns `patient-a` and `patient-b`, both name `أحمد علي`, clinic `A`, with distinct file codes. `patient-b` need not have local history or a local registry row.
3. Session retains both IDs; UI `localKeys = {'احمد علي|A'}` hides **both**, including `patient-b`. Only `patient-a` is a legitimate local/server duplicate.
4. The same failure holds for spellings that fold together (`أحمد علي` / `احمد علي`, tatweel, repeated spaces), because suppression uses `normalizeSearchName` (`lib/core/search/normalize.dart:60-79`), not identity proof.

**Age:** identical key and `_shownLocally` logic already exist at `cfa7675:lib/features/patients/unified_search_section.dart`; the Phase 3 diff changes opening, not these comparisons or the three caller keys. `PatientSearchSession` has no diff against that baseline.

### F2 — P1: blank server clinic hides distinct IDs across clinic boundaries

- `clinicDisplayName` returns `''` for a blank server clinic, preserves unknown nonblank clinic IDs, and only trims configured-name matches (`lib/data/search/patient_search_session.dart:78-87`). There is no external clinic UUID/name inference here: `clinicKeyFor` is literally trim (`lib/data/repositories/patients_repository.dart:74-83`).
- `_shownLocally`'s second branch then accepts **any** local key beginning with the normalized name (`lib/features/patients/unified_search_section.dart:111-114`). A local `أحمد علي|A` hides server `patient-b / أحمد علي / clinicId=''`, whether or not that patient belongs to the local card.
- Blank clinic is representable in real RPC output: migration `supabase/migrations/0110_search_patients_v2.sql:143-152,211-217` coalesces missing `sync_rows.clinic_id` to `''` and selects registry rows independent of local treatment history.
- With explicit nonblank `A` versus `B`, this particular comparison **does not hide** the second patient; `B` remains visible in an unfiltered search. In clinic-filtered searches, the session separately excludes `B` and blank clinics (`patient_search_session.dart:160-165`); that is scope filtering, not evidence of F2.
- A local blank-clinic key is **not** a wildcard for every nonblank server clinic: the broad fallback is asymmetric and activates only when the **server** clinic is blank.

**Age:** pre-Phase 3, same historical comparison as F1. Whether blank clinic represents genuinely unknown location versus incomplete registry metadata is unknown; do not guess it from a local namesake.

### F3 — P1 design constraint: a local aggregate is not one proven registry ID

- `PatientAgg` exposes name/clinic/phone split identity, not a registry patient ID (`lib/features/patients/patients_logic.dart:366-408`). `LandingResult` also carries only the aggregate and clinic (`:965-970`).
- `buildPatientMap` groups by raw trimmed name/clinic and splits only when that group has at least two distinct resolved nonblank phones (`:660-701`). It does **not** split by existing child `patient_id`. Distinct IDs with the same name and absent/equal phone can inhabit one aggregate.
- The local split state is `identity=''` (unsplit), `p:<normPhone>` or `none`, not a global PID (`:321-342,392-397`). Raw phone display is deliberately distinct from canonical comparison (`:399-415`). Parent-link identity resolution is row phone, minted `p:` phone, then typed parent links (`:149-169`).
- Local card opening resolves a registry identity later: phone landing `patients_tab.dart:1228-1247`; desktop `records_desktop.dart:369-389`; clinic `_openProfile` `patients_tab.dart:2487` onwards. These pass name/phone/identity/clinic, not a retained exact PID.
- `resolvePatientProfileSource` trusts a live exact ID with normalized name match first, otherwise filters **all** same-name registry candidates by supplied phone/identity and requires exactly one (`lib/features/patients/patient_profile_identity.dart:34-85`). It has **no clinic argument**. `resolvePatientProfileTarget` passes clinic as navigation scope after source resolution, not as a source-candidate filter (`patient_profile_target.dart:31-56`).

Reachable amplification of F1: two local registry rows `patient-a` and `patient-b` with the same name and blank phones, one local same-name card in `A`, and server hits for both. The card cannot select either uniquely; both exact-ID server alternatives are then hidden by F1. Likewise same name/phone across two clinics is not resolved by clicked clinic alone. This is a safe refusal to guess, **not justification to choose the first registry candidate**.

**Age:** core aggregate grouping and ambiguity refusal precede Phase 3. Phase 3 replaces `getAll()` candidates with `profileCandidates(name)` and introduces the common target factory; the same exact-ID/unique-candidate rule remains. The optional resolver and extracted money fold added in Phase 3 do not change `keyAndIdentity`'s split predicate. The experimental `PatientCardRead` also lacks PID (`lib/data/repositories/patient_read_models.dart:31-59`) but is not evidence that this SQL card model drives search UI; its adapter is explicitly not accepted for UI wiring (`patient_read_adapters.dart:1-2`).

### F4 — P2: matching names do not prove duplicates; divergent names can leave a real duplicate

- A same-ID local/server pair with the same normalized name and clinic is legitimately represented once today, but only accidentally through name keys.
- If the server's same ID has a renamed name that still matches the query and the visible local card has its old name, current name keys do not suppress it. This can produce two representations of one exact PID. The app factory does not provide local session hits, so session replacement-by-ID does not rescue it.
- An ID-only suppression rule must still respect **displayed clinic representation**: local clinical cards intentionally retain separate same-name clinics (`patients_logic.dart:366-369,696-701`; `lib/features/patients/clinic_scope.dart:1-9`). Do not erase a distinct clinic card or infer an unknown clinic from ID alone.

**Age:** pre-existing bridge mismatch. There is no evidence here that same ID in different clinics should become one global medical profile; the existing contract says the opposite at the clinical display layer.

### F5 — P2 robustness gap, production reachability unproven: missing IDs are accepted by the client

- Transport maps missing `id` to `''` (`lib/data/cloud/supabase_transport.dart:385-394`), and the session inserts IDs directly into a set (`patient_search_session.dart:332-335`). Multiple malformed empty-ID rows collapse; an empty-ID server hit could also remove empty-ID local session hits (`:154-159`).
- Server DTO/ UI permit that string; opening safely rejects a trimmed empty ID (`lib/features/patients/patient_registry_open.dart:23-25`). Whitespace IDs are distinct to the session but trimmed by the opener.
- Normal SQL RPC selects `sync_rows.id`, not a generated missing ID (`0110_search_patients_v2.sql:145,212`). Thus malformed-response/fake-transport cases are concrete client behavior, **not a proven ordinary production dataset scenario**. Validate before using as dedup/cursor identity; never synthesize a PID from a name, file code, row index, or owner.

**Age:** parser and session have no diff against `cfa7675`; this robustness gap is pre-existing. The Phase 3 registry opener now explicitly rejects empty identity before navigation.

## Opening/alias invariants to retain

1. Server click carries the exact returned ID through registry preparation and final navigation (`unified_search_section.dart:116-161`). `ensurePatientRegistryIdentity` only cold-fetches registry metadata if that ID is absent, then checks the same live ID, normalized name, repository/context identity and stale epoch (`patient_registry_open.dart:8-56`). A different same-name returned ID must not authorize the clicked result.
2. Keep `resolvePatientProfileSource`'s established local alias compatibility: exact live PID wins when name-safe; raw legacy child-name IDs, `n:<normalized name>`, minted `p:<normalized phone>:<normalized name>` and supplied phone identity can resolve to a **unique existing registry row**, with normalized spelling tolerance (`patient_profile_identity.dart:37-85`). These are lookup hints, not permission to fabricate a registry row or equate two simultaneously live, different exact registry IDs.
3. Preserve `patientKeyFor` and `resolvePid` semantics rather than deriving a replacement ID in search (`patients_repository.dart:36-71`). Existing non-name child IDs are retained; enabled phone identity uses canonical phone/name; feature-off legacy name behavior is intentional. No new alias table or migration is justified by this report.
4. Preserve phone inheritance/normalization, true `none`, typed debt/record/prosthetic links and clinic-specific financial histories. A phone alone is not identity; different people may share it. An unresolved local card stays unresolved and cannot suppress any exact-ID server alternative.
5. File codes are display/search evidence, **not unique identity**: duplicate codes must not collapse patients (`patients_logic.dart:930-954`). Registry lookup remains contextual to the existing repository/account; never create an owner/account for an unowned legacy fixture.

## Minimal proposed identity contract (for parent approval)

This is a narrow repair of the existing session/tail, not a second search stack:

- **Canonical identity:** a nonblank exact live registry ID within the current repository/account epoch. Names, normalized names, phone, clinic label and file code are not a substitute for this ID.
- **Local representation:** retain or safely resolve the card's exact registry ID plus its already-known clinic scope. If aggregation contains multiple possible IDs or alias resolution is ambiguous/missing, mark it unresolved; do not select the first or manufacture an ID.
- **Cross-source suppression:** suppress a server representation only when a *currently displayed* local representation proves that same registry ID and the same known clinic scope. Different exact IDs remain visible even if all descriptive fields match. Unknown clinic is not an any-clinic wildcard. Avoid duplicate exact-ID/clinic representations across pages.
- **Known aliases:** reuse the existing resolver for unambiguous legacy hints in the active scope. Alias support must never rewrite the canonical ID of a server hit or merge two different live registry IDs merely because name/phone matches.
- **Same-ID session paging:** retain server `(bucket, sortKey, id)` order and ID-based server boundary dedup; no name-based deletion. Pass only validated identities into dedup/cursors, without hiding transport failures as successful empty results.
- **Opening:** retain Phase 3 registry/context/name guards. Display dedup is not authorization to navigate. No eager history fetch/import just to decide card equality.
- **Preserve clinic/financial behavior:** this search bridge repair must not silently redefine `buildPatientMap`'s historical money aggregation or change `none`/phone inheritance. Distinct exact-ID server choices provide a safe path when a legacy aggregate itself cannot be resolved. Fully splitting all legacy local money aggregates by PID, if wanted, needs a separate explicitly scoped decision.

## Behavioral fixtures to add after the freeze (not implemented/run here)

Use explicit existing test owner/context setup; seed exact PIDs in fixtures that claim a canonical link. Do not call `stampPatientIdentityFixtures` to manufacture identity for an ambiguity/missing-registry test. Tests should exercise **rendered combined lists**, not only `session.hits`.

| Fixture | Seed and action | Required outcome / present static behavior |
|---|---|---|
| Same name + same clinic + different IDs | Local registry/record `a`, `أحمد علي`, `A`, phone `0911`; server `a` and `b`, same name/clinic, different codes. Query `أحمد`. | Local `a` once, server `b` visible/selectable by exact ID; current UI hides `b`. Repeat in phone landing, clinic list and desktop. |
| Normalized spelling collision | Local `a / أَحمد علي / A`; server `b / احمد علي / A`. | Distinct IDs both visible; Arabic search normalization unchanged. Current key hides `b`. |
| Same name + different known clinics | Local `a / أحمد علي / A`; server `b / أحمد علي / B`; no clinic filter. | Both visible, clinic labels preserved. Existing key already passes this negative control. Under filter `A`, exclude `B` as scope filtering, not identity equality. |
| Blank server clinic | Local `a / أحمد علي / A`; server `b / أحمد علي / ''`, global search. | `b` remains visible with unknown clinic; do not borrow `A`. Current wildcard hides it. Unknown nonblank `B-old` displays that literal value and remains separate. |
| Same ID from both sources | Local exact `a / أحمد علي / A`; server same ID/name/clinic; repeat `a` on next page. | One displayed representation of `a` in `A`, no duplicate after more/retry. Existing session boundary guard retained. |
| Same ID with stale local name | Local `a / أحمد القديم / A`; server `a / أحمد الجديد / A`, query common `أحمد`. | One canonical `a` representation; no same-name fallback to another PID. Record explicit policy for which metadata is rendered; current tail can display both. |
| Missing local PID / no registry | Legacy local card/child with no proven live registry match; server `b / same name / A`. | Never manufacture a PID or treat that card as proof of `b`; keep exact server alternative. Opening local unresolved target remains safe refusal/recovery. |
| Missing server PID | Fake transport returns `{id:'', name:'أحمد'}`, then another empty-ID name and a valid `b`; include whitespace-ID variant. | No invented identity or open; malformed data is explicitly handled without losing valid `b` or advancing an invalid cursor. Exact error/rejection UX needs parent/transport-owner decision. |
| Phone-split plus cold third patient | Local `a` phone `0911`, `b` phone `0922`, same name/clinic, linked legacy payment without phone to `b`; server `a,b,c` same name/clinic. | Preserve two distinct local phone identities and inherited payment totals, suppress only proven local `a,b`; server `c` remains visible. Current Set has one name/clinic key and hides all three. |
| True no-phone identity | Add a genuinely unlinked no-phone record to the two-phone fixture. | `none` stays separate; do not attach it to either phone or use it to suppress unrelated server IDs. |
| Canonical phone aliases | Raw `0911`, international `+218 91 1`, minted `p:911:<name>`, inherited `analysisOf/debtId` records for the same established patient. | No extra phantom phone identity; retained existing local alias resolution reaches the same existing PID. Distinct people sharing a phone remain distinct by exact ID/name. |
| Same name/phone ambiguity | Two live registry IDs, same name and blank/equal phones (also repeat across `A/B`); local aggregate exists, server has exact-ID alternatives. | Do not choose either local candidate arbitrarily; keep exact server cards visible and open clicked PID only. Clinic is not currently a source-resolver filter; do not quietly change that while repairing suppression. |
| Cold wrong-ID / context switch | Click `b`; cold callback populates only same-name `a`, then variant invalidates context while pending. | No navigation for `b`; no substitution with `a`. Context invalidation rejects completion. |
| Duplicate file codes | Server `a,b` share name/clinic and the same file code; local proves only `a`. | `b` still visible; file-code equality must not suppress it. |

## Existing tests reviewed and exact gaps

- `test/p1_unified_search_session_test.dart:103-169`: 20/40/45, boundary duplication, and equal-name SQL/fake keyset tie-breaking; `:304-328`: same-ID local replacement; `:331-348`: clinic filter/mapping. These prove/test the **session/fake transport**, not the widget's local name-key suppression. Its local callback is supplied by the test but absent from the app factory.
- `test/p1_search_normalize_parity_test.dart:28-61,95-110`: normalized Arabic spelling, whitespace/tatweel and phone forms. Preserve, do not use this successful normalization as identity proof.
- `test/b1_search_top_parity_test.dart:76-123`: rare/common local card parity, 40-card behavior and debt expansion. It does not compare local displayed registry IDs with server-tail IDs; fingerprints include name/money/count, not PID (`:15-17`).
- `test/m438_patient_identity_test.dart:46-97`: raw child alias resolves to actual `n:` registry ID; ambiguous names must not open first namesake; `:112-220`: file number and totals survive normalized-name navigation.
- `test/m181_identity_isolation_test.dart:37-108,110-149,153-185,274-290`: two same-name phone identities, inherited payment identity, genuine `none`, clinic header and navigation identity. These contracts must remain intact.
- `test/m189_identity_phone_form_test.dart:95-120`: raw/minted/international phone equivalence and no phantom third profile. `test/m277_shared_phone_identity_test.dart:22-29,109-127` is an additional guard against phone-only identity.
- `test/phase3_patient_open_test.dart:26-51,132-182`: all normalized registry candidates, clicked clinic retained, ambiguity refused; `:54-129,185-201`: ordered legacy alias/clinic fallback, including unowned local DB.
- `test/phase3_patient_registry_open_test.dart:31-132`: local no-cold opening, exact cold ID/name and stale context; `:135-173` guards registry-not-history and repeated-tap locking structurally. Missing gap: explicit cold callback returning the same name under **only a different ID** and rendered combined-list dedup.
- `test/phase3_patient_cards_test.dart:10-21`: inherited identity card parity. `test/phase3_patient_read_equivalence_test.dart:550-611` retains exact-ID alias/raw-name distinctions and outside-name identity parents. None should be weakened to make a new search fixture green.

## Proposed eventual exclusive file ownership (allocation proposal, not permission to edit)

Parent should designate owners after all ten discovery reports; **do not assign simultaneous writes to the shared files**.

| Single eventual owner role | Exact files | Boundary |
|---|---|---|
| Identity/dedup implementer | `lib/features/patients/unified_search_section.dart`; new `test/phase4_search_identity_widget_test.dart`; optional new `lib/data/search/patient_search_identity.dart` and `test/phase4_search_identity_test.dart` only if a shared pure value/resolver is justified | Define proven local identities and remove name/wildcard suppression. Preserve existing safe `_open`; coordinate all changes in this shared widget (including cancellation/scope needs) through this one owner. Prefer no new file if the contract fits the existing module. |
| Phone-surface integrator | `lib/features/patients/patients_tab.dart`; new `test/phase4_phone_search_identity_test.dart` | Supply canonical/unknown local identity for the *displayed* cards on both phone surfaces, without changing money aggregation or borrowing arbitrary registry matches. Coordinate with file-number/UI findings. |
| Desktop-surface integrator | `lib/features/desktop/screens/records_desktop.dart`; new `test/phase4_desktop_search_identity_test.dart` | Supply canonical local identity and retain clinic-scoped exact-ID selection/embedded profile behavior. |
| Session/paging implementer | `lib/data/search/patient_search_session.dart`; `test/p1_unified_search_session_test.dart`; new `test/phase4_search_session_identity_test.dart` | Preserve ID boundary dedup; handle malformed ID contract with transport owner. Do not independently edit the shared UI widget. |
| Transport-contract implementer, only if approved from Agent 08 evidence | `lib/data/cloud/supabase_transport.dart`; new `test/phase4_search_transport_identity_test.dart` | Validate malformed identity payloads; no SQL/migration changes presumed necessary. Agree failure/cursor semantics with session owner first. |

Existing `patient_profile_identity.dart`, `patient_profile_target.dart`, `patient_registry_open.dart`, `patients_logic.dart`, `patient_read_repository.dart` and Phase 3 tests should be **read-only dependencies for the minimal bridge fix** unless parent explicitly scopes an additional proven defect. Do not distribute new edits to frozen Phase 3 read/profile files merely to carry search dedup.

## Remaining unknowns / decisions for parent

1. Precise UX for an unresolvable aggregate plus one or more canonical server choices: preserve unresolved local card with an indication, or replace only when an authoritative link is proven. No evidence permits guessing a registry owner/ID.
2. Local search currently aggregates some distinct PIDs with identical/missing phones; roadmap's no-hidden-ID goal requires canonical server alternatives to stay visible. A broader local financial/PID regrouping is not automatically authorized by this discovery.
3. Same exact PID rendered under different local clinical scopes must preserve clinic isolation. Confirm the display-level `(PID, clinic)` policy across all ten reports before reducing it to a single global row.
4. Malformed empty server IDs are accepted statically, but occurrence in real deployed RPC responses is not established. Choose explicit transport failure/rejection behavior; do not relabel this as a measured production data corruption.
5. Owner/member/repository context correctness is inherited, not newly audited here; registry candidate lookup is owner-scoped (`patients_repository.dart:318-353`) and the opener fences context. No claim of full member/live-account acceptance follows from these source reads.
