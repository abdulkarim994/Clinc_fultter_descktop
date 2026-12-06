-- Restore exact deployed definitions/ACLs captured 2026-12-06.
-- Remove derived v3 only; never alter source transactions or relabel old rows.
begin;
set local lock_timeout = '10s';
delete from public.money_month_snapshots where calc_version=3;
CREATE OR REPLACE FUNCTION app_private.m_pct(p jsonb, fb double precision)
 RETURNS double precision
 LANGUAGE plpgsql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare s jsonb := p -> '_rateSnapshot'; v float8;
begin
  if jsonb_typeof(s) = 'object' then
    v := app_private.m_js(s -> 'doctorPct');
    if v <> 'NaN'::float8 and v <> 'Infinity'::float8 and v <> '-Infinity'::float8 then
      return least(greatest(v, 0), 100);
    end if;
  end if;
  if fb is null or fb = 'NaN'::float8 or abs(fb) = 'Infinity'::float8 then return 50; end if;
  return least(greatest(fb, 0), 100);
end
$function$;
revoke all on function app_private.m_pct(jsonb,double precision) from public, anon, authenticated;
CREATE OR REPLACE FUNCTION public.build_money_snapshots(p_limit integer DEFAULT 24)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
 SET work_mem TO '16MB'
 SET statement_timeout TO '0'
AS $function$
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
revoke all on function build_money_snapshots(integer) from public, anon, authenticated;
CREATE OR REPLACE FUNCTION public.compute_money_month(p_month text, p_doctor_pct numeric)
 RETURNS TABLE(clinic_key text, month text, calc_version integer, fields jsonb, uses_fallback boolean, doctor_pct numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
 SET work_mem TO '16MB'
AS $function$
declare
  v_uid uuid := auth.uid();
  v_tenant uuid;
  v_clinics text[];
  v_pct float8;
  v_fb boolean;
begin
  if v_uid is null then
    raise exception 'compute_money_month: not authenticated' using errcode='28000';
  end if;
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' then
    raise exception 'compute_money_month: bad month format' using errcode='22023';
  end if;
  if p_doctor_pct is null or p_doctor_pct < 0 or p_doctor_pct > 100 then
    raise exception 'compute_money_month: bad doctor pct' using errcode='22023';
  end if;

  v_tenant := app_private.my_tenant();
  if v_tenant is null then return; end if;
  v_clinics := app_private.my_clinics();
  v_pct := p_doctor_pct::float8;
  v_fb := app_private.money_month_uses_fb(v_tenant, p_month);

  return query
  select c.clinic_key, p_month, 2, c.fields, v_fb, p_doctor_pct
    from app_private.money_month_core_v2(v_tenant, p_month, v_pct) c
   where v_clinics is null
      or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_clinics));
end
$function$;
revoke all on function compute_money_month(text,numeric) from public, anon, authenticated;
grant execute on function compute_money_month(text,numeric) to authenticated;
CREATE OR REPLACE FUNCTION public.get_money_snapshots(p_months text[])
 RETURNS TABLE(clinic_key text, month text, calc_version integer, fields jsonb, uses_fallback boolean, doctor_pct numeric)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
declare
  v_uid     uuid := auth.uid();
  v_tenant  uuid;
  v_clinics text[];
  m         text;
  v_fp      text;
begin
  if v_uid is null then
    raise exception 'get_money_snapshots: not authenticated' using errcode = '28000';
  end if;
  if p_months is null or coalesce(array_length(p_months, 1), 0) = 0 then
    return;
  end if;
  if array_length(p_months, 1) > 36 then
    raise exception 'get_money_snapshots: too many months' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(p_months) u(x) where u.x is null or u.x !~ '^[0-9]{4}-[0-9]{2}$') then
    raise exception 'get_money_snapshots: bad month format' using errcode = '22023';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return;                                    -- مسحوب/بلا جلسة
  end if;
  v_clinics := app_private.my_clinics();       -- NULL = كل شيء؛ مصفوفة = عيادات العضو
  -- 0131: الصفوف المخزَّنة أولاً (رخيصة)؛ البصمة تُحسب فقط للأشهر التي لها صفٌّ مخزَّن.
  for m in select distinct s0.month
             from public.money_month_snapshots s0
            where s0.user_id = v_tenant
              and s0.month = any (p_months)
              and (v_clinics is null
                   or (s0.clinic_key like 'c:%'
                       and substr(s0.clinic_key, 3) = any (v_clinics)))
            order by 1 loop
    select f.fp into v_fp from public.money_month_fp(v_tenant, m) f;
    return query
      select s.clinic_key, s.month, s.calc_version, s.fields, s.uses_fallback, s.doctor_pct
        from public.money_month_snapshots s
       where s.user_id = v_tenant
         and s.month = m
         and s.fp = v_fp                       -- القديمة لا تُعاد أبداً
         and (v_clinics is null
              or (s.clinic_key like 'c:%'
                  and substr(s.clinic_key, 3) = any (v_clinics)));
  end loop;
end;
$function$;
revoke all on function get_money_snapshots(text[]) from public, anon, authenticated;
grant execute on function get_money_snapshots(text[]) to authenticated;
drop function if exists app_private.m_rate_js(jsonb);
grant execute on function public.upsert_money_snapshots(text,text,jsonb) to authenticated;
revoke all on table public.money_month_snapshots from public, anon, authenticated;
commit;
