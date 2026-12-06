# Phase 4 search — discovery contract

## Authorization and status

On 2026-12-06 the user requested closing Phase 3, starting Phase 4 and using ten agents. Phase 3 is closed for this workstream as a **partial handoff with unresolved acceptance blockers**, not certified as complete or accepted. Performance, full legacy registry-less/unowned compatibility and actual-device measurement gaps remain recorded in `docs/PHASE3_PATIENTS_VISITS_RESULTS_AR.md`.

Phase 3's serial final verifier has now completed: focused **169/0/0**, regressions **245/1/0**, fatal analyzer clean; full suite **4776 passed / 73 skipped / 13 failed**, exit 1. These are pre-Phase4 source baseline failures, not a green base or proven historical defects. Source/test freeze was preserved during execution. This first discovery wave still must not launch tests/analyzers/performance processes or modify product/test code; parent will assign serialized verification and exclusive implementation ownership later.

## Phase 4 scope from the approved nine-phase roadmap

`docs/REPAIR_ROADMAP_2026_12_AR.md`, phase 4: unified identity, visible file number, 20+20 paging, cancellation, page/filter review. Acceptance: no hidden same-name patient, no loss or duplication across page boundaries. Preserve existing Arabic normalization, financial behavior, clinic/account isolation, offline/error distinctions and registry-based safe opening.

## First wave: ten independent investigations

Agents inspect existing implementation and tests, each writing only its own discovery report. No product/test/migration edits or test processes in this wave. Parent owns this document, Phase 3 closure records and the eventual design/implementation plan. No nested agents, commits, pushes, deployments, production SQL, dependency changes or generated Windows-file edits.

| Agent | Exclusive investigation | Report under `docs/superpowers/research/` |
|---|---|---|
| 1 | Search identity/deduplication and same-name visibility | `2026-12-06-phase4-agent01-identity.md` |
| 2 | Session keyset 20+20, cursor and continuation state | `2026-12-06-phase4-agent02-paging.md` |
| 3 | Query cancellation, debounce, stale completion and disposal | `2026-12-06-phase4-agent03-cancellation.md` |
| 4 | Phone/records/patients search surfaces and file-code display | `2026-12-06-phase4-agent04-phone-ui.md` |
| 5 | Desktop search and embedded opening selection | `2026-12-06-phase4-agent05-desktop-ui.md` |
| 6 | Clinic/filter/account changes and live membership isolation | `2026-12-06-phase4-agent06-scopes.md` |
| 7 | Local repository search, normalization and limits | `2026-12-06-phase4-agent07-local-search.md` |
| 8 | Unified RPC transport and server cursor/order contract | `2026-12-06-phase4-agent08-transport.md` |
| 9 | Debt/other search surfaces and error/retry semantics | `2026-12-06-phase4-agent09-other-surfaces.md` |
| 10 | Existing test coverage, acceptance matrix and design-builder check | `2026-12-06-phase4-agent10-acceptance.md` |

## Design choice to resolve after evidence

Prefer repairing the existing search session and thin-result UI rather than adding a parallel search stack or eagerly importing full histories. Reviewed identity and caller reports trace normalized-name/clinic suppression hiding distinct server IDs; this remains source-derived evidence, not a newly executed reproduction. Separate identity-safe local matching, backend cursor semantics and cancellation ownership before allocating implementation files. No global shared-state rewrites or speculative schema changes.

## Completion of discovery

Parent reviews the ten reports, records concrete findings and stable cross-layer contracts, and writes an implementation design/plan with exclusive file ownership and behavioral tests. Any actual product ambiguity unresolved by the roadmap/code must be surfaced before implementation. Ten agents starting is not evidence that Phase 4 is implemented.

## Reviewed handoffs so far — not implemented or test-verified

- Agent02: default raw 21-row lookahead / 20-row consumption uses the correct consumed cursor for conforming fixed data, but failed continuation cannot resume without restarting page1; local and remote surfaces lack a shared20 visible budget. Replayed cursor responses can stall indefinitely behind manual More. Filtering to zero visible rows must not be equated with raw exhaustion.
- Agent08: real transport parsing sits partly outside its no-throw catch and silently drops non-map rows; strict atomic decode is a client-only repair. Request cancellation is not wired into HTTP, and shared-client shutdown is forbidden as a per-search cancellation mechanism. The current five-argument thin RPC can be retained for these repairs.
- Preserve opaque server sort keys, including inverse-similarity prefixes in local migration0133; no client regeneration or assumption that the fake universally reproduces SQL fuzzy/collation/auth behavior. Local migration presence is not proof of deployment. Do not add a new SQL migration without a demonstrated need and explicit server-contract design.
- Require future tests to distinguish retrying the failed continuation from resetting query, request-scoped client abort from proven backend query termination, malformed success from true no-results, and ID-safe deduplication from normalized-name suppression. Freeze baseline remains full-suite4776/73/13 and must not be described as green.

