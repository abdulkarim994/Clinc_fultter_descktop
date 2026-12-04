-- 0134c / scale phase 1
-- compute_money_month reports uses_fallback from a cheap early-exit probe
-- instead of a constant, so a month with records lacking _rateSnapshot is
-- still flagged exactly like the legacy core did.

create or replace function app_private.money_month_uses_fb(
  p_tenant uuid, p_month text
) returns boolean
language sql
stable
set search_path = public, app_private, pg_temp
as $fn$
  with v as (select app_private.m_next_month(p_month) as nx)
  select
    exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='records' and not s._deleted
         and (s.payload->>'date') >= p_month collate "C"
         and (s.payload->>'date') <  v.nx collate "C"
         and not (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.m_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8))
    )
    or exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='prosthetics' and not s._deleted
         and (s.payload->>'date') >= p_month collate "C"
         and (s.payload->>'date') <  v.nx collate "C"
         and not (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.m_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8))
    )
    or exists (
      select 1 from public.sync_rows s, v
       where s.user_id=p_tenant and s.entity='records' and not s._deleted
         and (s.payload->>'incomeDate') >= p_month collate "C"
         and (s.payload->>'incomeDate') <  v.nx collate "C"
         and not ((s.payload->>'date') >= p_month collate "C"
                  and (s.payload->>'date') < v.nx collate "C")
         and app_private.m_truthy(s.payload->'isAnalysis')
         and not (jsonb_typeof(s.payload->'_rateSnapshot')='object'
                  and app_private.m_js(s.payload->'_rateSnapshot'->'doctorPct')
                      not in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8))
    );
$fn$;

create or replace function public.compute_money_month(
  p_month text, p_doctor_pct numeric
)
returns table(
  clinic_key text, month text, calc_version integer,
  fields jsonb, uses_fallback boolean, doctor_pct numeric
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

revoke all on function public.compute_money_month(text,numeric) from public, anon;
grant execute on function public.compute_money_month(text,numeric) to authenticated;
