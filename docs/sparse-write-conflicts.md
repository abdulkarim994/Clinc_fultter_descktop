# Sparse write conflict stop (QA only)

The legacy `apply_changes` endpoint uses whole-row HLC last-writer-wins.
A completed scoped pull is not a server-side compare-and-swap: another device
can write after the response and before the next push. Changing clocks or
retrying blindly can therefore overwrite someone else's edit.

This patch leaves the production legacy path untouched. In selective mode,
existing or ambiguous revisions, tombstones and control settings are never
sent through generic LWW. A scoped pull preserves the original dirty local row
regardless of local/remote HLC ordering; a different remote revision records
an owner/entity/id-specific durable stop marker. Same-base dirty rows also
need an atomic write protocol. The marker stores only revision metadata, not
another medical payload. The normal retry/repair action cannot clear it;
account cleanliness and UI quarantine counts include it. A complete read
window with unresolved writes is reported as partial. Dirty control state is
not certified as setup/security proof. Existing dedicated appointment note
CAS continues through its separate idempotent receipt protocol, and scoped
never-synced live appends can still use the generic endpoint with strict ACK
verification. A missing or inconsistent append ACK is not accepted as synced.

This is **conflict preservation, not conflict resolution**. Existing generic
edits and deletes need entity-specific CAS or a validated field-update protocol
before real rollout. The append path is not universal atomic create-if-absent;
exact unique IDs and completed scope proof are still required. Permission
revocation remains authoritative: the existing clinic permission projection
purge may remove newly unauthorized payload, and this patch preserves only the
metadata witness in that circumstance (not visible or recoverable medical
contents). An encrypted, authorized recovery design for that case is outside
this patch. No production enrollment or schema mutation is involved.

Synthetic tests exercise clock ordering, restart, repair, hidden local work,
independent control readiness, append acknowledgment, and dedicated CAS. No
production database or patient records are involved.
