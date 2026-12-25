# Legacy startup: X-ray backfill guard lookup

The shared startup path invokes the synchronous legacy X-ray backfill from
`applyAutoSync` after the shell's first frame. For each retired picture key,
the old backfill queried and decoded the persisted deleted and superseded key
lists (up to 5,000 entries each), then performed linear membership checks.
The work grew with both the number of images and the size of the guards.

The backfill now captures both existing guard lists once inside a synchronous
`LocalDb.transaction` and checks their union by set membership. That transaction
blocks concurrent SQLite writers and defers the normal sync kick until commit.
The current owner/epoch is checked during the pass and before recording the
backfill fingerprint. The existing row tombstone, guard, name, and write
permission logic is not skipped or deferred. Each later invocation reads fresh
guards rather than retaining a cache across account changes.

Synthetic local Python/SQLite microbenchmark (not Flutter or real-device
startup timing): 1,200 synthetic keys, 5,000 entries in each guard, five runs.
Old guard membership loop: 1,800 metadata reads, median 722.263 ms.
One snapshot loop: 2 reads, median 2.235 ms. Both returned exactly the same
1,200 guarded keys. Regression coverage in `m355_xray_rows_source_test.dart`
also checks the exact SQLite read count, row creation/naming, tombstones,
superseded rows, fresh guard snapshots and post-commit sync kicks.

This change reduces local synchronous work only. It does not prove that legacy
startup is thin, change financial/month coverage, skip required replication,
enable the experimental sparse mode, or certify phone/desktop launch timings.
