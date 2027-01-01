# booking-push-sender

Internal Supabase Edge Function that leases booking notification jobs from the
private outbox and sends a generic Android notification through Firebase
Cloud Messaging HTTP v1. The notification carries opaque `event_id` and
`delivery_id` values, booking kind, and a safe booking status so the phone can
show whether it is a new appointment or review and its current state. Patient
names, phone numbers, clinic IDs, and appointment details are intentionally
absent. The app uses the event ID to open its authenticated booking-alert inbox.

Two formats, chosen per phone from what it declared when it registered:

- `data_ack_v1`: a data-only message with `type, event_id, delivery_id,
  ack_secret, entity, booking_kind, kind` (`booking_added` or
  `booking_cancelled`) and nothing else. The phone calls
  `public.ack_booking_push(p_delivery_id, p_secret)` with the publishable key;
  that call, not Firebase's answer, records arrival and returns the details.
- anything else: the visible notification installed versions already handle.

Deploy after migration `20261231081000_booking_alert_receipts.sql`. Without it
the sender still works and sends the visible format.

The sender uses the booking outbox from migration
`0144_booking_alert_outbox.sql` and the delivery/preferences fields from
`0145_booking_alert_delivery_preferences.sql`. Apply both migrations before
enabling the schedule.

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

Schedule a request every 30 seconds. Vault is read inside the scheduled SQL,
so credentials are not stored in the `cron.job` command text:

```sql
select cron.schedule(
  'booking-push-sender',
  '30 seconds',
  $job$
    select net.http_post(
      url := (select decrypted_secret from vault.decrypted_secrets
              where name = 'booking_push_url') || '/functions/v1/booking-push-sender',
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'Authorization', 'Bearer ' || (select decrypted_secret from vault.decrypted_secrets
                                       where name = 'booking_push_service_role'),
        'apikey', (select decrypted_secret from vault.decrypted_secrets
                   where name = 'booking_push_apikey'),
        'x-booking-push-secret', (select decrypted_secret from vault.decrypted_secrets
                                  where name = 'booking_push_worker_secret')
      ),
      body := '{}'::jsonb,
      timeout_milliseconds := 55000
    );
  $job$
);
```

Use `cron.job` and `cron.job_run_details` to check the scheduled job. The
worker claims 50 rows at a time (up to five full batches per call), eight
account rows concurrently, and retries a transient Firebase error twice at once. The database lease recovers abandoned jobs; retry backoff and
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
