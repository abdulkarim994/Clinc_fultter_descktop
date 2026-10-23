-- Rollback 0131: يعيد تعريفات 0129 (money_month_fp) و0128 (get_money_snapshots) حرفياً ويُسقط الفهرس الجديد.
begin;
set local lock_timeout = '10s';
create or replace function public.money_month_fp(p_tenant uuid, p_month text)
returns table (fp text, live_count integer, max_txid bigint)
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
begin
  return query
  with r as (
    select s.id as rid, s.entity as rent, s.txid as rtx, s._deleted as rdel,
           (s.payload ->> 'debtId') as rdebt,
           (substr(s.payload ->> 'date', 1, 7) = p_month) as by_date
      from public.sync_rows s
     where s.user_id = p_tenant
       and s.entity in ('records', 'prosthetics', 'expenses')
       and (
            (substr(s.payload ->> 'date', 1, 7) = p_month
             and (s.payload ->> 'date') >= p_month
             and (s.payload ->> 'date') <  p_month || 'z')
         or (s.entity = 'records'
             and substr(s.payload ->> 'incomeDate', 1, 7) = p_month)
       )
  ),
  rs as (
    select coalesce(md5(string_agg(r.rent || ':' || r.rid || ':' || r.rtx::text || ':' || r.rdel::text,
                                   ',' order by r.rent collate "C", r.rid collate "C")),
                    md5('')) as h,
           coalesce(max(r.rtx), 0) as mtx,
           count(*) filter (where r.by_date and not r.rdel)::integer as live
      from r
  ),
  d as (
    select s.id as did, s.txid as dtx, s._deleted as ddel,
           coalesce(s.payload ->> 'type', '') as dtype
      from public.sync_rows s
     where s.user_id = p_tenant
       and s.entity = 'debts'
       and s.id in (select r.rdebt from r where r.rdebt is not null)
  ),
  ds as (
    select md5(string_agg(d.did || ':' || d.dtype || ':' || d.ddel::text, ','
                          order by d.did)) as h,
           max(d.dtx) as mtx
      from d
  )
  select rs.h || ':' || coalesce(ds.h, md5('')),
         rs.live,
         greatest(rs.mtx, coalesce(ds.mtx, 0))::bigint
    from rs, ds;
end;
$fn$;

revoke all on function public.money_month_fp(uuid, text) from public, anon, authenticated;

create or replace function public.get_money_snapshots(p_months text[])
returns table (clinic_key text, month text, calc_version integer,
               fields jsonb, uses_fallback boolean, doctor_pct numeric)
language plpgsql
stable
security definer
set search_path = public, app_private, pg_temp
as $fn$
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
  for m in select distinct u.x from unnest(p_months) u(x) order by 1 loop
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
$fn$;

revoke all on function public.get_money_snapshots(text[]) from public, anon;
grant execute on function public.get_money_snapshots(text[]) to authenticated;

drop index if exists public.idx_sync_rows_user_entity_datem;
commit;
