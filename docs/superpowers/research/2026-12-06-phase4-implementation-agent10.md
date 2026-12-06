# Phase 4 implementation — Agent10

## Scope and decisions

- Owned writes only: `patients_logic.dart`, `patient_registry_open.dart`, `test/phase4_search_association_test.dart`, and this report. No nested agents, Git mutations, dependency/Windows/production/Phase3 profile edits.
- Read design, task10/global plan constraints, and discovery01/07/03/09 before implementation.
- Ruling: preserve historical financial aggregation; record read-side identity evidence separately. A mixed-PID or unresolved name-only aggregate is not a code holder, even when its name/phone resembles the matched registry row. Returning no rich result is preferable to inventing a PID/financial aggregate. Thin canonical results belong to the other workers' existing result path.
- API for Agents05/08: `ensurePatientRegistryIdentity(..., bool Function()? isCurrent)` is optional and defaults to true. Callers must supply a ref-free mounted/query/scope intent predicate. Invalid intent returns `staleContext`, never authorizing navigation. Exact PID/name/repository/context/epoch checks and registry-only hydration remain required.
- No existing bounded exact-ID cold registry hydration API was found in the inspected engine: `searchColdPatientsNow` is name-based, whereas `fetchPatientHistoryNow` fetches history and is forbidden for this task. A clicked identity beyond the existing 50-row cold name cap remains a fail-closed limitation; no RPC or history-fetch fallback is added.

## Verification ledger

- Initial `agent10-red` invocation: compile failure from the new test using `visits` instead of existing `visitCount`; test fixture corrected without product changes. Not behavioral RED evidence.
- Behavioral RED: serial `agent10-red`, log `.superpowers/phase4-verification/agent10-red-20261205-233951973.log`, exit 1; 3 passed /19 failed. Actual wrong-holder expansion, mixed-PID guessing and Unicode/prefix failures reproduced; four intent tests failed because the optional API did not exist yet (dynamic invocation kept the other regressions executable).
- First GREEN: serial `agent10-green`, log `.superpowers/phase4-verification/agent10-green-20261205-234235914.log`, exit 0; 25 passed. Includes exact returned PID/file code, collision order, legacy shared-phone ambiguity, inherited phone/money, Unicode/formatted/secondary/short phone queries, final-ID search ties, expired/unmounted intent, callback-before-ref safety, wrong ID, warm/cold repository replacement, context retirement and registry-only hydration.
- Self-review (no nested reviewer per task authorization) found that per-phone trimming could alter the old clinic display whitespace. Follow-up serial `agent10-red`, log `.superpowers/phase4-verification/agent10-red-20261205-234422494.log`, exit 1; 25 passed /1 failed on exact display whitespace. The correction restores the original display-building expression and keeps separate deduplicated raw phone values for search.
- Pre-parent-review GREEN: `.superpowers/phase4-run-tests.ps1 -Label agent10-green -Tests test/phase4_search_association_test.dart`, log `.superpowers/phase4-verification/agent10-green-20261205-234643758.log`, exit 0; **26 passed /0 failed**. Only the authorized targeted test was run, serially through the wrapper. Owned Dart files formatted; read-only `git diff --check` returned exit 0 (only the repository's LF/CRLF warning).
- Full suite/analyzer/integration and real widget disposal coverage belong to parent/consumer owners and are not claimed by this helper test.

## Remaining limitations

- Legacy rich `LandingResult` cannot represent a registry-only patient without fabricating an aggregate; unproven associations remain empty. Canonical thin identity search is the intended complete path.
- Existing name-only historical m392 fixtures assert name-based association; this task intentionally rejects that unsafe behavior. Parent must assess old expectations without weakening the new exact-holder regression.

## Implementation/API details

- `LandingResult(agg, clinic, {String? patientId, String? fileCode})` retains the two positional arguments; exact matched registry metadata is available for optional consumer use, never synthesized for ordinary rich results. Per design, ordinary identity callers use the thin search flow instead; this worker does not certify their integration.
- `PatientAgg` retains at most two distinct evidence IDs (two already prove ambiguity), including in `collectEntries:false` maps. No financial reducer, money formula, grouping key, inherited-identity resolver, raw row or stored ID is rewritten.
- After parent review, code matching requires exact singleton PID evidence; no primary/inherited/secondary phone or name-only match can replace PID proof. Registry-only/mixed/unresolved rich aggregates return empty rather than fabricated totals.
- Phone comparison uses existing `normPhone` for canonical international/trunk equivalence; a local digit-folding-only path preserves zero/short partial queries. Prefix digit folding follows the existing core file-code digit families but intentionally does not require full barcode/suffix validation. No global normalizer/index rewrite.
- `ClinicPatientRow` adds optional `searchPhones` for individual raw phone values; matching does not concatenate country prefixes across separate phone fields. Display remains a separate compatibility value.
- Read-only integration inspection found Agents05/08's shared unified/debt callers now pass `isCurrent` to the helper. Their actual widget lifecycle tests remain those owners' responsibility. Omitting the callback intentionally retains legacy default-true behavior and cannot provide widget-liveness protection by itself.

## Parent review correction — filtered phone uniqueness is not proof

- Finding verified in `fileCodeSearchResults`: `holdersByPhone` was built solely from `codeRows`, already filtered by the code query. P1/code150 alone did not rule out a same-name/same-phone P2/code260 outside that subset.
- Ruling (supersedes the initial phone-only association allowance): require exact singleton aggregate PID evidence; remove phone-only association inference rather than add an authoritative full-registry API outside this task's scope. The deliberate cost is an empty rich result for PID-less legacy phone aggregates, even when the filtered query contains one holder. Thin registry results remain the appropriate exact-identity representation; money/grouping/inheritance are unchanged.
- Added regression first: full fixture contains P1/code150 and P2/code260 sharing canonical phone; only P1 is passed after filtering. The legacy phone-only aggregate must not be attributed to P1. The prior owning phone-positive assertion now rejects association for this reviewed proof requirement; separate Unicode/formatted/short/secondary search tests remain intact.
- Serial review RED: `.superpowers/phase4-run-tests.ps1 -Label agent10-red -Tests test/phase4_search_association_test.dart`, log `.superpowers/phase4-verification/agent10-red-20261205-235111207.log`, exit 1; **25 passed /2 failed**, specifically the revised phone-only assertion and the new outside-query P2 regression.
- Implementation removes `holdersByPhone`, `phoneProven` and the now-unused aggregate phone-evidence set. The code-row iterable is consumed directly once; no new API, authoritative-registry fetch, money/inheritance change or unowned edit was introduced.
- Final review GREEN: `.superpowers/phase4-run-tests.ps1 -Label agent10-green -Tests test/phase4_search_association_test.dart`, log `.superpowers/phase4-verification/agent10-green-20261205-235237070.log`, exit 0; **27 passed /0 failed**. The same suite retains exact-holder collision, financial/inherited-phone, Unicode/formatted/short/secondary-phone matching, display-preservation and registry-intent assertions. Owned modified Dart files formatted; no full-suite/analyzer claim.
