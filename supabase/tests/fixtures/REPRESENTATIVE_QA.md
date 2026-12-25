# Representative synthetic clinic acceptance (isolated fixture)

This is a repeatable, local-only PostgreSQL/WASM acceptance harness, **not**
an instruction to seed a connected Supabase environment. No patient data,
live records, production project, credentials, or network are accessed.
The SQL seed refuses a non-PGlite engine, missing fixture-mode marker, or
nonempty clinical/member tables. The JS runner requires explicit
`--fixture-only`, rejects database URLs, constructs a new in-memory engine,
and closes it on exit. It deliberately cannot connect to a staging or
production project. Any future real hosted staging validation requires a
separately authorized, independently verified isolated project.

## Reproduce without a live service

Use Node and an existing local installation of the same PGlite dependency
measured here (0.6.4). In the repository root:

```sh
node supabase/tests/run_representative_clinic_local.mjs --fixture-only /path/to/local/pglite/npm-prefix
```

If that package was not already provisioned, install its pinned version into
a disposable npm prefix, independently of the app:

```sh
npm install --prefix /tmp/clinic-qa-pglite --no-audit --no-fund @electric-sql/pglite@0.6.4
node supabase/tests/run_representative_clinic_local.mjs --fixture-only /tmp/clinic-qa-pglite
```

The second command is entirely local; no database URL or Supabase token is
accepted. The first command downloads an official package from npm only
when necessary. No app dependencies change. Don't apply the fixture SQL via
Supabase migrations, psql or the production dashboard.

## Coverage

Actual repository normalization, permission/projection functions, member
view, directory/search, summary/section, exact revision proof, and
single-clinic treasury SQL definitions are loaded into a reduced disposable
schema. It includes the raw patient-link baseline index documented in
0120/0121, normalized history indexes and the directory keyset index. This
does **not** reconstruct the full production partitioning, data distribution,
extension version or migration history.

The generator creates 93,865 rows over 3 independent tenant IDs:

| Entity | Rows |
|---|---:|
| Synthetic Arabic patients | 6,500 |
| Visits / payment records (382 tombstones) | 69,528 |
| Debts | 2,166 |
| Appointments | 13,000 |
| Prosthetics | 1,300 |
| X-ray metadata (no real image) | 651 |
| Assigned expenses | 720 |

Names are generated synthetic strings prefixed with اختبار; intentionally
duplicate names, diacritics, normalized spelling, compound names, legacy
unlinked records and identical registry/file codes across tenants exercise
ambiguity and privacy. Phone numbers remain blank. Fixtures span 2021–2026,
cash/transfer, precisely paired debt and installment, analysis records,
tombstones, one heavy 55-row exact profile, owner, clinical-only,
finance-only, combined permissions, revoked member and anonymous actor.

Ten acceptance groups passed: refusal without explicit mode/repeated seed,
dataset counts, directory hard limit/keyset, Arabic normalized+partial search
and exact code, exact money, heavy section/tombstone/page and metadata-only
images, exact server revision proof, scoped treasury for current/historical
month, role/tenant isolation and index/unchanged fixture row counts.

## Actual local synthetic observations

Observed using PGlite 0.6.4 on 93,865 generated rows. Each result is one
database call; bytes are UTF-8 JSON serialization sizes, **not actual HTTP
transfer sizes**. Timings are an isolated local WASM observation, not
production or device timing.

| Operation | Elapsed (ms) | JSON bytes | Visible/wire rows |
|---|---:|---:|---:|
| Directory initial | 11.530 | 3,441 | 20 |
| Directory next | 9.620 | 3,441 | 20 |
| Directory third | 5.862 | 3,329 | 20 |
| Arabic normalized compound | 1,030.888 | 3,294 | 21 (20 + lookahead) |
| Exact file code | 387.551 | 166 | 1 |
| Arabic partial search page 1 | 454.705 | 3,634 | 21 |
| Arabic partial search page 2 | 377.606 | 3,634 | 21 |
| Arabic partial search page 3 | 391.233 | 3,634 | 21 |
| Heavy exact summary | 16.738 | 485 | 1 |
| Exact record page 1 | 13.122 | 10,551 | 20 |
| Exact record page 2 | 5.646 | 8,569 | 20 |
| Exact record page 3 | 4.017 | 6,381 | 15 |
| Debt section | 1.737 | 615 | 1 |
| Appointment section | 1.846 | 1,085 | 2 |
| X-ray metadata section | 1.945 | 518 | 1 |
| Exact revision proof | 50.556 | 358 | 2 |
| Restricted clinic directory | 549.697 | 3,201 | 20 |
| Treasury December 2026 | 189.774 | 329 | 1 |
| Treasury January 2024 | 41.127 | 343 | 1 |

Inner directory `EXPLAIN ANALYZE` used
`idx_sync_rows_live_patient_directory_name` (20 rows, 1.518 ms).
Sampled whole host Node/WASM process RSS reached about 803 MB; this is **not**
the Flutter app's RAM usage. Seed took 5,745.589 ms. The normalized compound
search exceeded the requested one-second goal in this run; two earlier local
runs measured 951.383 ms and 1,456.358 ms. Do not claim
the target is universally met. Restricted-directory access also needs
separate hosted latency measurement. No measured production baseline was
collected; no before/after speedup is asserted here.

The exact profile subtotal is 322,375 gross cents, 315,075 paid cents and
7,300 remaining cents; legacy name-only rows are warned about, not assigned.
Treasury December assigned-clinic cash equals 2,318,150 cents, independently
derived from 833 linked debt payments and the heavy profile's explicit
receipts. This is not consolidated annual profit or a closing balance.
The existing narrow SQL and native QA harnesses remain complementary.
Missing here: full real-project migration/cron tests, production network,
device restart, cross-device conflict propagation, physical phone testing,
complete blob storage and live accounting parity. Keep production flags
closed unless the applicable independent acceptance requirements are satisfied.
