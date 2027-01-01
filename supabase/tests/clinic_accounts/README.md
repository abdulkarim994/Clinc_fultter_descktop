# Clinic accounts and booking alerts, on a local PostgreSQL 17

Checks migrations `20261231080000` (A, speed) and `20261231081000` (B, alerts)
against the real migration chain. Synthetic data only; never point it at a
Supabase project.

```sh
PGHOST=/var/run/postgresql PGPORT=5432 PGUSER=postgres supabase/tests/clinic_accounts/run.sh
```

The user must be a superuser of a throwaway cluster (roles and databases named
`clinic_accounts_*` are created and dropped). Set `jit=off` when reading times.

| File | What it proves |
|---|---|
| `base.sql` | Tables and helpers older than migration 0012, rebuilt from column lists, with stand-ins for auth, realtime, cron, net and vault |
| `seed.sql` | Two tenants, 12 clinics, 10 kinds of account |
| `reads.sql` | Every member read, same output before and after (A) for each account |
| `isolation.test.sql` | What a clinic account reads equals the plain rule, no other clinic or tenant |
| `alerts.test.sql` | Which changes alert, receipts, cancellation, secrets, access at delivery |
| `timing.sql` | First-page times on a 180k-row tenant (`TIMING=1`) |

Not covered: PostgREST, GoTrue tokens, Realtime delivery, Firebase, and the
functions that exist only on the live server.
