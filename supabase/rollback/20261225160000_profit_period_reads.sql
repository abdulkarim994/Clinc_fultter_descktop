drop trigger if exists profit_dependency_changed on public.sync_rows;
drop function if exists app_private.profit_dependency_changed();
drop function if exists public.read_profit_month(text);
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
              and not exists (select 1 from app_private.money_month_reopen r
                               where r.tenant_id=money_close_queue.tenant_id and r.month=money_close_queue.month
                                 and r.status='open' and r.expires_at>now())
            order by enqueued_at for update skip locked loop
    exit when extract(epoch from clock_timestamp()-t0)*1000 > p_budget_ms;
    begin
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

-- جدولة الإقفال: الشهر السابق لكل مالك له نشاط (يستثني أشهر بيانات seed)
drop function if exists app_private.money_has_activity(uuid,text);
drop function if exists app_private.money_live_from(timestamptz);
notify pgrst,'reload schema';
