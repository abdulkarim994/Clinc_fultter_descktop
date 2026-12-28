-- v3 keeps one verified revision for the whole center. Individual clinics
-- take a provisional snapshot at 03:00 local time. The final close (and
-- its write lock) waits for all clocks, including unassigned transactions.
create table if not exists app_private.clinic_close_zones (
 tenant_id uuid not null, clinic_key text not null, zone text not null,
 updated_at timestamptz not null default now(), primary key(tenant_id,clinic_key)
);
create table if not exists app_private.clinic_close_checkpoint (
 tenant_id uuid not null, month text not null, clinic_key text not null,
 zone text not null, fields jsonb not null, captured_at timestamptz not null default now(),
 primary key(tenant_id,month,clinic_key)
);
alter table app_private.clinic_close_zones enable row level security;
alter table app_private.clinic_close_checkpoint enable row level security;
revoke all on app_private.clinic_close_zones, app_private.clinic_close_checkpoint from public,anon,authenticated;

create or replace function public.clinic_close_settings(
 p_clinic_key text default null, p_zone text default null, p_expected_owner uuid default null)
 returns jsonb language plpgsql security definer set search_path='' as $fn$
declare t uuid := app_private.my_tenant(); options text[];
begin
 perform app_private.require_finance();
 if t is null or t is distinct from auth.uid() or app_private.my_clinics() is not null then
   raise exception 'Owner required' using errcode='42501';
 end if;
 select array_agg(name order by name) into options from pg_catalog.pg_timezone_names
 where name ~ '^(Africa|America|Antarctica|Arctic|Asia|Atlantic|Australia|Europe|Indian|Pacific|Etc)/' or name='UTC';
 if p_clinic_key is not null then
   if p_expected_owner is distinct from t then raise exception 'Session changed' using errcode='42501'; end if;
   if (p_clinic_key <> '*' and (left(p_clinic_key,2)<>'c:' or btrim(substr(p_clinic_key,3))=''))
      or length(p_clinic_key)>400 or (p_zone is not null and not (p_zone=any(options))) then
     raise exception 'Invalid clinic or time zone' using errcode='22023';
   end if;
   if p_zone is null then
     delete from app_private.clinic_close_zones where tenant_id=t and clinic_key=p_clinic_key;
   else
     insert into app_private.clinic_close_zones(tenant_id,clinic_key,zone)
     values(t,p_clinic_key,p_zone) on conflict (tenant_id,clinic_key)
     do update set zone=excluded.zone,updated_at=now();
   end if;
 end if;
 return jsonb_build_object('owner',t,'options',options,'zones',coalesce((
   select jsonb_object_agg(clinic_key,zone) from app_private.clinic_close_zones where tenant_id=t),'{}'::jsonb));
end $fn$;
revoke all on function public.clinic_close_settings(text,text,uuid) from public,anon;
grant execute on function public.clinic_close_settings(text,text,uuid) to authenticated;

create or replace function app_private.money_center_live_from(t uuid, at_time timestamptz)
returns text language sql stable security definer set search_path='' as $fn$
 select min(app_private.money_close_cutoff_month(at_time at time zone z)) from (
   select coalesce((select zone from app_private.clinic_close_zones where tenant_id=t and clinic_key='*'),'Africa/Tripoli') z
   union all select zone from app_private.clinic_close_zones where tenant_id=t and clinic_key<>'*'
 ) zones
$fn$;
revoke all on function app_private.money_center_live_from(uuid,timestamptz) from public,anon,authenticated;

