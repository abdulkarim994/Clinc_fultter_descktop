# Stabilization 2026-12-22 — progress

## Done
- DB (applied to Dentaldk, additive, rollbacks in supabase/rollback): 0146 RLS fast path · 0147 per-account receipts (WhatsApp semantics) · 0148 patient directory paging RPCs · 0149 monthly close / reopen / audit log (cron: day 5, 03:00 Tripoli).
- Flutter (notifications): checks no longer disappear; ✓ / grey ✓✓ / blue ✓✓; v2 RPCs; delivery ack on inbox arrival, read on open (per account); "جديد" badge; realtime token renewal every 10 min; clinic-inbox:<uid> live refresh.

## Findings that avoided extra code
- Patients list: the app already does local keyset paging of 20 + AppSkeleton + server search_patients_v2 with 20-per-page and no full-record fetch until open. `list_patients_page` / `search_patients_page` (0148) are available but NOT wired, to avoid a parallel path.
- month_closed: apply_changes returns a per-op `rejected`; push.dart already quarantines such rows locally (never deletes).

## Round 2 (no verification beyond `flutter analyze` — 0 errors/warnings on changed files; tests NOT run)
- Added `MoneyCloseTransport` (get_money_year/months, reopen_money_month, finish_reopen_money_month, get_money_audit) + provider.
- New screen `MonthReopenScreen` (closed months from server index, reopen with mandatory reason, finish & auto re-close, audit log). Entry button in ProfitsSection, shown to owner only (server enforces owner or reopen_month+finance).
- Booking detail sheet shows «جديد» chip when the event was unread for this account.

## Not done
- Monthly/yearly profit tables are NOT rewired to get_money_months/get_money_year: they still use the existing snapshot sync (heavy, parity-checked); rewiring unverified was judged too risky. Needs a dedicated, tested round.
- Non-owner members with reopen_month+finance do not see the entry button (server would allow them).
- Notification -> jump to the booking in the booking list, and «جديد» on the booking card itself: not wired (shell tab state is private).
- Phase 06 and 01c deferred; nothing deleted.
- Full test suite not completed (m9_home, m15_xrays failed in a partial run, unverified whether pre-existing); no Windows manual test.

## Round 3 (flutter analyze only; tests NOT run)
- Opening an *appointment* alert now closes the inbox, switches to the bookings tab (`activeTabProvider='calendar'`), lands on the booking's day via `apptGoDayProvider`/`apptGoFocusProvider` and marks the card with a «جديد» chip (`newBookingBadgeProvider`, `NewBookingChip`); tapping the chip clears it. Read receipt is still sent by the existing markRead before navigation. Queue alerts keep the detail sheet.
- Reopen button also shown to a non-clinic-scoped member with staff perms `reopen_month` + `finance.view` (server remains the authority).

## Deferred: profit tables -> get_money_months / get_money_year (parity-test plan)
Not done on purpose (financial numbers). Proposed plan:
1. Feature flag off by default; flag on = closed months from `get_money_year`, only the current month live.
2. Parity test: for every closed month of the pilot tenant, compare server `fields` with the existing local `money_tables` result per clinic_key (exact in cents) and log diffs; zero diffs required.
3. Reopen-cycle test on a staging copy: reopen -> edit -> finish -> verify revision increments, audit rows, and earlier months unchanged (checksum).
4. Only then flip the flag, keeping the old path for one release as fallback.
