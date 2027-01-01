# booking-push-sender

This Supabase Edge Function leases jobs from the private booking outbox
and sends them via FCM HTTP v1. Apply the booking migrations through
`20270101172600_booking_sender_wake.sql` before deploying it.

* An Android client registered through `register_booking_device_v10` receives
  a high-priority data message. The sender seals the patient's display name,
  service, appointment time, cancellation flag and end-of-day expiry with
  AES-256-GCM for that installation. The event and delivery IDs authenticate
  the message. The installation key stays in OS secure storage and the
  restricted database, and is available to the trusted sender only through
  the service-role claim. Never log a job, device token, key or message body.
* The claim checks the active session, clinic scope, current day and status.
  The device verifies the account and ciphertext before posting a private
  notification. A version 9 device fetches details with an authenticated RPC.
  Earlier clients retain the generic notification until they upgrade.
* Only a confirmed tray post or an authenticated read advances the owner's
  double checks. Opening the current day's schedule queues reads for displayed
  events. A later cancellation has a separate identity and receipt.

## Required configuration

1. The selected Firebase project is `dental-app-53d29`. Production
   `com.dental.clinic` and debug `com.dental.clinic.debug` registrations are
   included in `android/app/google-services.json`. Confirm that Firebase Cloud
   Messaging API is enabled for this project before testing delivery.
2. Create a Firebase service account for sending. Grant it only the
   `cloudmessaging.messages.create` permission (for example with a custom IAM
   role). The predefined `Firebase Cloud Messaging API Admin` role also grants
   this permission but includes additional permissions.
3. Add these Edge Function secrets in Supabase Dashboard → Edge Functions →
   Secrets. Keep the service-account key out of the repository and client app:

   - `FCM_SERVICE_ACCOUNT_JSON`: the complete Firebase service-account JSON
     object as a string.
   - `BOOKING_PUSH_WORKER_SECRET`: a random secret with at least 32 characters.

   `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` are injected by Supabase.
   The sender uses the service-role key only server-side to call the two
   service-only outbox RPCs.

## Deploy

From the repository root, after migration 0144 is applied and secrets are set:

```sh
supabase functions deploy booking-push-sender --project-ref <PROJECT_REF>
```

Keep gateway JWT verification enabled; do not pass `--no-verify-jwt`. The
scheduled caller uses the project service-role JWT for gateway verification
and a separate `x-booking-push-secret` header checked by the function itself.

## Schedule with Supabase Cron

Enable `pg_cron`, `pg_net`, and Vault for the project. Store the project URL,
the service-role JWT, the public anon/publishable key, and the same worker
secret in Vault (replace placeholders in the Dashboard SQL editor):

```sql
select vault.create_secret('<SUPABASE_URL>', 'booking_push_url');
select vault.create_secret('<SERVICE_ROLE_JWT>', 'booking_push_service_role');
select vault.create_secret('<ANON_OR_PUBLISHABLE_KEY>', 'booking_push_apikey');
select vault.create_secret('<SAME_RANDOM_WORKER_SECRET>', 'booking_push_worker_secret');
```

Inserting an outbox row wakes the sender after commit. Migration
`20270101172600` also changes the existing recovery job to check for work
every 30 seconds. For a new project without that job, run

```sql
select cron.schedule(
  'booking-push-sender',
  '30 seconds',
  'select app_private.wake_booking_sender_v10();'
);
```

Use `cron.job` and `cron.job_run_details` to check the scheduled job. The
worker processes at most 50 leased rows per call and at most four account rows
concurrently. The database lease recovers abandoned jobs; retry backoff and
an eight-attempt ceiling are enforced by migration 0144.

## Local checks

```sh
npx --yes deno test --allow-env --allow-net supabase/functions/booking-push-sender/index.test.ts
npx --yes deno check supabase/functions/booking-push-sender/index.ts
```

The authenticated empty-queue smoke test runs the full request handler with
mock OAuth and Supabase responses. It verifies configuration, authentication,
OAuth, and outbox-claim behavior while returning zero jobs; it asserts that no
FCM send or outbox-completion request occurs. Do not call the live sender as a
smoke test unless the outbox is confirmed empty, since every claimed row can
send a real notification.

For Firebase wire format, credentials, OAuth scope, and IAM permission, see
[FCM HTTP v1 authorization and sending](https://firebase.google.com/docs/cloud-messaging/send/v1-api)
and [Firebase Cloud Messaging IAM roles](https://cloud.google.com/iam/docs/roles-permissions/firebasecloudmessaging).

## Device acceptance

On a physical Android device, sign in with a renewed active clinic account,
allow notifications, and create an appointment from the center owner's account.
Repeat with a queue booking while the clinic app is foregrounded, backgrounded,
and terminated. Opening the notification must fetch the authorized current
booking and record a receipt for that event revision. The owner should see blue
double checks and the reader label; unread events offer a resend after the
60-second cooldown. Verify logout, revoked membership, changed clinic assignment,
and denied notification permission without exposing another account's data.

FCM acceptance is transport status only. Only the authenticated read RPC turns
the owner's indicator blue. Automated tests do not substitute for this device
acceptance or staging execution of the SQL migrations.