-- Called only by the scheduler. Capture at most once per clinic and month.
-- Keep this dated evidence separate from the live ledger. Later edits and
-- reopened months always use the verified revision of money_month_close.
create or replace function app_private.money_capture_clinics(t uuid,m text,at_time timestamptz)
returns void language plpgsql security definer set search_path='' as $fn$
declare def_zone text; due text[];
begin
 if not exists(select 1 from app_private.clinic_close_zones where tenant_id=t and clinic_key<>'*') then return; end if;
 def_zone := coalesce((select zone from app_private.clinic_close_zones where tenant_id=t and clinic_key='*'),'Africa/Tripoli');
 select array_agg(k) into due from (
   select distinct 'c:'||(s.payload->>'clinic') as k from public.sync_rows s
    where s.user_id=t and s.entity in ('records','prosthetics') and not s._deleted
    and s.payload->>'clinic'<>'' and (substr(s.payload->>'date',1,7)=m or substr(s.payload->>'incomeDate',1,7)=m)
 ) a left join app_private.clinic_close_zones z on z.tenant_id=t and z.clinic_key=a.k
 where m < app_private.money_close_cutoff_month(at_time at time zone coalesce(z.zone,def_zone))
 and not exists(select 1 from app_private.clinic_close_checkpoint b where b.tenant_id=t and b.month=m and b.clinic_key=a.k);
 if due is null then return; end if;
 perform pg_advisory_xact_lock(hashtextextended('money-close:'||t::text||':'||m,0));
 if exists(select 1 from app_private.money_month_close where tenant_id=t and month=m) then return; end if;
 if not exists(select 1 from unnest(due) d where not exists (
   select 1 from app_private.clinic_close_checkpoint b where b.tenant_id=t and b.month=m and b.clinic_key=d)) then return; end if;
 insert into app_private.clinic_close_checkpoint(tenant_id,month,clinic_key,zone,fields,captured_at)
 select t,m,k,coalesce(z.zone,def_zone),coalesce(c.fields,'{}'::jsonb),at_time
 from unnest(due) k left join app_private.money_month_decimal(t,m,app_private.money_doctor_pct(t)) c on c.clinic_key=k
 left join app_private.clinic_close_zones z on z.tenant_id=t and z.clinic_key=k
 on conflict do nothing;
end $fn$;
revoke all on function app_private.money_capture_clinics(uuid,text,timestamptz) from public,anon,authenticated;

create or replace function app_private.money_enqueue_previous_month()
returns integer language plpgsql security definer set search_path='' as $fn$
declare t uuid; n int:=0;
 m text:=to_char(date_trunc('month',now() at time zone 'UTC') - interval '1 month','YYYY-MM');
begin
 for t in select u.id from auth.users u
   where not exists (select 1 from app_private.tenant_members tm where tm.user_id=u.id)
     and not exists(select 1 from app_private.money_month_close c where c.tenant_id=u.id and c.month=m)
     and not exists(select 1 from app_private.money_close_queue q where q.tenant_id=u.id and q.month=m)
     and not exists(select 1 from app_private.money_month_reopen r where r.tenant_id=u.id and r.month=m and r.status in ('open','closing','verification_failed'))
     and (exists(select 1 from app_private.clinic_close_zones where tenant_id=u.id)
          or (m < app_private.money_live_from(now()) and
              (to_char(now() at time zone 'UTC','DD HH24:MI') between '05 01:00' and '05 01:14'
               or extract(day from now() at time zone 'UTC')>=6)))
     and app_private.money_verified_month_activity(u.id,m)
     and not exists (select 1 from public.sync_rows s where s.user_id=u.id and (s._origin='dSeed' or s.id like 't222-%')
                     and (substr(s.payload->>'date',1,7)=m or substr(s.payload->>'incomeDate',1,7)=m))
   order by u.id
 loop
   perform app_private.money_capture_clinics(t,m,now());
   if m < app_private.money_center_live_from(t,now()) then
     insert into app_private.money_close_queue(tenant_id,month,reason)
      values(t,m,'scheduled') on conflict do nothing;
     if found then n:=n+1; end if;
   end if;
 end loop;
 return n;
end $fn$;
revoke all on function app_private.money_enqueue_previous_month() from public,anon,authenticated;

CREATE OR REPLACE FUNCTION public.get_money_months(p_months text[])
 RETURNS TABLE(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text, closed_at timestamp with time zone, revision integer, pending_reclose boolean)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_tenant uuid; v_cl text[]; m text; v_pct numeric;
        v_close_before text := app_private.money_center_live_from(app_private.my_tenant(), now());
