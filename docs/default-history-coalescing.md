# Default editor: redundant patient history requests

The editable profile still requires historical local rows for financial and
clinical sections. This patch does not replace it with the incomplete QA
preview or claim the legacy full editor is a thin read-only route.

Previously a process-wide ID/name set returned a false history error to a
second open while the first request was loading. Each engine now shares one
in-flight outcome per exact ID/name/owner/eviction generation; joined callers
receive the same source result and only the producer counts merged rows.
Different identities/name aliases and account contexts do not join. Failed,
capped, or partial results cannot certify complete freshness. Actual retry
starts a real request. Stopping the engine releases waiters, and retired
account/permission/eviction generations are fenced before every local batch.
The legacy freshness interval requires a versioned exact request proof rather
than an ambiguous old timestamp. Both existing legacy clinical eviction paths
atomically invalidate only `cold_hist.*` metadata after actual live-row deletion
and advance the eviction generation. No-op and failed transactions leave
freshness intact. Pending work and eviction eligibility rules are unchanged.

Synthetic tests assert 20 concurrent equivalent opens use one request/merge,
separate identities, retry, cap, cancellation, and actual legacy eviction
proof invalidation. The request count is a correctness test rather than a
latency or production benchmark. Navigation disposal still ignores stale UI
results; this is not transport-level abort on all route exits and does not
implement server-only editing of every section.
