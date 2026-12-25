# Exact patient editing: treatment creation boundary (source-only)

## Implemented narrow review edit
The ordinary saver allows zero amount only for the fixed documentation service
`مراجعة`. The new QA operation edits the **notes only** on one proven existing
modern review: exact registry primary ID, clinic, actor, record ID, numeric
zero amount, empty payment, no debt/analysis/prosthetic/report links. The
server checks registry sequence and record sequence/txid/HLC under row locks,
then patches notes and causal metadata only. An independently enrolled owner
and the dedicated client preview flag are mandatory. The client stages a
durable encrypted note overlay; it does not mutate or dirty the canonical
financial record until a matching CAS acknowledgment. Unknown/conflicting or
stale operations retain their text and block cleanup; no generic LWW fallback.
This does not enable ordinary treatment creation, debt payment, delete, price
changes, or full medical/treatment-plan editing.

## Why a positive-cost ordinary treatment is not yet safe in sparse mode
The current normal saver (`lib/features/records/record_saver.dart`) uses
`validateRecordInput` (positive amount for non-documentation services),
`quantize`, the existing per-service `buildRateSnapshot`, and the current
clinic configuration supplied by the caller. A normal new treatment may also
create debt/installment/analysis/prosthetic rows, update registry last_visit
and reactivation state. The conventional workflow gates historical/closed day
changes using local `dayclose:<date>` settings. A sparse device cannot prove
that local financial configuration, closed-day state, linked debts, aliases,
or archive/history are complete. Generic apply_changes may admit a new
append after scope refresh but does not atomically lock the clinic accounting
day and effective rate/config revisions while accepting the financial append.
A stale snapshot or concurrent day closure can create a historically incorrect
entry even when the amount and ID are unambiguous.

Before enabling even the simplest positive paid case (one current-day ordinary
non-prosthetic treatment, no debt/deposit/analysis/report), implement and prove
an actor-bound dedicated create-only server transaction:

1. Exact current live owner/clinic/registry revision and authorized accounting
   timezone; reject ambiguous identity or stale clinic scope.
2. Lock the exact clinic accounting-day closure row **against all closing
   writers** (including legacy routes; migrate the shared invariant before
   enabling). Reject a closed day or require separately validated explicit
   reopen/override through the established workflow.
3. Validate the effective server config/rate revision and freeze the same
   approved rate snapshot, rounding and one-payment accounting semantics as
   the existing saver; never accept stale or client-invented calculations.
   Verify configuration and closure checks in the same transaction as insert,
   including the no-row cases and concurrent changes.
4. Stable unique operation ID, exact immutable idempotency receipt, reject
   changed body/scopes; create only, no overwrite/resurrection or generic LWW.
   Preserve local pending intent through offline/restart/auth changes, and
   confirm only when actual server durable receipt exists.
5. Reuse existing sync_rows sequence/HLC, monthly summaries/day/treasury
   invariants; verify no duplicate payment, correct closed-month invalidation,
   balances and totals, both mobile and desktop. Keep unsupported debt,
   recurring, transfer, lab/prosthetic/analysis and historical cases unavailable.
6. Test a concurrent closure/config change, lost response replay, account
   switch, old clients, same-name identities, currency precision, synthetic
   large history and real native success/failure handling before activation.

No production migration, feature enrollment, release, or live data operation is
performed by this source-only change.
