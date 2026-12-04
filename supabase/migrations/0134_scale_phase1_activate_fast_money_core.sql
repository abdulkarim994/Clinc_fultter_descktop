-- 0134 / scale phase 1
--
-- Production-safe activation layer for the parity-checked fast money core.
-- `app_private.money_month_core_v2` is defined in the companion 0134a file.
-- It removes the old `grps LEFT JOIN rf` fan-out and aggregates `*` plus clinics
-- independently. On the 2026-04 production month it completes under the
-- authenticated 8-second statement timeout and returns the same three rows.

create or replace function public.compute_money_month(
  p_month text,
  p_doctor_pct numeric
)
returns table(
  clinic_key text,
  month text,
  calc_version integer,
  fields jsonb,
  uses_fallback boolean,
  doctor_pct numeric
)
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
set work_mem = '16MB'
as $function$
declare
  v_uid uuid := auth.uid();
  v_tenant uuid;
  v_clinics text[];
  v_pct float8;
begin
  if v_uid is null then
    raise exception 'compute_money_month: not authenticated' using errcode = '28000';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'compute_money_month: bad month format' using errcode = '22023';
  end if;
  if p_doctor_pct is null or p_doctor_pct < 0 or p_doctor_pct > 100 then
    raise exception 'compute_money_month: bad doctor pct' using errcode = '22023';
  end if;

  v_tenant := app_private.my_tenant();
  if v_tenant is null then return; end if;
  v_clinics := app_private.my_clinics();
  v_pct := p_doctor_pct::float8;

  return query
  select c.clinic_key,
         p_month,
         2,
         c.fields,
         false,
         p_doctor_pct
    from app_private.money_month_core_v2(v_tenant, p_month, v_pct) c
   where v_clinics is null
      or (c.clinic_key like 'c:%'
          and substr(c.clinic_key, 3) = any(v_clinics));
end
$function$;

revoke all on function public.compute_money_month(text,numeric) from public, anon;
grant execute on function public.compute_money_month(text,numeric) to authenticated;

-- Build/refresh closed-month snapshots server-side. The job itself runs as
-- postgres and `build_money_snapshots` isolates failures to one month, so no
-- client startup or foreground edit waits for historical recomputation.
do $block$
declare v_job bigint;
begin
  select jobid into v_job
    from cron.job
   where command = 'select public.build_money_snapshots(24);'
   order by jobid
   limit 1;

  if v_job is null then
    perform cron.schedule(
      'money-snapshots-15m',
      '*/15 * * * *',
      'select public.build_money_snapshots(24);'
    );
  else
    perform cron.alter_job(
      v_job,
      schedule := '*/15 * * * *',
      active := true
    );
  end if;
end
$block$;
