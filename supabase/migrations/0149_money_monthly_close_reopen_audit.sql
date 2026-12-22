-- ============================================================================
-- 0149 — الإقفال الشهري للأرباح + إعادة فتح الشهر + Audit Log (المرحلة 5). additive فقط.
-- لا تحذف/تعدّل أي بيانات في sync_rows. يعتمد على money_month_core_v2 (ثبت تطابقها مع
-- compute_money_month حقلاً بحقل — انظر output/docs/phase5_equivalence.md).
-- ============================================================================
set local lock_timeout = '5s';

create table if not exists app_private.money_close_config (
  key text primary key, value text not null, updated_at timestamptz not null default now());
insert into app_private.money_close_config(key,value) values ('enforce_closed_months','on') on conflict do nothing;

create table if not exists app_private.money_month_close (
  tenant_id     uuid    not null references auth.users(id) on delete cascade,
  month         text    not null check (month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  clinic_key    text    not null,
  calc_version  integer not null,
  fields        jsonb   not null,
  doctor_pct    numeric not null,
  uses_fallback boolean not null default false,
  source_count  integer not null default 0,
  source_max_txid bigint not null default 0,
  closed_at     timestamptz not null default now(),
  close_reason  text not null check (close_reason in ('scheduled','backfill','late_edit','manual','reopen')),
  revision      integer not null default 1,
  primary key (tenant_id, month, clinic_key)
);
create table if not exists app_private.money_month_close_history (like app_private.money_month_close);
alter table app_private.money_month_close_history add column if not exists replaced_at timestamptz not null default now();
create index if not exists money_month_close_history_k on app_private.money_month_close_history (tenant_id, month, replaced_at desc);

create table if not exists app_private.money_close_queue (
  tenant_id   uuid not null references auth.users(id) on delete cascade,
  month       text not null,
  reason      text not null,
  enqueued_at timestamptz not null default now(),
  attempts    integer not null default 0,
  last_error  text,
  primary key (tenant_id, month)
);

create table if not exists app_private.money_month_reopen (
  reopen_id   uuid primary key default gen_random_uuid(),
  tenant_id   uuid not null references auth.users(id) on delete cascade,
  month       text not null check (month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'),
  opened_by   uuid not null,
  opened_at   timestamptz not null default now(),
  reason      text not null check (char_length(btrim(reason)) >= 5),
  expires_at  timestamptz not null,
  status      text not null default 'open' check (status in ('open','closing','closed','verification_failed','expired')),
  closed_at   timestamptz,
  verification jsonb
);
create unique index if not exists money_month_reopen_one_active
  on app_private.money_month_reopen(tenant_id, month) where status in ('open','closing','verification_failed');

create table if not exists app_private.money_month_audit (
  audit_id   bigint generated always as identity primary key,
  at         timestamptz not null default now(),
  tenant_id  uuid not null,
  month      text not null,
  action     text not null check (action in ('reopen','row_insert','row_update','row_delete','close','verify_ok','verify_failed','reopen_expired','finish_reopen')),
  actor      uuid,
  reopen_id  uuid,
  entity     text, row_id text,
  before     jsonb, after jsonb,
  details    jsonb
);
create index if not exists money_month_audit_k on app_private.money_month_audit(tenant_id, month, at desc);
create or replace function app_private.money_audit_immutable() returns trigger language plpgsql as $$
begin raise exception 'money_month_audit is append-only'; end $$;
drop trigger if exists money_month_audit_no_change on app_private.money_month_audit;
create trigger money_month_audit_no_change before update or delete on app_private.money_month_audit
  for each row execute function app_private.money_audit_immutable();

alter table app_private.money_close_config enable row level security;
alter table app_private.money_month_close enable row level security;
alter table app_private.money_month_close_history enable row level security;
alter table app_private.money_close_queue enable row level security;
alter table app_private.money_month_reopen enable row level security;
alter table app_private.money_month_audit enable row level security;
revoke all on app_private.money_close_config, app_private.money_month_close, app_private.money_month_close_history,
  app_private.money_close_queue, app_private.money_month_reopen, app_private.money_month_audit from public, anon, authenticated;

-- نسبة الطبيب (منسوخة حرفياً من build_money_snapshots)
create or replace function app_private.money_doctor_pct(p_tenant uuid)
returns numeric language plpgsql stable security definer set search_path = '' as $$
declare v_cfg jsonb; v_on boolean; v_dp float8; v_pct numeric := 0;
begin
  select s.payload->'value' into v_cfg from public.sync_rows s
   where s.user_id=p_tenant and s.entity='settings' and s.id='app.config' and not s._deleted;
  v_on := case
    when v_cfg->'ratesEnabled' is not null and v_cfg->'ratesEnabled' <> 'null'::jsonb then v_cfg->'ratesEnabled' = 'true'::jsonb
    when (v_cfg->'doctorPct' is not null and v_cfg->'doctorPct' <> 'null'::jsonb)
      or (jsonb_typeof(v_cfg->'clinicRates'->'clinics')='object' and v_cfg->'clinicRates'->'clinics' <> '{}'::jsonb) then true
    else false end;
  if v_on then
    v_pct := 50;
    if v_cfg->'doctorPct' is not null and v_cfg->'doctorPct' <> 'null'::jsonb and app_private.m_ws(v_cfg->>'doctorPct') <> '' then
      v_dp := app_private.m_rate_js(v_cfg->'doctorPct');
      if v_dp not in ('NaN'::float8,'Infinity'::float8,'-Infinity'::float8) then
        v_pct := least(greatest(v_dp,0),100)::numeric;
      end if;
    end if;
  end if;
  return v_pct;
end; $$;

-- هل الشهر مقفل (ولم تُفتح له نافذة نشطة)؟ يُرجع الشهر المقفل الأول أو null
create or replace function app_private.money_month_gate(p_tenant uuid, p_entity text, p_new jsonb, p_old jsonb)
returns text language plpgsql stable security definer set search_path = '' as $$
declare m text; v_cur text := to_char(now() at time zone 'Africa/Tripoli','YYYY-MM');
begin
  if p_entity not in ('records','prosthetics','expenses','debts') then return null; end if;
  if coalesce((select value from app_private.money_close_config where key='enforce_closed_months'),'on') <> 'on' then return null; end if;
  for m in select distinct x from unnest(array[
      substr(p_new->>'date',1,7), substr(p_new->>'incomeDate',1,7),
      substr(p_old->>'date',1,7), substr(p_old->>'incomeDate',1,7)]) x
    where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' and x < v_cur order by 1
  loop
    if exists (select 1 from app_private.money_month_close c where c.tenant_id=p_tenant and c.month=m and c.clinic_key='*')
       and not exists (select 1 from app_private.money_month_reopen r
                        where r.tenant_id=p_tenant and r.month=m and r.status='open' and r.expires_at>now()) then
      return m;
    end if;
  end loop;
  return null;
end $$;

-- تأشير الشهر المقفل المعدَّل خارج المسار المحروس + تدقيق التعديلات داخل نافذة إعادة الفتح
create or replace function app_private.money_mark_dirty()
returns trigger language plpgsql security definer set search_path = '' as $$
declare m text; rid uuid;
begin
  if new.entity not in ('records','prosthetics','expenses','debts') then return new; end if;
  begin
    for m in
      select distinct x from unnest(array[
        substr(new.payload->>'date',1,7), substr(new.payload->>'incomeDate',1,7),
        case when tg_op='UPDATE' then substr(old.payload->>'date',1,7) end,
        case when tg_op='UPDATE' then substr(old.payload->>'incomeDate',1,7) end]) x
      where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
    loop
      if exists (select 1 from app_private.money_month_close c
                  where c.tenant_id = new.user_id and c.month = m and c.clinic_key = '*') then
        insert into app_private.money_close_queue(tenant_id, month, reason)
        values (new.user_id, m, 'late_edit') on conflict do nothing;
        select reopen_id into rid from app_private.money_month_reopen
         where tenant_id=new.user_id and month=m and status='open' and expires_at>now();
        insert into app_private.money_month_audit(tenant_id,month,action,actor,reopen_id,entity,row_id,before,after,details)
        values (new.user_id, m,
                case when tg_op='INSERT' then 'row_insert' when new._deleted and not coalesce(old._deleted,false) then 'row_delete' else 'row_update' end,
                auth.uid(), rid, new.entity, new.id,
                case when tg_op='UPDATE' then jsonb_build_object('payload',old.payload,'deleted',old._deleted) end,
                jsonb_build_object('payload',new.payload,'deleted',new._deleted),
                jsonb_build_object('inside_reopen_window', rid is not null));
      end if;
    end loop;
  exception when others then
    raise warning 'money_mark_dirty failed: %', sqlerrm;
  end;
  return new;
end $$;
drop trigger if exists money_mark_dirty_after_write on public.sync_rows;
create trigger money_mark_dirty_after_write after insert or update on public.sync_rows
  for each row execute function app_private.money_mark_dirty();

-- إقفال (أو إعادة إقفال) شهر + تحقق مستقل بمقارنة compute_money_month؛ أي فرق ⇒ استثناء ⇒ تراجع تلقائي للإقفال السابق
create or replace function app_private.close_money_month(p_tenant uuid, p_month text, p_reason text)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_pct numeric := app_private.money_doctor_pct(p_tenant); v_cnt integer; v_tx bigint; n integer;
        old_f jsonb; new_f jsonb; ref_f jsonb; v_claims text; v_sub text; v_rid uuid; v_actor uuid; v_rev integer;
begin
  perform pg_advisory_xact_lock(hashtextextended('money-close:'||p_tenant::text||':'||p_month, 0));
  select count(*), coalesce(max(s.txid),0) into v_cnt, v_tx
    from public.sync_rows s
   where s.user_id=p_tenant and s.entity in ('records','prosthetics','expenses') and not s._deleted
     and substr(s.payload->>'date',1,7) = p_month;
  select coalesce(jsonb_object_agg(clinic_key, fields),'{}') into old_f from app_private.money_month_close where tenant_id=p_tenant and month=p_month;

  insert into app_private.money_month_close_history
  select c.*, now() from app_private.money_month_close c where c.tenant_id=p_tenant and c.month=p_month;
  delete from app_private.money_month_close where tenant_id=p_tenant and month=p_month;
  v_rev := coalesce((select max(h.revision) from app_private.money_month_close_history h where h.tenant_id=p_tenant and h.month=p_month),0) + 1;
  insert into app_private.money_month_close
    (tenant_id, month, clinic_key, calc_version, fields, doctor_pct, uses_fallback,
     source_count, source_max_txid, close_reason, revision)
  select p_tenant, p_month, c.clinic_key, 3, c.fields, v_pct,
         app_private.money_month_uses_fb(p_tenant, p_month), v_cnt, v_tx, p_reason, v_rev
    from app_private.money_month_core_v2(p_tenant, p_month, v_pct::float8) c;
  get diagnostics n = row_count;
  if n = 0 then
    raise exception 'close_money_month: no rows for % %', p_tenant, p_month using errcode='P0002';
  end if;

  -- تحقق مستقل: compute_money_month بهوية المالك (تُستعاد الهوية بعده)
  select coalesce(jsonb_object_agg(clinic_key, fields),'{}') into new_f from app_private.money_month_close where tenant_id=p_tenant and month=p_month;
  v_claims := current_setting('request.jwt.claims', true); v_sub := current_setting('request.jwt.claim.sub', true);
  perform set_config('request.jwt.claims', json_build_object('sub',p_tenant::text,'role','authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', p_tenant::text, true);
  select coalesce(jsonb_object_agg(clinic_key, fields),'{}') into ref_f from public.compute_money_month(p_month, v_pct);
  perform set_config('request.jwt.claims', coalesce(v_claims,''), true);
  perform set_config('request.jwt.claim.sub', coalesce(v_sub,''), true);

  select reopen_id, opened_by into v_rid, v_actor from app_private.money_month_reopen
   where tenant_id=p_tenant and month=p_month and status in ('closing','open','verification_failed') order by opened_at desc limit 1;
  if ref_f is distinct from new_f then
    raise exception 'verification_failed: % % differs from compute_money_month', p_tenant, p_month using errcode='P0001', detail = jsonb_build_object('ref',ref_f,'new',new_f)::text;
  end if;
  insert into app_private.money_month_audit(tenant_id,month,action,actor,reopen_id,before,after,details)
  values (p_tenant,p_month,'verify_ok',v_actor,v_rid,nullif(old_f,'{}'::jsonb),new_f,
          jsonb_build_object('reason',p_reason,'revision',v_rev,
            'changed_fields',(select coalesce(jsonb_object_agg(k,jsonb_build_object('old',old_f->k,'new',new_f->k)),'{}')
                                from jsonb_object_keys(new_f) k where old_f->k is distinct from new_f->k)));
  insert into app_private.money_month_audit(tenant_id,month,action,actor,reopen_id,details)
  values (p_tenant,p_month,'close',v_actor,v_rid,jsonb_build_object('reason',p_reason,'revision',v_rev));
  update app_private.money_month_reopen set status='closed', closed_at=now(), verification=jsonb_build_object('ok',true,'revision',v_rev)
   where tenant_id=p_tenant and month=p_month and status in ('closing','open','verification_failed') and (status<>'open');
  return n;
end $$;

-- العامل: ميزانية وقت ≤ 60ث؛ يتخطى الأشهر ذات نافذة إعادة فتح نشطة؛ ينهي النوافذ المنتهية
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
create or replace function app_private.money_enqueue_previous_month()
returns integer language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  with prev as (select to_char((date_trunc('month', now() at time zone 'Africa/Tripoli') - interval '1 month'), 'YYYY-MM') m)
  insert into app_private.money_close_queue(tenant_id, month, reason)
  select u.id, prev.m, 'scheduled' from auth.users u, prev
   where not exists (select 1 from app_private.tenant_members tm where tm.user_id = u.id)
     and exists (select 1 from public.sync_rows s where s.user_id=u.id and s.entity in ('records','prosthetics','expenses')
                    and not s._deleted and substr(s.payload->>'date',1,7) = prev.m)
     and not exists (select 1 from public.sync_rows s where s.user_id=u.id and (s._origin='dSeed' or s.id like 't222-%')
                    and substr(s.payload->>'date',1,7) = prev.m)
  on conflict (tenant_id, month) do update set reason='scheduled', attempts=0, last_error=null;
  get diagnostics n = row_count;
  return n;
end $$;

revoke all on function app_private.money_mark_dirty(), app_private.money_doctor_pct(uuid), app_private.money_month_gate(uuid,text,jsonb,jsonb),
  app_private.close_money_month(uuid,text,text), app_private.money_close_worker(integer),
  app_private.money_enqueue_previous_month(), app_private.money_audit_immutable() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- صلاحية «إعادة فتح الشهر»: المالك دائماً؛ العضو فقط إن كانت permissions.reopen_month=true ومعها finance=true
-- ---------------------------------------------------------------------------
create or replace function app_private.can_reopen_month()
returns boolean language plpgsql stable security definer set search_path = '' as $$
declare m app_private.tenant_members%rowtype; v_uid uuid := auth.uid();
begin
  if v_uid is null then return false; end if;
  select * into m from app_private.tenant_members where user_id = v_uid;
  if not found then return true; end if;                       -- المالك
  if not m.active or m.revoked_at is not null then return false; end if;
  if m.role = 'admin' then return true; end if;
  return coalesce(m.permissions->'reopen_month' = 'true'::jsonb, false)
     and coalesce(m.permissions->'finance' = 'true'::jsonb, false)
     and app_private.my_clinics() is null;                      -- لا لعضو مقيَّد بعيادة
end $$;

create or replace function public.reopen_money_month(p_month text, p_reason text, p_hours integer default 24)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_t uuid := app_private.my_tenant(); v_id uuid; v_cur text := to_char(now() at time zone 'Africa/Tripoli','YYYY-MM');
begin
  if v_t is null or not app_private.can_reopen_month() then
    raise exception 'forbidden: reopen_month permission required' using errcode='42501'; end if;
  if p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$' or p_month >= v_cur then
    return jsonb_build_object('error','invalid_month'); end if;
  if char_length(btrim(coalesce(p_reason,''))) < 5 then return jsonb_build_object('error','reason_required'); end if;
  if not exists(select 1 from app_private.money_month_close where tenant_id=v_t and month=p_month and clinic_key='*') then
    return jsonb_build_object('error','month_not_closed'); end if;
  if exists(select 1 from app_private.money_month_reopen where tenant_id=v_t and month=p_month and status in ('open','closing','verification_failed')) then
    return jsonb_build_object('error','already_open'); end if;
  insert into app_private.money_month_reopen(tenant_id,month,opened_by,reason,expires_at)
  values (v_t,p_month,auth.uid(),btrim(p_reason), now()+make_interval(hours=>least(greatest(coalesce(p_hours,24),1),72)))
  returning reopen_id into v_id;
  insert into app_private.money_month_audit(tenant_id,month,action,actor,reopen_id,details)
  values (v_t,p_month,'reopen',auth.uid(),v_id,jsonb_build_object('reason',btrim(p_reason),'hours',p_hours,
    'closed_revision',(select max(revision) from app_private.money_month_close where tenant_id=v_t and month=p_month)));
  return jsonb_build_object('ok',true,'reopen_id',v_id);
end $$;

create or replace function public.finish_reopen_money_month(p_reopen_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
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
end $$;

create or replace function public.get_money_audit(p_month text default null, p_limit integer default 100)
returns table(at timestamptz, month text, action text, actor uuid, reopen_id uuid, entity text, row_id text, before jsonb, after jsonb, details jsonb)
language plpgsql stable security definer set search_path = '' as $$
declare v_t uuid := app_private.my_tenant();
begin
  perform app_private.require_finance();
  if v_t is null or app_private.my_clinics() is not null then return; end if;
  return query select a.at,a.month,a.action,a.actor,a.reopen_id,a.entity,a.row_id,a.before,a.after,a.details
    from app_private.money_month_audit a where a.tenant_id=v_t and (p_month is null or a.month=p_month)
    order by a.at desc limit greatest(1,least(coalesce(p_limit,100),500));
end $$;

-- القراءة: المقفل من الفهرس، غير المقفل حيّ على الخادم (شهر واحد بالفهارس)
create or replace function public.get_money_months(p_months text[])
returns table(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text,
              closed_at timestamptz, revision integer, pending_reclose boolean)
language plpgsql stable security definer set search_path = '' as $$
declare v_tenant uuid; v_cl text[]; m text; v_pct numeric;
begin
  perform app_private.require_finance();
  v_tenant := app_private.my_tenant();
  if v_tenant is null then return; end if;
  if coalesce(array_length(p_months,1),0) = 0 or array_length(p_months,1) > 24 then
    raise exception 'get_money_months: 1..24 months' using errcode='22023'; end if;
  v_cl := app_private.my_clinics();
  v_pct := app_private.money_doctor_pct(v_tenant);
  for m in select distinct x from unnest(p_months) x where x ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' order by 1 loop
    if exists (select 1 from app_private.money_month_close c where c.tenant_id=v_tenant and c.month=m) then
      return query
      select c.month, c.clinic_key, c.fields, c.doctor_pct, 'closed'::text, c.closed_at, c.revision,
             exists (select 1 from app_private.money_close_queue q where q.tenant_id=v_tenant and q.month=m)
               or exists (select 1 from app_private.money_month_reopen r where r.tenant_id=v_tenant and r.month=m and r.status in ('open','closing','verification_failed'))
        from app_private.money_month_close c
       where c.tenant_id=v_tenant and c.month=m
         and (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
    else
      return query
      select m, c.clinic_key, c.fields, v_pct, 'live'::text, null::timestamptz, 0, false
        from app_private.money_month_core_v2(v_tenant, m, v_pct::float8) c
       where (v_cl is null or (c.clinic_key like 'c:%' and substr(c.clinic_key,3) = any(v_cl)));
    end if;
  end loop;
end $$;

create or replace function public.get_money_year(p_year text)
returns table(month text, clinic_key text, fields jsonb, doctor_pct numeric, source text,
              closed_at timestamptz, revision integer, pending_reclose boolean)
language sql stable security definer set search_path = '' as $$
  select * from public.get_money_months(
    array(select p_year||'-'||lpad(i::text,2,'0') from generate_series(1,12) i
           where p_year||'-'||lpad(i::text,2,'0') <= to_char(now() at time zone 'Africa/Tripoli','YYYY-MM')));
$$;

revoke all on function app_private.can_reopen_month() from public, anon, authenticated;
revoke all on function public.reopen_money_month(text,text,integer), public.finish_reopen_money_month(uuid),
  public.get_money_audit(text,integer), public.get_money_months(text[]), public.get_money_year(text) from public, anon;
grant execute on function public.reopen_money_month(text,text,integer), public.finish_reopen_money_month(uuid),
  public.get_money_audit(text,integer), public.get_money_months(text[]), public.get_money_year(text) to authenticated;

-- جدولة: يوم 5 الساعة 01:00 GMT = 03:00 بتوقيت طرابلس + عامل كل دقيقتين (فارغ غالباً = كلفة ~0)
select cron.schedule('money-close-day5', '0 1 5 * *', $$ select app_private.money_enqueue_previous_month() $$);
select cron.schedule('money-close-worker', '*/2 * * * *', $$ select app_private.money_close_worker(60000) $$);

-- فرض الإقفال عند نقطة دخول المزامنة الوحيدة (apply_changes) — رفضٌ لكل عملية
CREATE OR REPLACE FUNCTION public.apply_changes(ops jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'pg_temp'
AS $function$
declare
  v_tenant        uuid := app_private.my_tenant();
  v_is_mem        boolean := auth.uid() is distinct from app_private.my_tenant();
  v_wr            text;
  op              jsonb;
  v_opid          text; v_entity text; v_action text; v_id text; v_hlc text;
  v_payload       jsonb; v_clinic text; v_origin text;
  cur             sync_rows%rowtype;
  v_cur_found     boolean;
  v_fin_seq       bigint;
  v_fin_hlc       text;
  did_apply       boolean;
  v_feat          jsonb;
  v_results_arr   jsonb[] := '{}'::jsonb[];
  v_cc            int;
  v_guard         jsonb;
  v_ro            jsonb;
  v_ro_done       boolean := false;
  v_active        jsonb;
  v_op_cl         text;
  v_cur_cl        text;
  v_max           int;
  v_names         jsonb;
  v_cl_done       boolean := false;
  v_cl_live_start int := 0;
  v_cl_batch_dels int := 0;
  v_cl_batch_adds int := 0;
  v_mg            text;
begin
  if auth.uid() is null then
    raise exception 'apply_changes: not authenticated';
  end if;

  if v_tenant is null then
    for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
      v_entity := op->>'entity';
      v_id     := coalesce(op->>'id', op->'row'->>'id');
      if v_entity is null or v_id is null then
        continue;
      end if;
      v_results_arr := array_append(v_results_arr, jsonb_build_object(
        'op_id', op->>'op_id', 'entity', v_entity, 'id', v_id,
        'rejected', 'membership_revoked'));
    end loop;
    return jsonb_build_object('results', coalesce(to_jsonb(v_results_arr), '[]'::jsonb),
                              'error', 'membership_revoked');
  end if;

  -- Use the same license/grace decision as the statement trigger.
  -- Per-row checks still reject deletes and genuinely new work in grace.
  perform app_private.write_license_state();

  if exists (
    select 1 from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) c(op)
     where c.op->>'entity' = 'settings'
       and coalesce(c.op->>'id', c.op->'row'->>'id') like 'cfg:l:clinics:%'
  ) then
    v_names := public.clinic_names(v_tenant);
    v_cl_live_start := jsonb_array_length(v_names);
    select count(*) into v_cl_batch_dels
      from (
        select distinct coalesce(d.op->>'id', d.op->'row'->>'id') as target
          from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) d(op)
         where d.op->>'entity' = 'settings'
           and coalesce(d.op->>'action', 'upsert') = 'delete'
           and coalesce(d.op->>'id', d.op->'row'->>'id') like 'cfg:l:clinics:%'
           and not (
             d.op->>'op_id' is not null
             and exists (
               select 1 from applied_ops a
                where a.user_id = v_tenant and a.op_id = d.op->>'op_id')
           )
      ) t
     where exists (
       select 1 from sync_rows r
        where r.user_id = v_tenant and r.entity = 'settings'
          and r.id = t.target
          and coalesce(r._deleted, false) = false
     );
    v_cl_done := true;
  end if;

  for op in select value from jsonb_array_elements(coalesce(ops, '[]'::jsonb)) as t(value) loop
    v_opid    := op->>'op_id';
    v_entity  := op->>'entity';
    v_action  := coalesce(op->>'action', 'upsert');
    v_payload := coalesce(op->'row', '{}'::jsonb);
    v_id      := coalesce(op->>'id',  v_payload->>'id');
    v_hlc     := coalesce(op->>'hlc', v_payload->>'_hlc');
    v_clinic  := v_payload->>'clinic_id';
    v_origin  := v_payload->>'_origin';

    if v_entity is null or v_id is null then
      continue;
    end if;

    if v_is_mem then
      if app_private.my_clinics() is not null and (
           v_action = 'delete' or coalesce(v_payload->>'_deleted','false') in ('true','1')
           or (nullif(v_payload->>'clinic','') is not null
               and v_payload->>'clinic' is distinct from nullif(v_clinic,''))) then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id',v_opid,'entity',v_entity,'id',v_id,'rejected','clinic_forbidden'));
        continue;
      end if;
      if app_private.stored_row_hidden(v_tenant, v_entity, v_id) then
        v_wr := 'clinic_forbidden';
      else
        v_wr := app_private.can_write_row(
                  v_entity, v_id, nullif(v_clinic, ''),
                  nullif(app_private.stored_clinic_of(v_tenant, v_entity, v_id), ''));
      end if;
      if v_wr is not null then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', v_wr, 'clinic', nullif(v_clinic, '')));
        continue;
      end if;
    end if;

    if v_entity = 'settings' and v_id = 'app.config' and v_action <> 'delete'
       and jsonb_typeof(v_payload->'value'->'clinics') = 'array' then
      v_cc := jsonb_array_length(v_payload->'value'->'clinics');
      if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
      v_active := v_feat->'active_clinics';
      if v_active is not null and jsonb_typeof(v_active) = 'array'
         and jsonb_array_length(v_active) > 0
         and jsonb_array_length(v_active) <=
             coalesce(nullif(v_feat->>'max_clinics','')::int,
                      jsonb_array_length(v_active)) then
        null;
      else
        v_guard := public.clinics_guard(v_tenant, v_cc);
        if (v_guard->>'block')::boolean then
          raise exception 'clinics_over_limit: % of %',
            v_guard->>'count', v_guard->>'max' using errcode = 'P0001';
        end if;
      end if;
    end if;

    if v_entity = 'settings' and v_id like 'cfg:l:clinics:%'
       and v_action <> 'delete'
       and (v_payload->'value'->>'v') is not null then
      if not exists (
        select 1 from sync_rows r
         where r.user_id = v_tenant and r.entity = 'settings' and r.id = v_id
           and coalesce(r._deleted, false) = false
      ) then
        if v_feat is null then v_feat := public.effective_features(v_tenant); end if;
        v_max := nullif(v_feat->>'max_clinics', '')::int;
        if v_max is not null and v_max > 0
           and public.clinics_enforcement_on() then
          if not v_cl_done then
            v_names := public.clinic_names(v_tenant);
            v_cl_live_start := jsonb_array_length(v_names);
            v_cl_done := true;
          end if;
          if not exists (
               select 1 from jsonb_array_elements(v_names) n
                where trim(both from n.value #>> '{}') =
                      trim(both from v_payload->'value'->>'v')
             ) then
            v_cl_batch_adds := v_cl_batch_adds + 1;
            if v_cl_live_start + v_cl_batch_adds - v_cl_batch_dels >
               greatest(v_max, v_cl_live_start) then
              v_results_arr := array_append(v_results_arr, jsonb_build_object(
                'op_id', v_opid, 'entity', v_entity, 'id', v_id,
                'rejected', 'clinics_over_limit',
                'max', v_max, 'live', v_cl_live_start));
              continue;
            end if;
          end if;
        end if;
      end if;
    end if;

    -- قراءةٌ واحدةٌ فقط للصفّ المخزون (تُستعمل لعيادة المخزون و HLC والنتيجة عند عدم التعديل)
    select * into cur from sync_rows
     where user_id = v_tenant and entity = v_entity and id = v_id;
    v_cur_found := found;

    -- 0149: شهر مقفل لا يُعدَّل إلا ضمن نافذة «إعادة فتح الشهر» — رفضٌ لكل عملية (لا يُسقط الدفعة، يُحجر الصف محلياً)
    if v_entity in ('records','prosthetics','expenses','debts') then
      v_mg := app_private.money_month_gate(v_tenant, v_entity, v_payload, case when v_cur_found then cur.payload end);
      if v_mg is not null then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', 'month_closed', 'month', v_mg));
        continue;
      end if;
    end if;

    v_op_cl := coalesce(nullif(trim(both from v_payload->>'clinic'), ''),
                        nullif(trim(both from v_payload->>'clinic_id'), ''),
                        nullif(trim(both from v_clinic), ''));
    v_cur_cl := case when v_cur_found then nullif(trim(both from cur.clinic_id), '') else null end;
    if v_entity <> 'settings' and (v_op_cl is not null or v_cur_cl is not null) then
      if not v_ro_done then
        v_ro := public.clinic_readonly_set(v_tenant);
        v_ro_done := true;
      end if;
      if v_ro is not null and (
           (v_op_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_op_cl))
        or (v_cur_cl is not null and exists (
              select 1 from jsonb_array_elements(v_ro) r
               where trim(both from r.value #>> '{}') = v_cur_cl))
      ) then
        v_results_arr := array_append(v_results_arr, jsonb_build_object(
          'op_id', v_opid, 'entity', v_entity, 'id', v_id,
          'rejected', 'clinic_readonly',
          'clinic', coalesce(v_op_cl, v_cur_cl)));
        continue;
      end if;
    end if;

    v_hlc := public.hlc_clamp_future(v_hlc);
    if v_payload ? '_hlc' then
      v_payload := jsonb_set(v_payload, '{_hlc}', to_jsonb(v_hlc));
    end if;

    if v_opid is not null and exists (select 1 from applied_ops where user_id = v_tenant and op_id = v_opid) then
      v_results_arr := array_append(v_results_arr, jsonb_build_object(
        'op_id', v_opid, 'entity', v_entity, 'id', v_id,
        'server_seq', case when v_cur_found then cur.server_seq else null end,
        'applied_hlc', case when v_cur_found then cur._hlc else null end,
        'skipped', true));
      continue;
    end if;

    did_apply := false;
    v_fin_seq := case when v_cur_found then cur.server_seq else null end;
    v_fin_hlc := case when v_cur_found then cur._hlc else null end;

    if not v_cur_found
       or hlc_is_newer(v_hlc, cur._hlc)
       or (cur._hlc is distinct from public.hlc_clamp_future(cur._hlc)
           and v_hlc = public.hlc_clamp_future(v_hlc)) then
      insert into sync_rows (user_id, entity, id, payload, clinic_id, _hlc, _deleted, _origin)
      values (v_tenant, v_entity, v_id, v_payload, v_clinic, v_hlc, (v_action = 'delete'), v_origin)
      on conflict (user_id, entity, id) do update
        set payload   = excluded.payload,
            clinic_id = excluded.clinic_id,
            _hlc      = excluded._hlc,
            _deleted  = excluded._deleted,
            _origin   = excluded._origin
      returning server_seq, _hlc into v_fin_seq, v_fin_hlc;
      did_apply := true;
    end if;

    if v_opid is not null then
      insert into applied_ops (user_id, op_id) values (v_tenant, v_opid)
      on conflict (user_id, op_id) do nothing;
    end if;

    v_results_arr := array_append(v_results_arr, jsonb_build_object(
      'op_id', v_opid, 'entity', v_entity, 'id', v_id,
      'server_seq', v_fin_seq, 'applied_hlc', v_fin_hlc, 'applied', did_apply));
  end loop;

  return jsonb_build_object('results', coalesce(to_jsonb(v_results_arr), '[]'::jsonb));
end;
$function$;
