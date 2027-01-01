-- Dispatch after commit. Group rows of one transaction into a single wake,
-- and only run the recovery worker when a lease or retry is actually due.
create or replace function app_private.wake_booking_sender_v10()
returns void language plpgsql security definer set search_path='' as $$
begin
  if not exists(select 1 from app_private.booking_delivery_outbox
    where (state in ('pending','retry') and available_at<=now()) or
          (state='leased' and lease_until<=now())) then return; end if;
  perform net.http_post(
    url := (select decrypted_secret from vault.decrypted_secrets where name='booking_push_url') || '/functions/v1/booking-push-sender',
    headers := jsonb_build_object(
      'Content-Type','application/json',
      'Authorization','Bearer '||(select decrypted_secret from vault.decrypted_secrets where name='booking_push_service_role'),
      'apikey',(select decrypted_secret from vault.decrypted_secrets where name='booking_push_apikey'),
      'x-booking-push-secret',(select decrypted_secret from vault.decrypted_secrets where name='booking_push_worker_secret')),
    body := '{}'::jsonb, timeout_milliseconds := 20000);

end $$;
revoke all on function app_private.wake_booking_sender_v10() from public,anon,authenticated;

create or replace function app_private.kick_booking_push_sender()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if current_setting('app.booking_dispatch_queued',true) is distinct from '1' then
    perform app_private.wake_booking_sender_v10();
    perform set_config('app.booking_dispatch_queued','1',true);
  end if;
  return null;
exception when others then return null;
end $$;

do $$
declare task bigint;
begin
  if to_regclass('cron.job') is not null then
    select jobid into task from cron.job where jobname='booking-push-sender';
    if task is not null then
      perform cron.alter_job(task,command:='select app_private.wake_booking_sender_v10();');
    end if;
  end if;
end $$;
