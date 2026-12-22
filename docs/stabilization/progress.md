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

## Round 4
### Clinic-account permissions save error («خطأ في الخادم — حاول مجدداً»)
- Root cause (from Edge Function logs, 2026-12-22 20:54:08Z): `clinic-accounts` / `update_permissions` -> `PostgresError: new row for relation "tenant_members" violates check constraint "tenant_members_permissions_shape"`. The function wrote `${JSON.stringify(p)}::jsonb`; postgres.js types the parameter as jsonb and JSON-encodes the string again, so the column received a jsonb *string* (`jsonb_typeof = 'string'`, reproduced read-only) and the CHECK (must be an object) rejected it -> unhandled -> generic `server_error`.
- Fix: `${JSON.stringify(p)}::text::jsonb` (parameter typed text). One-line change in `supabase/functions/clinic-accounts/index.ts` + test expectation. No migration, no data change, epoch bump trigger untouched (per-account delivery/read state untouched).
- Deployed to Dentaldk as function version 10 (previous v9). Not exercised end-to-end (needs the owner's JWT and would change a real account's permissions).

### Profit tables <- get_money_year / get_money_months
- New `money_server_close.dart`: closed, non-pending months from `get_money_year(year)` are parsed by the existing strict `parseMoneySnapshotRows` (calc v3) and shown through the existing snapshot renderers. Monthly: used only for a closed month whose server doctor_pct equals the local one. Yearly: used only when all 12 months are closed on the server (frozen deleted-clinic rows added exactly like buildHybridYearView). Anything else (live/pending reopen/parse failure/pct mismatch/offline/error) -> old local path unchanged. Kill switch: `app.config.moneyServerClose=false`.
- Nothing stored or recomputed on the device; no financial value is modified.
- Parity: (a) live data, read-only SQL: 32/32 `app_private.money_month_close` rows (4 months, 2026-08..2026-11) have `fields` identical to legacy `public.money_month_snapshots` rows, same doctor_pct and calc_version, 0 diffs; (b) `test/money_server_close_parity_test.dart` (5 tests: cent-exact parse, 1-cent drift detected, live/pending/incomplete never served, year = exact sum of months, kill switch).
- Not verified: UI on a device; yearly path when current year still has live months (falls back by design).

## Round 5 — WhatsApp-style receipts (delivery ✓✓ grey, read ✓✓ blue, hours) + «اسم المريض / نوع العلاج»
- Root cause of «لا يمكن معرفة إذا تم الاستلام»: delivery was acknowledged only when the recipient manually opened the alerts screen. Live evidence (read-only, Dentaldk): `booking_event_recipients` 94 rows → 37 delivered (3 via push, 2 via inbox, 32 via read, **0 via realtime**); push outbox 67 failed / 41 sent (22 with receipt).
- Fix (client): `ClinicDeliveryAcker` (watched by mobile + desktop shells for active clinic accounts) syncs on start, on each `clinic-inbox` broadcast, on app resume and every 60 s, and calls `ack_booking_events_delivered` for events not yet delivered to THIS account. Per-account state; reading untouched.
- Fix (server, migration 0150, additive, applied to Dentaldk, rollback in `supabase/rollback/0150_*.sql`): `mark_booking_push_received` now also stamps `delivered_at` (via `push`) for the caller's own recipient row only when null, and no longer reports `received:false` when the outbox row is not yet `sent`. No data rewritten; counts before/after identical (94/37/34).
- Owner main-center: badge is tappable → dialog with delivery hour, read hour and per-account breakdown; the non-compact badge also prints «تم التسليم HH:mm · تمت القراءة HH:mm». ✓ grey = not delivered, ✓✓ grey = delivered to ≥1 account (sticky), ✓✓ blue = read.
- Clinic-account inbox: the «قادم/مكتمل» text is replaced by «اسم المريض / نوع العلاج» from the booking payload already returned by `get_clinic_booking_inbox_v2`; falls back to name only, service only, then the old status.
- Tests: `test/booking_delivery_receipts_test.dart` (6). Known pre-existing failures (stale expectations from the earlier v2 switch, not touched): 3 in `p10e_booking_alert_contract_test.dart` (`p_after`→`p_before_seq`, `p_revision`, owner v2 RPC names).
- Not verified: on-device behavior, FCM background delivery, end-to-end realtime ack with a real clinic account.

## Round 6 — الأرباح السنوية/الشهرية (حساب قديم ضخم) + أول دخول بطيء
### المشكلة 2 — السبب الجذري (مُثبت)
- `client_errors`: `serverClosedYearProvider: canceling statement due to statement timeout` (3 مرات 2026-12-22 23:09–23:11).
- الحساب: 115,115 صف، 15 شهراً ماضياً (2025-06 → 2026-08) غير مقفلة (فقط 2026-10/11 مقفلان) لأن الإقفال التلقائي يوم 5 يستثني الأشهر التي فيها `_origin='dSeed'` (كلها seed ≈ 6.3k سجل/شهر). فكان `get_money_year` ⇒ `get_money_months` يحسب كل شهر غير مقفل **حيّاً**: شهر واحد ≈ 3.2 ث (EXPLAIN ANALYZE: 6485 صفاً، 3187ms) × 12 ≫ `statement_timeout=8s` لدور authenticated ⇒ فشل ⇒ الواجهة سقطت للمسار المحلي ⇒ جلب 12 شهراً من 6.5k سجل ⇒ «جارٍ جلب الأشهر 0 من 12» وأصفار.
### الحل
- Migration `0151` (+`0151b` علامة empty) إضافية: `get_money_months` لا يحسب أشهراً ماضية غير مقفلة (يعيد `unclosed`/`empty`)، الشهر الحاليّ فقط حيّ؛ `request_money_close(p_months)` يضع الأشهر الماضية ذات البيانات في `money_close_queue` (reason `backfill`) — العامل الموجود (كل دقيقتين) يقفلها بتحقق مستقل `compute_money_month` + Audit `verify_ok/close`. Rollback: `supabase/rollback/0151_*.sql`.
- Backfill (`supabase/backfill/0151_backfill_closed_months_dam3t7zn995.sql`): أُدخلت 15 شهراً في الطابور (idempotent، `on conflict do nothing`، لا تمسّ مقفلاً، لا الشهر الحالي).
- Flutter: الأرباح السنوية/الشهرية تقرأ من الفهرس أولاً قبل أي مزوّد محلي (لا جلب ولا تسجيل مدى)، لوحة «جارٍ إقفال … مرة واحدة» أثناء الإقفال مع استطلاع كل 20ث (حد أقصى 15 مرة ثم المسار القديم)، الشهر الفارغ = صفر مؤكَّد، الشهر الحاليّ حيّ من الخادم. مفتاح الإطفاء `moneyServerClose=false` ما زال يعمل.
### المشكلة 1 — أول دخول
- قياسات الخادم: `account_config_probe`/صفوف settings/`max(txid)`/مرحلة 10 كلها < 1 ث؛ المتبقي عنق الزجاجة هو قراءة الصفوف الباردة (≈0.5ms/صف) وأنّ المسار المحلي للأرباح كان يجلب 12 شهراً ⇒ (أُزيل بالحل أعلاه). لم أستطع إعادة إنتاج مهلة 90ث لشاشة التحقق من جهاز.
- تخفيف: البوابة تعيد الفحص تلقائياً مرتين عند انتهاء مهلة 90ث قبل إظهار «إعادة المحاولة/إصلاح» (المزامنة تتابع في الخلفية ومحايدة للتكرار).
- لم يُتحقق: على جهاز حقيقي، ولا قياس زمن أول دخول بعد الإصلاح.
