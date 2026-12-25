-- Keep 0149's audit, access checks, accounting and owner/clinic PK.
set local lock_timeout='5s';

-- First month that must remain live. Uses the same clinic clock as cron.
create or replace function app_private.money_live_from(at_time timestamptz)
returns text language sql stable set search_path='' as $$
 select to_char((at_time at time zone 'Africa/Tripoli') - interval '4 days 3 hours','YYYY-MM')
$$;
revoke all on function app_private.money_live_from(timestamptz) from public,anon,authenticated;

create or replace function app_private.money_has_activity(t uuid,m text)
returns boolean language sql stable set search_path='' as $$
 select exists (
   select 1 from public.sync_rows s where s.user_id=t and not s._deleted
   and s.entity in ('records','prosthetics','expenses')
   and (s.payload->>'date') >= m collate "C"
   and (s.payload->>'date') < app_private.m_next_month(m) collate "C"
 ) or exists (
   select 1 from public.sync_rows s where s.user_id=t and not s._deleted
   and s.entity='records' and (s.payload->>'incomeDate') >= m collate "C"
   and (s.payload->>'incomeDate') < app_private.m_next_month(m) collate "C"
 )
$$;
revoke all on function app_private.money_has_activity(uuid,text) from public,anon,authenticated;

create or replace function app_private.money_close_worker(p_budget_ms integer default 60000)
returns integer language plpgsql security definer set search_path = '' as $$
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
end $$;

-- The synchronous fast path applies to historical owner months only.
create or replace function public.read_profit_month(p_month text)
returns table(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text,
              closed_at timestamptz, revision integer, pending_reclose boolean)
language plpgsql volatile security definer set search_path='' as $$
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
end $$;
revoke all on function public.read_profit_month(text) from public,anon;
grant execute on function public.read_profit_month(text) to authenticated;


-- Serialize mutations with a first close, including activity on a different
-- income date. The ordinary 0149 trigger still owns the reopen audit.
create or replace function app_private.profit_dependency_changed()
returns trigger language plpgsql security definer set search_path='' as $$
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
end $$;
revoke all on function app_private.profit_dependency_changed() from public,anon,authenticated;
create or replace trigger profit_dependency_changed
 after insert or update or delete on public.sync_rows
 for each row execute function app_private.profit_dependency_changed();
notify pgrst,'reload schema';
