# Stabilization 2026-12-22 — progress

## Done
- DB (applied to Dentaldk, additive, rollbacks in supabase/rollback): 0146 RLS fast path · 0147 per-account receipts (WhatsApp semantics) · 0148 patient directory paging RPCs · 0149 monthly close / reopen / audit log (cron: day 5, 03:00 Tripoli).
- Flutter (notifications): checks no longer disappear; ✓ / grey ✓✓ / blue ✓✓; v2 RPCs; delivery ack on inbox arrival, read on open (per account); "جديد" badge; realtime token renewal every 10 min; clinic-inbox:<uid> live refresh.

## Findings that avoided extra code
- Patients list: the app already does local keyset paging of 20 + AppSkeleton + server search_patients_v2 with 20-per-page and no full-record fetch until open. `list_patients_page` / `search_patients_page` (0148) are available but NOT wired, to avoid a parallel path.
- month_closed: apply_changes returns a per-op `rejected`; push.dart already quarantines such rows locally (never deletes).

## Not done (needs owner decision / next round)
- Wire get_money_months / get_money_year in the profits screens and a «إعادة فتح الشهر» UI (reopen_money_month / finish_reopen_money_month / get_money_audit).
- Open notification -> jump to the booking list entry with a «جديد» tag on the booking itself (inbox shows the tag; booking list not wired).
- Phase 06 (housekeeping) and 01c (cron history TTL) — deliberately deferred; no data deleted.
- Windows manual test of focus loss / dialogs (only widget tests run).
