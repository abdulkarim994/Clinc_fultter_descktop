# Scoped calendar local synthetic acceptance

Run only the deliberately in-memory fixture (PGlite 0.6.4):

```sh
node supabase/tests/run_scoped_calendar_week_local.mjs --fixture-only /path/to/local/pglite/npm-prefix
```

The runner rejects URLs, creates a new PGlite database and closes it. No
remote staging/production connection, credentials, patient data, production
migration, or appointment writes are involved. This is a reduced test schema,
not a complete Supabase/RLS or deployed partition reconstruction. It loads
actual membership, permission, payload, clinic-name and calendar functions,
and the documented baseline C-date index; global admin registry is mocked
deny-only, never a privileged authorization grant.

The 13,034 synthetic rows contain 13,000 unrelated historical appointments
plus 21 exact week appointments, malformed legacy fields and dates, foreign
tenant/clinic rows, tombstones, out-of-range dates, unrelated entities and
configuration. Initial execution of the old calendar RPC exposed a nested
private-marker string by stringifying object-valued patient_name. The revised
RPC has bounded nullable string display fields and a canonical 1–7-day
membership check behind the unchanged indexable range; no untrusted date cast.

Actual run: all six groups passed (20/1 keyset, scalar projection, malformed
date and range exclusions, invalid cursor/clinic denial, owner/member/admin/
revoked/anonymous isolation, unchanged row count, rollback/reapply). Observed:

| Operation | Local elapsed ms | Serialized response bytes |
|---|---:|---:|
| First 20 | 27.274 | 3,557 |
| Terminal 1 | 4.690 | 364 |
| Empty week | 2.757 | 196 |
| Other exact owner, one visible row | 3.171 | 324 |
| Reapply, first 20 | 5.424 | 3,557 |

Inner date-range `EXPLAIN ANALYZE` used
`idx_sync_rows_user_entity_date_c`, execution 0.767 ms. Each observed
call is a single local DB request; serialized response bytes are not actual
network transfer. Whole Node/WASM process sample RSS reached ~426 MB, not
mobile application memory. No production performance, offline sync,
mutation, full calendar completeness, real-time updates or device interface
claims follow from this witness.
