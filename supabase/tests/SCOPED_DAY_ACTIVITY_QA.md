# Exact day activity: disposable local acceptance

Run from the repository root with the locally installed PGlite npm package:
```sh
node supabase/tests/run_scoped_owner_day_activity_local.mjs --fixture-only ../clinic-ci/pglite
```

The witness refuses non-local prefixes/URLs and creates a fresh in-memory
PostgreSQL/WASM database. It loads the actual migration and repository
membership, clinic-name, visibility and date-index helpers. The external global
admin registry is denied in this reduced fixture, not simulated as a grant.
The 83,820 synthetic source rows contain 13,000 historical appointments, 69,500
records, 1,300 prosthetics and targeted edge rows across two owners.

All five assertion groups passed:
- Exact owner/clinic/date operational counts, including a break appointment;
  excludes debt/expenses, wrong/unassigned clinic, foreign owner, tombstones,
  malformed dates and date/timestamp representations outside canonical keys.
  Result has only protocol and scope identifiers plus counts; no record payload,
  name, notes, amounts or income estimate.
- Adjacent year boundary, empty day, malformed or nonfinite dates, and identical
  counts under UTC+14 and UTC-10 session timezone; no inference from incomeDate.
- Exact clinic and tenant checks, wrong/no/multiple clinic config fail closed,
  clinical/finance/booking/both members, tenant admin, revoked, unauthenticated
  context and anonymous role denied; other owner sees only their own rows.
- Actual index selected for the inner date selection and source row count and
  UTC-normalized source-content fingerprint unchanged.
- Rollback removes the endpoint only; no change to source contents; reapply
  restores the exact same result.

Observed local measurements (PGlite, synthetic, one fresh run):

| Operation | Elapsed | Serialized JSON bytes |
|---|---:|---:|
| Owner exact day | 13.997 ms | 209 |
| Adjacent day | 2.915 ms | 209 |
| Empty day | 2.504 ms | 209 |
| Other owner | 1.968 ms | 209 |
| After rollback/reapply | 3.166 ms | 209 |

Each is one SQL call, not measured HTTP traffic. EXPLAIN ANALYZE of the inner
source selection selected `idx_sync_rows_user_entity_date_c`, 0.205 ms
execution (excludes the visibility function and RPC overhead). Node/WASM
process RSS was 599,646,208 bytes on the initial exact-day call; this is not
Flutter/device RSS. These are neither production nor device performance
measurements, and do not establish complete historic data coverage.
