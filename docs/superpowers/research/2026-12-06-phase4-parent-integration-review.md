# Phase 4 parent integration review (in progress)

## Review target

Integration worktree on branch `2026-12-4-1`, based on `bd18d37`.
Initial review was of the uncommitted working copy. The publication record below
supersedes earlier deployment status, not the unresolved acceptance gates.
Pre-existing Phase3 corrections and generated Windows changes are preserved.
Exactly ten implementation sessions own the plan's disjoint file groups; review
follow-ups return to those sessions, not to additional agents.

## Reviewed handoffs and findings

### Agent03 — local repository

Read all eight owning tests, new pager, repository diff and handoff. The pager
uses bound parameters; restricts owner/effective clinic before LIMIT; derives
shared visibility only from live exact-ID clinical links; returns six thin
columns without history materialization or writes. Owner-null unrestricted
behavior remains an explicit compatibility policy, not a new account grant.
Normalized namesake identity resolution returns every matching registry row,
including short names and missing trigram index, rather than selecting one.

No blocking source finding at this point. **Conditional on frozen integration**:
the worker's eight passing tests are not parent full-suite verification. LIMIT
bounds returned projections, not SQLite normalization/similarity/clinical-probe
scans. This does not establish large-dataset latency or whole-screen boundedness.

### Agent02 — patient HTTP

Read owning transport tests and full diff. Atomic malformed-page handling,
opaque cursors, scoped HTTP abort/timeout, preserved shared-client/refresh and
localhost native IOClient witness are substantial improvements. No production
SQL termination claim follows from the native HTTP abort witness.

**Required correction sent:** inherited optional fake capability bypasses a
subclass overriding only the legacy search API. Preserve virtual dispatch and
test it rather than requiring all existing custom fakes to change.

Correction received: virtual legacy dispatch with private nonrecursive base
implementation, five added regressions; worker now reports 41 passing. Parent
read the corrected dispatch and retained pre/post-cancellation guards.

### Agent09 — debt transport and SQL projection

Read owning tests, transport/fake diff, report and source witness. Numeric/status
formulas remain unchanged; atomic row rejection retains blank legacy patient
IDs while requiring debt IDs. Forward SQL is text-compared to 0124 with only
the name-based file-code projection removed; rollback restores that function.

**Required corrections sent:** signal current request abort on timeout, including
stalled response bodies, without closing a shared client; preserve legacy fake
overrides when the optional cancellable method is inherited.

Both corrections received: per-attempt timeout signal and virtual legacy fake
dispatch; worker reports 37 passing. Parent read corrected implementations.

At the original handoff, 0136 was unapplied; PostgreSQL witness was unexecuted. The backend could still
project an unproven namesake code. Source equality is not runtime tenant/RLS,
financial parity, or deployed-schema proof.

### Agent10 — association and opening lifetime

Read all owning tests, full helper/logic diff and handoff. Optional ref-free
`isCurrent` is checked before post-await WidgetRef callbacks; exact PID/name/
repository/context checks remain. Search-only evidence does not regroup money.

**Required correction sent:** uniqueness among query-filtered code holders is
not uniqueness in the authoritative registry. Phone-only legacy aggregates must
not be assigned to P1 merely because same-phone P2 has a different code and is
absent from the current result subset. Exact singleton PID evidence is safe;
filtered-subset phone uniqueness is not.

Correction received: only exact singleton PID evidence is accepted; removed
phone-only ownership branch/storage, added outside-query P2 regression; worker
reports 27 passing. Parent read revised association and regression.

Cold exact-ID targets beyond the existing 50-row name search cap still fail
closed; no new RPC or history fetch is implied.

### Agent05 — shared renderer

Read all twenty owning widget tests and full renderer. Combined local/remote
ranking and exact ID/clinic card keys avoid name suppression. Query/clinic/
unmount/repeated-tap tests exercise actual mounted widgets; intent guards precede
helper ref callbacks and preserve desktop callback semantics.

No blocking source finding yet; factory/scope invalidation and final session
interfaces remain subject to frozen integration. All-visible Column growth is
explicit More growth, not proof of whole-screen bounded rendering.

Compatibility follow-up: opt-in old unique-name automation aliases may wrap the
same exact-ID card. They must never exist for ambiguous visible names or supply
identity evidence; phone/desktop retain their old prefixes. No old assertions
are changed to obtain green output.

Final alias handoff received: 27 passing reported, seven actual-widget cases
added. Parent read alias wrapper and tests for both prefixes, exact-ID tap,
same-name A/B/blank-clinic rejection, raw-spelling distinction and default-off.
No extra interactive/semantic layer or identity inference was introduced.

### Agent06 — phone callers

Read all eleven real phone tests, report and full textual diff (including NUL
preservation constraints). Landing bypasses legacy candidate/history maps,
clinic cards and analyses-history probing during ordinary query. Clinic bypasses
rich row providers in identity mode; explicitly chosen rich sorts/filters retain
local financial cards with an honest local-only label. Query/filter/clinic
changes retire pending results; no competing remote tail under rich filters.

