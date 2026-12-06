# Offline date-reader regression checks

This test creates a disposable PostgreSQL database in memory using PGlite. It
never reads credentials, connects to Supabase, or modifies the application
database. Node.js and the pinned PGlite runtime are sufficient; Docker and a
separate PostgreSQL server are unnecessary.

From the repository root in PowerShell:

```powershell
npm install --prefix "$env:TEMP\clinic-date-sql-runtime" --no-save --ignore-scripts @electric-sql/pglite@0.6.1
node tests/sql/date_reader_regression.mjs "$env:TEMP\clinic-date-sql-runtime\node_modules\@electric-sql\pglite\dist\index.js"
```

The runtime is installed outside the repository and adds no project dependency.
The harness loads the actual authorization helper bodies from migration 0120,
the SELECT policy from 0122, and the pre-change functions from rollback 0137.
It compares complete RPC results and SQL errors before and after loading
migrations 0136 and 0137, using synthetic records only.

Coverage includes owner, clinic members, no assigned clinics, revoked member,
foreign tenant, no session, and service role; special settings and shared
patients; legacy month wildcard prefixes; limits and defaults; date bounds,
keyset cursors, tombstones, and the 2000-row range cap. It also proves that a
stricter SELECT policy still filters the final row lookup, and that a deliberately
weakened helper role check is detected by the direct-call security assertion.

These checks validate SQL behavior and isolation on an ordinary indexed table.
They do not model production partition pruning, network transport, production
collation, query latency, or the installed Flutter application.
