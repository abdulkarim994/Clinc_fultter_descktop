# Phase 4 implementation — Agent03 local patient search

## Scope and interface

Read the Phase4 design, implementation task03/global constraints, and discovery07/01/06 before implementation. Modified only the owned repository files and owning test, plus this report. No nested agents, git mutation, dependencies, production access, Windows changes, shared tests, Phase3 files or `patients_logic.dart` edits. Existing unrelated dirty work was left intact.

Implemented the pinned interface in `lib/data/repositories/patient_search_repository.dart`:

```dart
LocalPatientSearchRepository(Repositories repos)
PatientSearchResult searchPage(String query, {
  PatientSearchCursor? after,
  int limit = 21,
  String? clinic,
  Set<String>? allowedClinics,
})
```

Agent04 can import this file directly. A call returns at most `clamp(limit, 1, 50)` thin rows. The caller owns the lookahead: for a twenty-visible page, request21 and continue after the twentieth **consumed** row, not the twenty-first lookahead. The pager itself retains no rows or hidden source cache.

## Behavior and rulings

- Canonical identity is the exact nonblank live registry ID. Results contain only ID, raw name, raw file code, effective clinic, bucket and sort key. No name/phone/code deduplication, registry mutation, history import, full-history projection, financial aggregation or all-map fallback.
- Total order is `(bucket, sort_key COLLATE BINARY, id COLLATE BINARY)`; continuation uses the identical exclusive tuple. Buckets are exact0, word/name/file prefix1, contains2, similar3. Similarity reuses `trigramSimilarity` through a connection-local read-only SQL scalar; its inverse numeric prefix sorts higher similarity first. There is no hidden200/640 similarity/candidate cutoff.
- Owner predicates use `LocalDb.ownerPredicate`: current owner plus null-owner legacy rows, or the existing unrestricted owner policy when no owner is active. Registry and clinical-link owner checks precede the final LIMIT.
- Null clinic permits are unrestricted; empty permits deny. Selected clinic never grants access. A home/first-seen clinic can identify a registry-only card's context, but it is not the entire clinic relation. For a shared patient, a permitted context can instead come from a live owner-visible exact `patient_id = registry.id` link in records, prosthetics or debts. Clinic JSON overrides are guarded; invalid JSON falls back to the existing physical clinic column. False/null/nontext overrides do not grant a clinic. Home context is preferred when eligible; otherwise the deterministic lexicographically first eligible linked clinic is used. An explicit selection narrows that choice.
- Ruling: legacy raw-name/alias-only history does not prove canonical identity. Activity-only names never mint IDs or authorize a registry namesake. These unresolved cards remain with the existing rich-card callers/Agent10, rather than being silently relabelled canonical by this pager.
- Query classification and normalization call the existing shared helpers; their public implementations are untouched. Phone matching uses canonical ASCII/Arabic/Persian digit folding and punctuation removal for primary and guarded scalar/numeric phone2. The shared phone-shape classifier remains authoritative for pager query mode; legacy explicit phone search still accepts short canonical fragments without imposing the pager's classifier minimum.
- Ruling: normalized registry candidate completeness cannot rely on raw equality or the SQL trigram norm alone. `registryByNormName` uses exact Dart `arNorm` via a scalar column predicate and returns every owner-visible matching registry candidate, without a cap. This deliberately permits a registry-name scan to preserve short names, missing-trigram, Unicode/long-space ambiguity detection. It does not scan histories or decode unrelated registry blobs.
- `patients_repository.dart` also repairs legacy phone/fallback Unicode handling and malformed phone2 JSON, and adds local-only digit folding plus literal LIKE escaping to prefix suggestions. Stored file numbers and full exact barcode validation are unchanged. ID is added only as a final tie-breaker to old name/phone/fallback suggestion ordering; normalized file-prefix order adds ID after the normalized code. Existing suggestion limits and nullable failure contracts remain suggestion APIs, not a completeness claim.

## Tests and actual evidence