No caller retrieval-boundary blocker found. Worker reports eleven passing;
unique-name automation alias wiring remains with Agents05/06, and final frozen
regressions/backend/device acceptance are not established by those tests.

Final follow-up received with thirteen passing reported. Parent read both new
landing/clinic alias taps: one visible code holder and another off-query registry
namesake still open the selected exact PID. Both caller prefixes are wired; no
old tests edited. Parent byte audit found the original two NUL bytes and all
three generated Windows SHA256 values unchanged.

### Agent04 — scope/factory

Read snapshot/factory, all fourteen owning cases, exact-ID remote projection and
final report. The projection runs only after session raw-page accounting; a
fully excluded first page advances to `excluded-19` then reveals permitted tail.
Staff/live/cache permits intersect; selected clinic cannot expand them. Remote
blank/outside-home rows require exact owner-visible local clinical evidence,
and an earlier excluded context cannot hide a later allowed linked clinic.

No history rows are materialized: at most one eligible clinic string is returned
per probe. This returned bound does not bound SQLite's internal scan cost; remote
restricted rows without local proof remain unavailable. Registry hydration does
not retire its own open intent; manual subscriptions and lease timer dispose.
Worker reports final post-format fourteen passing; frozen parent verification
still pending. The earlier remote-authorization API blocker is resolved in source.

### Agent07 — desktop

Read eight mounted tests and full current desktop diff. Ordinary query bypasses
legacy row/card/analyses-history providers; canonical counts follow the session.
Embedded detail is kept when the master query changes, while old keyboard row
indices retire immediately. Shared patient opening uses an allowed clinical
context rather than authorizing by registry home clinic. Rich local filters keep
existing money cards and display the exact resolved registry code only.

Final handoff received with eight passing reported, owned formatting/diff check
and the compatibility prefix. Parent read the report and actual eight tests;
successful and stale cold-open controls drain the real async completer zone,
not merely fake frames. No confirmed source blocker after review; final frozen
verification remains required, and this is not a parent green/freeze claim.

### Agent08 — debt session/panel

Read current session, panel and owning tests. Retry stores the failed attempted
query; date/ID raw progress precedes identity deduplication. Context/transport
replacement retires retained rows and cursor, and panel name changes invalidate
before debounce. Pending-open guards are ref-free through unmount; registry
hydration does not invalidate its own click through an ordinary DB revision.

**Required follow-up sent:** enforce request page bound and reject oversized
replies atomically. Visible permit filtering must not leave a terminal blank UI
when the raw page contains only excluded rows; show eligible-empty only after
successful terminal exhaustion, preserving More and raw cursor for later allowed
pages. Worker owns behavioral regression and correction.

Final handoff received with 27 passing reported. Parent read final page-size and
oversized-reply guards, mounted terminal excluded-page message, and actual More
tap advancing at excluded raw `d019` to allowed rows. Those findings are resolved
in source. Two legacy status/date fixtures request pageSize50, incompatible with
the now-explicit49+1 boundary; no old fixture/assertion has been changed yet.
Parent must obtain actual regression evidence and distinguish a fixture contract
adaptation (preserving all result assertions) from weakening a test.

### Agent01 — session

Read current session and confirmed the optional `remoteRowProjection` signature;
staged projection uses unprojected page boundary and commits only on success.
Presentation projection cannot mutate identity, name, file code or rank keys.
Final frontier oracles and bounded source-head behavior remain under review.

**Required follow-up sent:** reject custom local/remote successful pages larger
than pageSize+1 instead of silently truncating them. Real HTTP validation does
not remove the need to protect public local/legacy transport seams.

Final 33-test handoff received; parent read the final session, independent
skewed/interleaved20/40/60 ID oracles, local/remote oversized atomic-retry cases
and both last scope-boundary regressions. Source frontiers precede speculative
promotion; scope More starts only the new initial budget, and a deferred restart
cannot drive again once firstPageDone. Changed text begins directly in live
scope. Replay/cycle checks do not certify arbitrary descending pages or actual
PostgreSQL collation; ordered-source contract remains explicit. No new source
blocker found; combined verification, not33 tests alone, determines acceptance.

## Parent legacy fixture rulings and actual evidence

- Debt diagnostic: **7 passed /2 failed**, both pageSize50 constructors fail
  before status/date assertions. Adapted only size50→49, retaining every result,
  date/status, no-write and uniqueness assertion (largest expected subset30).
- p1 diagnostic: **17 passed /1 failed**, same-ID replacement had a blank local
  clinic but known remote clinic. Exact `(id, presentation clinic)` is the new
  contract; supplied the seeded `ع1` clinic for the fixture's same-context rows,
  not a product wildcard merge. Owning tests continue to keep unknown/different
  contexts separate.
- Contrary to the worker warning, p1's current30-row duplicate test did **not**
  return22 on that run: its short tail passed. Proactively bounded the fake's
  duplicate-containing reply to the requested limit, retaining the duplicate
  and every existing no-loss/no-duplicate assertion; no claim of a reproduced
  oversized failure in that existing case.
