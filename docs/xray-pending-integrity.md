# Pending X-ray original integrity

The upload pipeline formerly fell back to the cached thumbnail when the local
full X-ray file was missing. That could turn a preview into the canonical
remote original, mark the pending row uploaded, and retire the temporary key.

The upload path now accepts only a nonempty local full file. New ingestion
persists the compressed full-file SHA-256 and byte length; retries reject a
mismatched known length or SHA-256. A rejected item remains pending, retains its
metadata and thumbnail, and makes no remote upload or remap. The preview
fallback remains a display-only behavior. Legacy rows without a usable hash
or length retain their existing full-file upload path; no unavailable fact is
invented.

Synthetic tests exercise full-file and preview storage across a real database
close/reopen, missing and truncated originals, same-length substitution, and
one successful upload after the exact original is restored. They also check
both ingestion paths record the actual stored full-file checksum.

Scope limits: a missing original is not reconstructed from a thumbnail; it
needs an independently verified original or backup. This fix does not change
remote receipt/HEAD confirmation policy, account-switch handling, vault key
assignment, or cleanup activation. Those require separate acceptance testing.
No production storage, queue, CAS or cleanup policy was modified.
