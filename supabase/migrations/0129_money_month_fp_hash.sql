-- ============================================================================
--  S2 / هجرة 0129 — بصمة الشهر بالتجزئة الكاملة (تُصلح REVIEW_R إيجاد 2)
-- ============================================================================
--  0128 مطبَّقة؛ هذه هجرة جديدة. البصمة القديمة (count + max txid) قد تفوّت تعديلاً
--  يُثبَّت بـ txid أقل من أعلى txid حالي للشهر. الجديدة:
--    fp = md5(string_agg(entity:id:txid:_deleted, ',' order by entity, id))  [على R، تشمل الشواهد]
--         || ':' || md5(الديون كما في 0128)
--  (R خالية => md5('') بدل NULL؛ الترتيب بتجميع "C" ليطابق الخادم الوهمي.)
--  live_count و max_txid بلا تغيير. نفس التوقيع/DEFINER/search_path/المنح.
--  اللقطات المخزَّنة: بصمتها القديمة != الجديدة => لا تُخدَم تلقائياً (get_money_snapshots
--  تشترط s.fp = v_fp) وتُعاد بنيتها عند الرفع. لا حاجة لحذفها.
--  الفهرس: تعبير incomeDate لـ records (ON ONLY + لكل قسم + attach كما 0125c).
--  التراجع: supabase/rollback/0129_money_month_fp_hash.sql
-- ============================================================================
begin;
set local lock_timeout = '10s';

create index if not exists idx_sync_rows_records_income_month
  on only public.sync_rows (user_id, (substr(payload ->> 'incomeDate', 1, 7)))
  where entity = 'records';

do $do$
declare
  r record;
  nm text;
begin
  for r in select c.relname from pg_inherits i join pg_class c on c.oid = i.inhrelid
            where i.inhparent = 'public.sync_rows'::regclass order by 1 loop
    nm := r.relname || '_rim_idx';
    execute format('create index if not exists %I on public.%I using btree (user_id, (substr(payload ->> ''incomeDate'', 1, 7))) where entity = ''records''', nm, r.relname);
    if not exists (select 1 from pg_inherits where inhrelid = to_regclass(format('public.%I', nm))) then
      execute format('alter index public.idx_sync_rows_records_income_month attach partition public.%I', nm);
    end if;
  end loop;
  if exists (select 1 from pg_index where not indisvalid and indexrelid::regclass::text = 'idx_sync_rows_records_income_month') then
    raise exception '0129: parent index still invalid';
  end if;
end
$do$;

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

commit;