- Parent combined fixture recheck: **27 passed /0 failed**, exit0,
  `.superpowers/phase4-verification/parent-legacy-fixture-green-20261206-000618638.log`.
  No existing assertion was removed, weakened, skipped or replaced. A direct
  script call was initially blocked by PowerShell execution policy; rerunning
  with the established `-ExecutionPolicy Bypass` produced the recorded result.

## Verification preparation evidence

PowerShell verifier/comparator syntax parsed successfully. Comparator self-check
read all **13 baseline case identities in eight files**; it now retains case
names separately from per-file counts. Encoding mismatches are explicitly
unresolved/source-review cases, never automatic historical attribution. Frozen
integrated verification was started after all ten workers froze their sources.

Mutation witness executed: baseline exit0; inverted exact-PID gate exit1 with
**two behavioral failures**, each returning P2's aggregate instead of P1; restored
exit0. No compilation failure. Original/restored SHA256 both
`EF0DD6E04695BDA52E50E0FA8A623DE026C798C44F9598E796BB58B180A96495`.
Evidence: `.superpowers/phase4-verification/mutation-20261206-000630.json`.
This witnesses association safety only, not complete SQL/performance correctness.

## Integration contracts still under work

- Agent01/04 remote eligibility/projection API is implemented and wired after
  raw cursor provenance; final combined verification remains pending.
- Both sorted source frontiers must support exact global visible ranking at
  20/40/60, with bounded lookahead and max four raw pages per action.
- Phone/desktop normal query paths must bypass old history aggregates, not only
  hide their widgets. Rich financial/archive/activity filters stay local-only.
- Mutation witness and source freeze established; focused integration/regressions
  and strict analyzer finished with the failures recorded below. Full suite and
  baseline comparison still pending.
- Historical name-only/source-string guards may conflict with intentional safe
  routing. Do not silently weaken or skip them; report actual failures and review
  provenance before any compatibility decision.

## Frozen diagnostic integration — actual results

All ten original workers returned before the source freeze. Parent verifier ran
with `-SkipFullSuite`; no full-suite acceptance is implied.

| Run | Actual result | Source drift |
| --- | --- | --- |
| Phase4 focused | 235 passed / 0 failed; exit0 | 0 |
| Phase3 focused | 169 passed / 0 failed; exit0 | 0 |
| Search regressions | 304 passed / 13 failed; exit1 | 0 |
| Fatal analyzer | 14 issues (2 warnings, 12 infos); exit1 | 0 |

Regression failures: m90 six, m392 four, m399 two, m263 one. One m90 case emits
two `[E]` lines; this does not make fourteen cases. These failures have NOT been
attributed to the historical Phase3 baseline. Full suite and case-identity
baseline comparison remain unexecuted. No assertion weakening or acceptance
waiver follows from publication.

Local logs in `.superpowers/phase4-verification/`:
`integrated-phase4-20261206-000652.log`,
`integrated-phase3-20261206-000734.log`,
`integrated-search-regressions-20261206-000908.log`,
`integrated-analyze-20261206-001048.log`.

## Later explicit production/publication authorization

The owner subsequently requested immediate publication and migration application.
ONLY0136 was applied to Dentaldk (`qajgqatflmiiwqznxfha`), ledger version
`20261206001425`, name `0136_debt_file_code_exact_identity`.

Before writing, the live function body exactly matched the reviewed rollback
baseline and its original DDL/ACL was saved. The dedicated migration API timed
out; independent read-only reconciliation proved no function/ledger change
before the alternate guarded SQL transaction. That transaction preserved the
exact ACL, owner, SECURITY INVOKER, STABLE and search_path, checked body equality,
and recorded history atomically. Lock timeout3s; statement timeout30s. An
independent post-commit read verified the exact new body and original ACL. No
patient or financial rows were rewritten, no unrelated migration was applied,
and the disposable-only synthetic witness was NOT run on production.

Applied source SHA256:
`D1273EC2B788864A40A4400D5D3536105198C89449DDD956A1F0617A5A0CC724`.
Verification time: `2026-12-06T00:14:27.9945956Z`. Local raw DDL/application
evidence remains outside the publication set. Source comments saying NOT APPLIED
describe authoring time, not current production status.

Publication target: WIP checkpoint on `origin/2026-12-4-1`, NOT a main merge,
installer release, workflow dispatch, or technical acceptance. Three pre-existing
generated Windows modifications and bulk local verification artifacts are
excluded and preserved. Final remote commit evidence is recorded separately in
`docs/PHASE4_PUBLICATION_AR.md` after a successful push.

Publication completed: non-force push of source checkpoint
`6a0bc4541f2d3747904e6b84bf66ea310023a0b4`; independent `git ls-remote` matched
at `2026-12-06T00:19:22.9733854Z`. Publication record and results now reflect
that outcome. No installer build/release was dispatched. All acceptance failures
above remain open.
