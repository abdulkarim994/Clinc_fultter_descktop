-- 0134b / scale phase 1
-- build_money_snapshots now targets calc_version 2 (fast core). Months whose
-- snapshot is still calc_version 1 are rebuilt once by the 15-minute cron job.
-- Runs as postgres with no statement timeout; never called by clients.

create or replace function public.build_money_snapshots(p_limit integer default 24)
returns integer
language plpgsql
security definer
set search_path = public, app_private, pg_temp
set work_mem = '16MB'
set statement_timeout = '0'
as $function$
declare
  r record;
  v_cfg jsonb;
  v_rates_on boolean;
  v_pct numeric;
  v_fp text;
  v_built integer := 0;
  v_cur text := to_char((now() at time zone 'utc'), 'YYYY-MM');
begin
  if p_limit is null or p_limit < 1 then p_limit := 24; end if;

  for r in
    select x.user_id, x.month
      from (
        select s.user_id, substr(s.payload->>'date',1,7) as month
          from public.sync_rows s
         where s.entity in ('records','prosthetics','expenses') and not s._deleted
           and substr(s.payload->>'date',1,7) ~ '^[0-9]{4}-[0-9]{2}$'
        union
        select s.user_id, substr(s.payload->>'incomeDate',1,7) as month
          from public.sync_rows s
         where s.entity='records' and not s._deleted
           and substr(s.payload->>'incomeDate',1,7) ~ '^[0-9]{4}-[0-9]{2}$'
      ) x
     where x.month < v_cur
       and exists(select 1 from auth.users u where u.id=x.user_id)
     order by x.month desc, x.user_id
  loop
    exit when v_built >= p_limit;
    begin
      select s.payload->'value' into v_cfg
        from public.sync_rows s
       where s.user_id=r.user_id and s.entity='settings' and s.id='app.config';

      v_rates_on := case
        when v_cfg is null then false
        when v_cfg ? 'ratesEnabled' then (v_cfg->'ratesEnabled')='true'::jsonb
        when (v_cfg->'doctorPct' is not null and v_cfg->'doctorPct'<>'null'::jsonb)
          or (jsonb_typeof(v_cfg->'clinicRates')='object'
              and jsonb_typeof(v_cfg->'clinicRates'->'clinics')='object'
              and v_cfg->'clinicRates'->'clinics'<>'{}'::jsonb) then true
        else false end;

      if not v_rates_on then v_pct := 0;
      else
        v_pct := case
          when (v_cfg->>'doctorPct') ~ '^[+-]?([0-9]+[.]?[0-9]*|[.][0-9]+)$'
            then least(greatest((v_cfg->>'doctorPct')::numeric,0),100)
          else 50 end;
      end if;

      select f.fp into v_fp from public.money_month_fp(r.user_id,r.month) f;

      if exists(
        select 1 from public.money_month_snapshots s
         where s.user_id=r.user_id and s.month=r.month and s.clinic_key='*'
           and s.fp=v_fp and s.calc_version=2
           and s.doctor_pct is not distinct from v_pct
      ) then continue; end if;

      perform set_config('request.jwt.claims',
        json_build_object('sub',r.user_id::text,'role','authenticated')::text,true);

      insert into public.money_month_snapshots as t
        (user_id,clinic_key,month,calc_version,fields,uses_fallback,
         doctor_pct,fp,built_at,built_by)
      select r.user_id,c.clinic_key,r.month,c.calc_version,c.fields,
             c.uses_fallback,c.doctor_pct,v_fp,now(),null
        from public.compute_money_month(r.month,v_pct) c
      on conflict(user_id,clinic_key,month) do update
        set calc_version=excluded.calc_version, fields=excluded.fields,
            uses_fallback=excluded.uses_fallback,
            doctor_pct=excluded.doctor_pct, fp=excluded.fp,
            built_at=now(), built_by=excluded.built_by;

      v_built := v_built+1;
    exception when others then
      raise warning 'build_money_snapshots(% %): %',r.user_id,r.month,sqlerrm;
    end;
  end loop;
  return v_built;
end
$function$;

revoke all on function public.build_money_snapshots(integer) from public, anon, authenticated;