begin
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then return; end if;
  if coalesce(array_length(p_months,1),0) = 0 or array_length(p_months,1) > 24 then
    raise exception 'get_money_months: 1..24 months' using errcode='22023'; end if;
  v_cl := app_private.my_clinics();
  for m in select distinct x from unnest(p_months) x where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' order by 1 loop
    if exists (select 1 from app_private.money_month_close c where c.tenant_id=v_tenant and c.month=m) then
      return query
      select c.month, c.clinic_key, c.fields, c.doctor_pct, 'closed'::text, c.closed_at, c.revision,
             exists (select 1 from app_private.money_close_queue q where q.tenant_id=v_tenant and q.month=m)
               or exists (select 1 from app_private.money_month_reopen r where r.tenant_id=v_tenant and r.month=m and r.status in ('open','closing','verification_failed'))
        from app_private.money_month_close c
       where c.tenant_id=v_tenant and c.month=m
         and (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
      continue;
    end if;
    if v_pct is null then v_pct := app_private.money_doctor_pct(v_tenant); end if;
    if v_cl is not null and m < v_close_before then
      -- A clinic-scoped member must not learn whether another clinic has
      -- activity in this month. Only return its permitted closed/live rows.
      continue;
    elsif v_cl is null and not app_private.money_verified_month_activity(v_tenant, m) then
      -- Only this marker is safe for the client to render as zero: both
      -- accounting date and cross-month analysis incomeDate were checked.
      return query select m, ''::text, '{"empty_verified":true}'::jsonb, v_pct,
        'empty'::text, null::timestamptz, 0, false;
    elsif m >= v_close_before then
      return query
      select m, c.clinic_key, c.fields, v_pct, 'live'::text, null::timestamptz, 0, false
        from app_private.money_month_decimal(v_tenant, m, v_pct) c
       where (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
    else
      return query select m, ''::text, '{}'::jsonb, v_pct, 'unclosed'::text,
        null::timestamptz, 0, true;
    end if;
  end loop;
end $function$;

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
  if p_month < app_private.money_center_live_from(t,now())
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

CREATE OR REPLACE FUNCTION public.request_money_close(p_months text[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_tenant uuid; v_n integer := 0; m text;
        v_close_before text := app_private.money_center_live_from(app_private.my_tenant(), now());
begin
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then return 0; end if;
  if app_private.my_clinics() is not null then
    raise exception 'finance_close_requires_account_scope' using errcode='42501'; end if;
  if coalesce(array_length(p_months,1),0) = 0 or array_length(p_months,1) > 24 then
    raise exception 'request_money_close: 1..24 months' using errcode='22023'; end if;
  for m in select distinct x from unnest(p_months) x where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' and x < v_close_before loop
    continue when exists (select 1 from app_private.money_month_close c where c.tenant_id=v_tenant and c.month=m);
    continue when exists (select 1 from app_private.money_month_reopen r where r.tenant_id=v_tenant and r.month=m and r.status in ('open','closing','verification_failed'));
    continue when not app_private.money_verified_month_activity(v_tenant, m);
    insert into app_private.money_close_queue(tenant_id, month, reason)
    values (v_tenant, m, 'backfill') on conflict (tenant_id, month) do nothing;
    if found then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end $function$;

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
              and (reason not in ('backfill','scheduled') or month < app_private.money_center_live_from(money_close_queue.tenant_id,now()))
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

-- The 5th at 03:00 ranges from the 4th 13:00 UTC to the 5th 15:00 UTC.
-- The named schedule is updated in place. Include a recovery run on day 6.
do $job$
begin
 if exists(select 1 from pg_extension where extname='pg_cron') then
   perform cron.schedule('money-close-day5','*/15 * 4-5 * *','select app_private.money_enqueue_previous_month()');
   perform cron.schedule('money-close-catchup','15 1 6 * *','select app_private.money_enqueue_previous_month()');
 end if;
end $job$;
notify pgrst, 'reload schema';