### Additional parent-reviewed handoffs

- Agent01: all three actual callers supply normalized-name/clinic keys, not local PIDs. Suppress only proven same-live-registry-ID/same-known-clinic representations; unknown clinic is not a wildcard. Preserve ambiguous local aggregates, aliases, phone inheritance and money grouping rather than inventing canonical identity or splitting financial histories incidentally.
- Agent03: query-token/disposal checks already protect stale success AND failure publication and must remain. Add request-owned cancellation, prevent obsolete auth refresh/retry continuation, and fence context replacement even with unchanged text. Guard liveness before invoking widget-ref closures after a cold-open await. Existing http1.6.0 offers request-scoped abort; no shared-client shutdown, new dependency or backend SQL-termination claim.
- Agent04: actual phone landing and clinic callers live in `patients_tab.dart`, which contains two existing NUL characters. Their local and remote results are separate pipelines; file-code suggestions can expand exact holders into unrelated same-name aggregates. Caller integration and rendered witnesses are required; fixing session tests alone is insufficient.
- Agent05: a delayed cold open can select an obsolete desktop hit and clear a newer nonempty query. Bind open intent to originating search/scope as well as exact registry identity. Preserve already-open master/detail behavior; typing need not close existing detail. Local file-code visibility and keyboard targeting across view changes need owning screen tests.
- Agent06: publication and cached-result access need live DB/repository/account/permit fencing, not query tokens alone. Clear forbidden local/remote metadata and invalid selected clinics on permit loss. Preserve unrestricted local/no-owner policy at its existing entry points and legitimate shared-patient read-only visibility; do not approximate authorization as `hit.homeClinic in allowed`. Provider notifications plus live lease checks are needed even without DB writes.
- Evidence reconciliation: Agent06's statement that only the desktop factory caller was found is an incomplete inventory caused by the binary-search limitation; Agents01/03/04 independently located both phone callers with binary-safe reads. Treat all three callers as implementation/acceptance scope.
- Agent09: keep the existing separate debt session and debt/date cursor; align lifecycle, failed-page retry, protocol validation and progress invariants without patient-ID deduplication of debts or financial-formula changes. A checked-in debt SQL/fake name fallback can attribute another patient's file code to an unresolved exact PID. This is a demonstrated source-level reason to DESIGN a narrowly scoped server projection repair, unlike the client-only patient RPC fixes; no migration edit/application or deployed-state claim is authorized by this report. Exact-ID cold hydration beyond the name lookup cap also needs a separate bounded contract.
- Agent10: require rendered local-A/remote-B namesake witnesses, cross-source ranking and scope-loss tests. Existing fixtures do not prove combined visible20 paging, global ranking or real cancellation. Matrix A1–A9 in the acceptance report is the evidence checklist, not passing acceptance.
- Agent07: live local search has no complete offline20+20 continuation; landing15 and clinic/desktop40 batches cannot substitute for it. Preserve thin identity-bearing registry hits and explicit unresolved-legacy representation, rather than raising caps or loading histories. Retain all true file-code holders without same-name expansion; specify total ID-inclusive ordering, eligibility-before-limiting and resumable candidate batches. Unicode/formatted phone matching, guarded secondary-phone JSON extraction and short-name/index-failure normalized lookup need owning behavioral fixtures before repair. Returned-row counters do not measure SQLite internal scans; maintenance and existing rich-card enrichment costs remain separate from thin-hit paging.

### Remaining product decision before implementation

Repository records already require one ranked patient list (exact > prefix > contains > similar) and same-ID server-over-local replacement; these are not reopened. The builder must define one combined visible20 budget rather than label separate legacy15/40 local caps as unified20+20. Stable-data completeness must be proved against an independent ordered-ID oracle; no cross-page snapshot promise under arbitrary concurrent writes.

Thin remote patient rows have no authoritative debt/archive facts. The parent will propose either (a) strict rich filters restrict the result universe to locally verifiable cards, explicitly labelled, with unrestricted search retaining unified local/remote discovery, or (b) an approved bounded backend capability supplies remote filter membership. Silently passing unknown remote rows through rich filters is not acceptable. The choice changes user-visible completeness and server scope and therefore must be approved before the design/implementation plan.

All ten reports (01–10) are received and parent-reviewed. The user then explicitly requested ten modifying agents and finishing rather than another design interview. Implementation design and ownership are recorded in `2026-12-06-phase4-search-design.md` and `../plans/2026-12-06-phase4-search-implementation.md`; a separate wave of exactly ten modifying agents is running. The selected engineering policy is honest local-only rich filters, with ordinary unified thin identity search and no automatic production SQL. Discovery findings themselves remain unverified until owning tests and frozen integration complete. Retained visible results grow on explicit More, source lookahead is bounded, and per-action raw draining is four pages without silent exhaustion.
