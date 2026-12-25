# Two-clinic owner startup control diagnostic v1 (source only)

The existing `selective_sync_capability_v1` is explicitly a **single-clinic**
owner-preview contract. A multi-clinic owner cannot receive that admission;
this work neither changes the deployed SQL nor enrolls an owner, bypasses the
contract, starts a legacy sync fallback, or certifies complete local history.
The already-delivered APK is unchanged.

For a separately authorized diagnostic build only, add:

```
--dart-define=CLINIC_STABILIZATION_MULTI_CLINIC_STARTUP_DIAGNOSTIC=true
```

This works only with the existing UID/digest-matched
`CLINIC_STABILIZATION_PREVIEW=true` umbrella. The startup gate presents a
fixed read-only diagnostic card. Engine context is not admitted, shell is not
entered, repair/full-refetch is absent, automatic/reconnect/presence sync,
image queue dispatch/backfill and independent cache are disabled. A mismatched
UID, absent selector, or normal APK does not request this diagnostic.

The probe uses **only existing authenticated read-only RPCs**:

1. `my_membership`: active exact owner, tenant and clinic-record permission.
2. `selective_sync_capability_v1`: verified actor and definitive policy reply
   (a legacy missing RPC is not counted as a verified denial).
3. `account_config_probe`: configured exact set of 2–20 clinic names and setup.
4. `pull_sparse_scope_v1`, control only, at most two pages of 32 rows. Valid
   allowlisted settings only, strict keyset ordering, one pinned safety
   boundary, no patient/clinic scope request; exact split clinic set, center,
   setup and booking proof, no pending setup flags. The stricter diagnostic
   treats missing booking state as unresolved rather than defaulting it.
5. Recheck configuration and membership/permission epoch before reporting.

At most seven requests, each capped at five seconds. It holds row data only
in memory for comparisons, returns version/status/numeric request, clinic and
row counts and measured elapsed milliseconds, and never logs or persists the
actual clinic names/payloads or writes local rows/cursors. An account change,
malformed response, missing capability, staff/legacy-only control denial,
interrupted/capped control, or changed configuration returns a blocker without
fallback. Normal sign-in/session bookkeeping remains separate; the diagnostic
skips triggering the normal background membership-renew and license-watch paths.

A positive `verifiedControlPolicyDenied` result means that the bounded split
control read was verified and capability v1 denied admission. It **does not**
certify license/version readiness, all calendar/dashboard/finance sections,
shared-clinic rules, mutation/CAS/attachments, complete balance or local replica
coverage, cleanup, or actual two-device selective sync. Those remain mandatory
before a new multi-clinic admission contract is safe.

Synthetic tests cover the two-clinic positive read, permission and actor scope,
invalid data, paging boundary, no writes/cursors, disabled shell/engine/global
fallback, and account-specific opt-in. No production diagnostic, schema change,
APK build or server enrollment was carried out by this source-only change.
