# Scoped patient search v3 single-rank optimization — synthetic QA

This migration replaces only the existing `search_patients_scoped_v3(text,integer,text,text,integer,text,text[])` body. Same thin response, rank keys, cursor and authenticated ACL. No schema/index DDL, data writes or prior migration changes; rollback restores the prior v3 body. 

Candidate predicates are a superset of the original bucket predicates. Normalize once, classify the same rank, iterate sorted candidates after the same cursor. For each candidate verify live registry visibility and exact server-linked permitted clinic before emission. Only authorized emitted hits spend the page budget. No raw candidate cap, hidden-prefix starvation, name association, local hydration or historical payload output.

## Reproduce (isolated only)

```sh
node supabase/tests/run_scoped_search_rank_benchmark.mjs --fixture-only /path/to/pglite-prefix
NODE_PATH=/path/to/pglite-prefix/node_modules node tool/patient_scoped_search_rank_equivalence.cjs
```

Optional `SCOPED_SEARCH_BENCH_CASES` and `SCOPED_SEARCH_BENCH_EXHAUSTIVE=0` allow local resumption. No live database URLs or credentials.

## Actual earlier synthetic run, recovered observations

Same 93,865-row/6,500-patient/3-tenant fixture plus one exact cross-clinic link. Identical data/indexes, old/new alternating, median milliseconds of three first-page PGlite 0.6.4 calls. Measurements were observed before scratch reset, not new production timings.

| Search | Before | After |
|---|---:|---:|
| Owner Arabic compound | 1,631.337 | 692.542 |
| Owner reversed | 1,642.223 | 642.966 |
| Owner typo | 1,404.698 | 551.569 |
| Owner exact file | 27.155 | 11.346 |
| Clinical member compound | 1,994.355 | 586.279 |
| Clinical cross-clinic exact file | 27.612 | 13.566 |
| Combined member partial | 552.194 | 127.486 |
| Other tenant exact file | 19.222 | 9.499 |
| Literal wildcard (empty) | 301.826 | 124.122 |

All measured old/new wire arrays equal. Forbidden clinic and revoked actor return none; shared patient returns confirmed linked clinic, not home guess. Exhaustive representative member traversal: 1,364 unique hits across all 28 pages, exact equality, rollback passed.

After recovery compact witness reconstructed/rerun: PASS 72 exact page comparisons at limits 1/7/20/21/50, all 245 fuzzy hits, owner/admin/clinic roles, denied hidden prefix, exact cross-clinic, phone/file, Arabic typo/reversed, literal wildcards, ACL and rollback.

These are synthetic DB-only observations, not production Supabase/HTTP/native UI performance guarantees. No live data, migration application or publication.
