# Explicit QA appointment-note conflict resolution

A network failure or missing receipt is not proof of a conflict. Only an
explicit rejection from the dedicated appointment note CAS endpoint records
`conflict_confirmed` on the still-pending exact intent. Generic retry cannot
rebase that intent or send it through legacy full-row LWW.

In the already-authorized exact active patient profile the specific pending
appointment now displays a review-conflict action (no server request on view).
The action verifies the owner, clinic, active registry, local intent revision,
server capability, and latest exact appointment. The comparison is available
only when the change is notes-only and all other domain fields still agree.
The owner may keep the edit pending, or explicitly confirm sending their note
instead of the displayed server note. The current session/permission fence
is checked while the dialog is open, and a second exact proof must match the
same server revision and entire displayed payload before any local commit.

A successful local confirmation atomically replaces the old rejected intent
with a new mutation ID and fresh base revision, retains the intended note and
old immutable local receipt, records an audit event containing revision
coordinates only, and removes only that appointment's generic quarantine.
The usual dedicated CAS dispatch must still acknowledge the new request;
local confirmation is not a server sync confirmation. New changes during the
comparison, other appointment fields changing, missing or unknown receipts,
revoked permissions, stale identity, or server protocol unavailability leave
the prior intent unchanged and pending. No universal conflict resolution or
production cohort activation is implied.

Synthetic unit and profile widget tests exercise compare-only retention,
explicit local rebase, subsequent dedicated receipt, stale proof, unsupported
changes, and revoked permissions. No production writes are part of this work.
