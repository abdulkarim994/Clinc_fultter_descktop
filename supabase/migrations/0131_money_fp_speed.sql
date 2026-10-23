-- ============================================================================
--  T3 / هجرة 0131 — تسريع البصمة (نفس الصيغة حرفياً) + get_money_snapshots تفلتر المخزَّن أولاً
--  • صيغة fp (md5/string_agg) لم تتغيّر؛ يتغيّر فقط كيف تُجمَع صفوف R و D.
--  • R: فرعان (date بفهرس idx_sync_rows_user_entity_datem الجديد غير الجزئي، وincomeDate بفهرس 0129)
--       بـ UNION. D: s.id = any(array(...)) ⇒ بحثٌ بالمفتاح الأساسي (user_id, entity, id).
--  • الخطة المتوقعة: Bitmap/Index Scan على *_dm_idx (user_id=, entity=, substr=) + Index Scan على
--    *_rim_idx + Index Scan على PK للديون؛ لا Seq Scan على sync_rows.
--  • المنح لم تتغيّر. التراجع: supabase/rollback/0131_money_fp_speed.sql
-- ============================================================================
begin;
set local lock_timeout = '10s';

-- فهرس غير جزئي (يشمل الشواهد _deleted) على بداية شهر date: ON ONLY + لكل قسم + attach (نمط 0125c).
create index if not exists idx_sync_rows_user_entity_datem
  on only public.sync_rows (user_id, entity, (substr(payload ->> 'date', 1, 7)), id);

do $do$
declare
  r record;
  nm text;
begin
  for r in select c.relname from pg_inherits i join pg_class c on c.oid = i.inhrelid
            where i.inhparent = 'public.sync_rows'::regclass order by 1 loop
    nm := r.relname || '_dm_idx';
    execute format('create index if not exists %I on public.%I using btree (user_id, entity, (substr(payload ->> ''date'', 1, 7)), id)', nm, r.relname);
    if not exists (select 1 from pg_inherits where inhrelid = to_regclass(format('public.%I', nm))) then
      execute format('alter index public.idx_sync_rows_user_entity_datem attach partition public.%I', nm);
    end if;
  end loop;
  if exists (select 1 from pg_index where not indisvalid and indexrelid::regclass::text = 'idx_sync_rows_user_entity_datem') then
    raise exception '0131: parent index still invalid';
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
    -- فرعان يخدم كلٌّ منهما فهرساً؛ UNION (لا ALL) يزيل التكرار فتبقى المجموعة هي نفسها حرفياً.
    (select s.id as rid, s.entity as rent, s.txid as rtx, s._deleted as rdel,
            (s.payload ->> 'debtId') as rdebt,
            true as by_date
       from public.sync_rows s
      where s.user_id = p_tenant
        and s.entity in ('records', 'prosthetics', 'expenses')
        and substr(s.payload ->> 'date', 1, 7) = p_month
        and (s.payload ->> 'date') >= p_month
        and (s.payload ->> 'date') <  p_month || 'z')
    union
    (select s.id, s.entity, s.txid, s._deleted,
            (s.payload ->> 'debtId'),
            (substr(s.payload ->> 'date', 1, 7) = p_month)
       from public.sync_rows s
      where s.user_id = p_tenant
        and s.entity = 'records'
        and substr(s.payload ->> 'incomeDate', 1, 7) = p_month)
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
       and s.id = any (array(select r.rdebt from r where r.rdebt is not null))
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
$fn$;

revoke all on function public.get_money_snapshots(text[]) from public, anon;
grant execute on function public.get_money_snapshots(text[]) to authenticated;

commit;