All test invocations used only the authorized serial wrapper and `test/phase4_local_search_test.dart`.

| Invocation / log under `.superpowers/phase4-verification/` | Actual outcome |
|---|---|
| `agent03-red-20261205-233748085.log` | Compile RED: new repository import/class did not yet exist; not a behavioral reproduction. |
| `agent03-red-20261205-233938045.log` | Behavioral RED after pager integration:4 passed/3 failed. Legacy Unicode phone returned null with malformed JSON; Unicode file-prefix returned no holders; short normalized registry lookup returned only one of two namesakes. |
| `agent03-green-20261205-234136001.log` | 7 passed after the legacy repairs. |
| `agent03-green-20261205-234303875.log` | Expanded coverage:7 passed/1 fixture failure. Current unguarded history expression indexes rejected malformed JSON at INSERT, before search ran. |
| `agent03-green-20261205-234510625.log` | Final8 passed, exit0. Isolated corrupt-history fixture explicitly drops only its records JSON expression indexes before seeding the malformed row; product schema is unchanged. |

Final command:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .superpowers/phase4-run-tests.ps1 -Label agent03-green -Tests test/phase4_local_search_test.dart
```

The final eight real-SQLite tests cover:

1. Independent fixed-ID oracle for45 registry-only IDs with alternating normalized spellings, reversed insertion, same sort keys,20/20/5 visible boundaries and terminal exhaustion.
2.650 earlier foreign/out-of-clinic candidates, owner-null legacy acceptance, denied selection/permits, shared exact-ID clinical evidence, foreign/deleted link rejection and no-owner policy.
3. ASCII/Arabic/Persian query and stored phones, international/trunk/formatted phones including stored tab/NBSP, secondary-only/numeric phones, malformed/null/array/object JSON, raw-value snapshot equality and zero repository writes.
4. File-prefix digit folding, colliding holders, exclusion of an unrelated same-name code holder, exact result/code association and literal escape handling.
5. Short normalized names, all namesakes, missing trigram table, long-space normalization and owner exclusion.
6. Exact/prefix/contains order plus205 same-name similar IDs, continued in bounded batches with no similarity cap.
7. Shared contexts from records/prosthetics/debts, JSON override denial, malformed history JSON guard and refusal to infer a namesake PID from legacy activity.
8. Large registry blobs and1000 history rows do not appear in the returned projection: one SQL call, only the six thin output columns,1..50 returned-row bounds, no write-counter or native `total_changes()` increase, and explicit failed result on a broken database rather than empty success.

Formatted only the three owned Dart files. Self-reviewed the owned diff; no nested/fresh reviewer was spawned. Parent owns integration review, global analyzer and full suite; none was run or claimed here.

## Precise limits / remaining integration work

- **Returned-row boundedness is not an internal scan bound.** SQL normalization, contains/phone checks and similarity may visit the authorized registry; correlated clinic authorization may probe matching clinical links and sort their clinic candidates. CountingDb counts returned projections, not SQLite VM steps or rows visited. No latency, scan-bound, index-plan or native-device performance acceptance is claimed.
- `registryByNormName` remains intentionally uncapped for ambiguity detection and returns full matching registry rows, as its existing API requires. The new pager does not call it or any full-row/history loader.
- Shared-patient proof is intentionally conservative and exact-ID-based. Alias/name-only links cannot unlock a scoped canonical hit. One pager row per registry ID chooses one effective clinic for the current presentation scope; it does not redefine multi-clinic financial cards.
- No cross-page snapshot guarantee under concurrent edits; the session/factory owners must restart on repository/owner/permit/query changes. This synchronous repository has no HTTP/cancellation responsibility.
- Phone query shapes follow the existing shared classifier (including its accepted separator set); matching normalizes arbitrary stored formatting. No global normalization/index semantics were rewritten.
- Caller wiring, unresolved rich-card retention, exact opening, remote/local replacement, live scope invalidation and final Phase3/global regressions remain the corresponding owners'/parent's acceptance work. These eight tests are local repository evidence only.
