-- Minimal PostgreSQL 17 fixture for tool/check_finance_race.sh only.
-- Empty disposable Actions service. Never point this at Supabase.
-- Isolate the phase 3 migration from Supabase auth, billing and other schemas.
do $$ begin
  if current_database() <> 'finance_phase3_ci' or to_regclass('public.sync_rows') is not null then
    raise exception 'Expected empty finance_phase3_ci';
  end if;
end $$;
create schema app_private;
create schema auth;
create role anon;
create role authenticated;
create role service_role;
create function auth.uid() returns uuid language sql as $$ select '00000000-0000-4000-8000-000000000003'::uuid $$;
create function app_private.my_tenant() returns uuid language sql as $$ select auth.uid() $$;
create function app_private.my_clinics() returns text[] language sql as $$ select null::text[] $$;
create function app_private.require_finance() returns void language plpgsql as $$ begin return; end $$;
create function app_private.can_see_row(text,text,text,jsonb) returns boolean language sql as $$ select true $$;
create table public.sync_rows(
 user_id uuid default auth.uid(), entity text, id text, payload jsonb,
 clinic_id text, _origin text, _deleted boolean default false, txid bigint default 1,
 primary key(user_id,entity,id)
);
create view app_private.financial_sync_rows as select * from public.sync_rows where user_id=auth.uid();
create table app_private.money_month_close(
 tenant_id uuid, month text, clinic_key text, calc_version int, fields jsonb,
 doctor_pct numeric, uses_fallback bool, source_count int, source_max_txid bigint,
 closed_at timestamptz default now(), close_reason text, revision int,
 primary key (tenant_id,month,clinic_key)
);
create table app_private.money_month_close_history(like app_private.money_month_close, replaced_at timestamptz);
create table app_private.money_close_queue(
 tenant_id uuid, month text, reason text, enqueued_at timestamptz default now(),
 attempts int default 0, last_error text, primary key(tenant_id,month)
);
create table app_private.money_month_reopen (
 tenant_id uuid, month text, status text, reopen_id uuid, opened_by uuid,
 opened_at timestamptz, expires_at timestamptz, closed_at timestamptz, verification jsonb
);
create table app_private.money_month_audit(
 tenant_id uuid, month text, action text, actor uuid, reopen_id uuid, before jsonb, after jsonb, details jsonb
);
-- The existing SQL get_money_year wrapper refers to get_money_months,
-- installed immediately afterwards by the migration in a fresh session.
set check_function_bodies = off;
-- Dependency snapshots for the disposable database. The rollback-only
-- verification script takes the actual definitions on an installed schema.
CREATE OR REPLACE FUNCTION app_private.m_ws(s text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$ select regexp_replace(s, '^[\s\u00a0\ufeff]+|[\s\u00a0\ufeff]+$', '', 'g') $function$;
CREATE OR REPLACE FUNCTION app_private.m_truthy(j jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  select case when j is null then false
              else case jsonb_typeof(j)
                     when 'boolean' then (j = 'true'::jsonb)
                     when 'number'  then (j <> '0'::jsonb)
                     when 'string'  then ((j #>> '{}') <> '')
                     when 'null'    then false
                     else true
                   end
         end
$function$;
CREATE OR REPLACE FUNCTION app_private.m_next_month(m text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$ select case when substr(m, 6, 2) = '12'
                  then lpad((substr(m, 1, 4)::int + 1)::text, 4, '0') || '-01'
                  else substr(m, 1, 4) || '-' || lpad((substr(m, 6, 2)::int + 1)::text, 2, '0') end $function$;
CREATE OR REPLACE FUNCTION app_private.money_live_from(at_time timestamp with time zone)
 RETURNS text
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select to_char((at_time at time zone 'Africa/Tripoli') - interval '4 days 3 hours','YYYY-MM')
$function$;
CREATE OR REPLACE FUNCTION app_private.money_close_cutoff_month(p_now timestamp without time zone)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
  select to_char(date_trunc('month', p_now) -
    case when p_now < date_trunc('month', p_now) + interval '4 days 3 hours'
      then interval '1 month' else interval '0 months' end, 'YYYY-MM');
$function$;
CREATE OR REPLACE FUNCTION app_private.m_cash(j jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE PARALLEL SAFE
 SET search_path TO 'public', 'app_private', 'pg_temp'
AS $function$
  select case when j is null or jsonb_typeof(j) = 'null' then false
              else app_private.m_ws(j #>> '{}') in ('كاش', 'نقد', 'نقدي') end
$function$;
CREATE OR REPLACE FUNCTION app_private.money_has_activity(t uuid, m text)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET plan_cache_mode TO 'force_custom_plan'
AS $function$
declare
  hi text := app_private.m_next_month(m);
begin
 return exists (
   select 1 from public.sync_rows s where s.user_id=t and not s._deleted
   and s.entity in ('records','prosthetics','expenses')
   and (s.payload->>'date') >= m collate "C"
   and (s.payload->>'date') < hi collate "C"
 ) or exists (
   select 1 from public.sync_rows s where s.user_id=t and not s._deleted
   and s.entity='records' and (s.payload->>'incomeDate') >= m collate "C"
   and (s.payload->>'incomeDate') < hi collate "C"
 );
end
$function$;
CREATE OR REPLACE FUNCTION app_private.money_verified_month_activity(p_tenant uuid, p_month text)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select app_private.money_has_activity(p_tenant,p_month)
$function$;
CREATE OR REPLACE FUNCTION public.read_profit_month(p_month text)
 RETURNS TABLE(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text, closed_at timestamp with time zone, revision integer, pending_reclose boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare t uuid;
begin
  perform app_private.require_finance();
  t := app_private.my_tenant();
  if t is null or p_month is null or p_month !~ '^[1-9][0-9]{3}-(0[1-9]|1[0-2])$' then
    raise exception 'Invalid month or account' using errcode='22023';
  end if;
  if p_month < app_private.money_live_from(now())
     and not exists (select 1 from app_private.money_month_close c where c.tenant_id=t and c.month=p_month)
     and t=auth.uid() and app_private.my_clinics() is null then
    perform pg_advisory_xact_lock(hashtextextended('money-close:'||t::text||':'||p_month,0));
    if not exists (select 1 from app_private.money_month_close c where c.tenant_id=t and c.month=p_month)
       and not exists (select 1 from app_private.money_close_queue q where q.tenant_id=t and q.month=p_month)
       and not exists (select 1 from app_private.money_month_reopen r where r.tenant_id=t and r.month=p_month and r.status in ('open','closing','verification_failed'))
       and app_private.money_has_activity(t,p_month) then
      perform app_private.close_money_month(t,p_month,'backfill');
    end if;
  end if;
  return query select r.month,r.clinic_key,r.fields,r.doctor_pct,r.source,r.closed_at,r.revision,r.pending_reclose
    from public.get_money_months(array[p_month]) r;
end $function$;
CREATE OR REPLACE FUNCTION public.get_money_year(p_year text)
 RETURNS TABLE(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text, closed_at timestamp with time zone, revision integer, pending_reclose boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select * from public.get_money_months(
    array(select p_year||'-'||lpad(i::text,2,'0') from generate_series(1,12) i));
$function$;
CREATE OR REPLACE FUNCTION app_private.money_close_worker(p_budget_ms integer DEFAULT 60000)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare q record; done integer := 0; t0 timestamptz := clock_timestamp(); w record;
        v_cur text := to_char(now() at time zone 'Africa/Tripoli', 'YYYY-MM');
begin
  for w in select * from app_private.money_month_reopen where status='open' and expires_at<=now() for update skip locked loop
    update app_private.money_month_reopen set status='closing' where reopen_id=w.reopen_id;
    insert into app_private.money_month_audit(tenant_id,month,action,actor,reopen_id,details)
    values (w.tenant_id,w.month,'reopen_expired',w.opened_by,w.reopen_id,jsonb_build_object('expires_at',w.expires_at));
    insert into app_private.money_close_queue(tenant_id,month,reason) values (w.tenant_id,w.month,'reopen')
    on conflict (tenant_id,month) do update set reason='reopen', attempts=0, last_error=null;
  end loop;
  for q in select * from app_private.money_close_queue
            where month < v_cur and attempts < 5
              and (reason not in ('backfill','scheduled') or month < app_private.money_live_from(now()))
              and not exists (select 1 from app_private.money_month_reopen r
                               where r.tenant_id=money_close_queue.tenant_id and r.month=money_close_queue.month
                                 and r.status='open' and r.expires_at>now())
            order by enqueued_at for update skip locked loop
    exit when extract(epoch from clock_timestamp()-t0)*1000 > p_budget_ms;
    begin
      perform pg_advisory_xact_lock(hashtextextended('money-close:'||q.tenant_id::text||':'||q.month,0));
      if q.reason in ('scheduled','backfill') and exists (
        select 1 from app_private.money_month_close c where c.tenant_id=q.tenant_id and c.month=q.month
      ) then
        delete from app_private.money_close_queue where tenant_id=q.tenant_id and month=q.month;
        continue;
      end if;
      perform app_private.close_money_month(q.tenant_id, q.month,
        case when q.reason in ('scheduled','backfill','late_edit','manual','reopen') then q.reason else 'manual' end);
      delete from app_private.money_close_queue where tenant_id=q.tenant_id and month=q.month;
      done := done + 1;
    exception when others then
      update app_private.money_close_queue set attempts=attempts+1, last_error=left(sqlerrm,300)
       where tenant_id=q.tenant_id and month=q.month;
      if sqlerrm like 'verification_failed%' then
        update app_private.money_month_reopen set status='verification_failed' where tenant_id=q.tenant_id and month=q.month and status='closing';
        insert into app_private.money_month_audit(tenant_id,month,action,details)
        values (q.tenant_id,q.month,'verify_failed',jsonb_build_object('error',left(sqlerrm,300)));
      end if;
    end;
  end loop;
  return done;
end $function$;
CREATE OR REPLACE FUNCTION app_private.profit_dependency_changed()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  m text;
  t uuid := coalesce(new.user_id,old.user_id);
  e text := coalesce(new.entity,old.entity);
  k text := coalesce(new.id,old.id);
begin
  if e not in ('records','prosthetics','expenses','debts') then return null; end if;
  for m in
    select distinct d from (
      select unnest(array[substr(new.payload->>'date',1,7),substr(old.payload->>'date',1,7),
        substr(new.payload->>'incomeDate',1,7),substr(old.payload->>'incomeDate',1,7)]) d
      union all
      -- Reclassifying a debt changes all months containing its payments.
      select substr(r.payload->>'date',1,7)
      from public.sync_rows r
      where e='debts' and (tg_op<>'UPDATE' or old._deleted is distinct from new._deleted
             or (old.payload->>'type') is distinct from (new.payload->>'type'))
        and r.user_id=t and r.entity='records' and not r._deleted and r.payload->>'debtId'=k
    ) affected
    where d ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
      and d < to_char(now() at time zone 'Africa/Tripoli','YYYY-MM') order by d
  loop
    if not exists(select 1 from app_private.money_month_close c where c.tenant_id=t and c.month=m) then
      perform pg_advisory_xact_lock(hashtextextended('money-close:'||t::text||':'||m,0));
    end if;
    if exists(select 1 from app_private.money_month_close c where c.tenant_id=t and c.month=m) then
      insert into app_private.money_close_queue(tenant_id,month,reason) values(t,m,'late_edit')
      on conflict(tenant_id,month) do update set
        reason=case when money_close_queue.reason='reopen' then 'reopen' else 'late_edit' end,
        attempts=0,last_error=null;
    end if;
  end loop;
  return null;
end $function$;
CREATE OR REPLACE FUNCTION app_private.money_enqueue_previous_month()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare n integer;
begin
  with prev as (select to_char(date_trunc('month', now() at time zone 'Africa/Tripoli') - interval '1 month', 'YYYY-MM') m)
  insert into app_private.money_close_queue(tenant_id, month, reason)
  select u.id, prev.m, 'scheduled' from auth.users u, prev
   where not exists (select 1 from app_private.tenant_members tm where tm.user_id = u.id)
     and app_private.money_verified_month_activity(u.id, prev.m)
     and not exists (select 1 from app_private.money_month_close c where c.tenant_id=u.id and c.month=prev.m)
     and not exists (select 1 from app_private.money_month_reopen r where r.tenant_id=u.id and r.month=prev.m and r.status in ('open','closing','verification_failed'))
     and not exists (select 1 from public.sync_rows s where s.user_id=u.id and (s._origin='dSeed' or s.id like 't222-%')
                     and (substr(s.payload->>'date',1,7)=prev.m or substr(s.payload->>'incomeDate',1,7)=prev.m))
   on conflict (tenant_id, month) do nothing;
  get diagnostics n = row_count;
  return n;
end $function$;
CREATE OR REPLACE FUNCTION public.finish_reopen_money_month(p_reopen_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare r app_private.money_month_reopen; v_t uuid := app_private.my_tenant();
begin
  if v_t is null or not app_private.can_reopen_month() then
    raise exception 'forbidden: reopen_month permission required' using errcode='42501'; end if;
  select * into r from app_private.money_month_reopen where reopen_id=p_reopen_id and tenant_id=v_t and status in ('open','verification_failed') for update;
  if not found then return jsonb_build_object('error','not_open'); end if;
  update app_private.money_month_reopen set status='closing' where reopen_id=p_reopen_id;
  insert into app_private.money_month_audit(tenant_id,month,action,actor,reopen_id) values (v_t,r.month,'finish_reopen',auth.uid(),r.reopen_id);
  insert into app_private.money_close_queue(tenant_id,month,reason) values (v_t,r.month,'reopen')
  on conflict (tenant_id,month) do update set reason='reopen', attempts=0, last_error=null;
  return jsonb_build_object('ok',true,'note','recloses within ~2 minutes after verification');
end $function$;
