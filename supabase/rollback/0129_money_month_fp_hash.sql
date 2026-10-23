-- Rollback لـ 0129 — يعيد تعريف money_month_fp كما في 0128 حرفياً ويحذف فهرس incomeDate.
-- اللقطات المخزَّنة ببصمة 0129 تصير غير مطابقة تلقائياً (تُعاد بنيتها).
begin;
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
    select count(*)::bigint as cnt,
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
  select md5(rs.cnt::text || ':' || rs.mtx::text || ':' || coalesce(ds.h, md5(''))),
         rs.live,
         greatest(rs.mtx, coalesce(ds.mtx, 0))::bigint
    from rs, ds;
end;
$fn$;

revoke all on function public.money_month_fp(uuid, text) from public, anon, authenticated;

drop index if exists public.idx_sync_rows_records_income_month;
commit;
