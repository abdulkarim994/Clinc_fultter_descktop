# Default patient search v2 single-rank optimization — synthetic QA

The migration replaces only the existing `search_patients_v2(text,integer,text,text,integer)` body. It keeps the actual `member_sync_rows` security-barrier view and projected payload, registry home clinic, all rank buckets and keys, cursor, and authenticated execute ACL. No sparse-mode requirement, raw table source, new clinic semantics, index DDL, clinical data mutation or extra cap. Rollback restores the original function.

Original code repeated Arabic normalization and ranking across five branches. The optimization materializes the union of all original candidate predicates through the same secure view, normalizes each candidate once, assigns the same exclusive rank, and returns the same ordered keyset after the existing limit. It never resolves a linked clinic as v3 does.

## Reproduce (isolated only)

```sh
node supabase/tests/run_default_search_rank_benchmark.mjs --fixture-only /path/to/pglite-prefix
NODE_PATH=/path/to/pglite-prefix/node_modules node tool/patient_default_search_rank_equivalence.cjs
```

Default runner executes all cases and exhaustive member traversal. Optional `DEFAULT_SEARCH_BENCH_CASES` and `DEFAULT_SEARCH_BENCH_EXHAUSTIVE=0` allow resuming a slow local run. No URLs or credentials accepted.

## Actual earlier synthetic run, recovered observations

Same 93,865-row, 6,500-patient, 3-tenant fixture plus one exact cross-clinic link. Identical actual member view, data, indexes and alternating old/new execution order. Median milliseconds of three first-page calls, PGlite 0.6.4; observations measured before the scratch reset, not newly measured production timings.

| Search | Before | After |
|---|---:|---:|
| Owner Arabic compound | 1,141.387 | 377.756 |
| Owner reversed words | 993.594 | 321.003 |
| Owner typo | 967.137 | 348.946 |
| Owner partial | 754.095 | 184.079 |
| Owner exact file | 643.361 | 171.749 |
| Clinical member compound | 4,817.618 | 1,021.292 |
| Clinical shared patient exact file | 4,398.351 | 938.836 |
| Clinical forbidden exact file (empty) | 4,578.328 | 948.672 |
| Finance-only member compound | 4,217.556 | 812.438 |
| Combined member partial | 3,696.569 | 821.439 |
| Other tenant exact file | 131.142 | 35.321 |
| Literal wildcard (empty) | 553.059 | 91.695 |

Each result array matched exactly including registry home clinic and rank/order. Clinic A member with exact linked child of registry home B still received home B; unlinked B patient and revoked actor returned zero. Exhaustive representative traversal compared all 1,364 authorized results over 28 pages of up to 50 without duplicates and rollback passed.

After workspace recovery a fresh representative owner-compound run also passed: median 1,076.280 → 383.951 ms (three alternating samples), exact equality for the first 60 visible IDs and successful rollback. The compact witness was reconstructed and rerun: PASS 93 exact ordered comparisons across varied page sizes, 245 unique fuzzy hits, owner/admin/clinic/booking roles, Arabic compound/reversed/typo, phone/file, literal wildcard, ACL and rollback.

These are local synthetic results, not production or native UI timings; the clinical-compound median is slightly above one second, so no universal <1s claim. No live data, production migration, or publication performed.
