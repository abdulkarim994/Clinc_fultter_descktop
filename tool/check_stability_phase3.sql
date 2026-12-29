-- Run as a single script with the phase 3 schema installed.
-- No users or real financial rows. All test objects live in pg_temp.
begin;
set local statement_timeout='25s';
set local search_path = pg_temp, pg_catalog;
create temp table sync_rows (
  user_id uuid default '00000000-0000-4000-8000-000000000003',
  entity text, id text, payload jsonb, clinic_id text default 'A',
  _deleted boolean default false, _origin text default 'test', txid bigint default 1,
  primary key(user_id,entity,id)
) on commit drop;
create temp table money_month_close (like app_private.money_month_close including defaults including indexes) on commit drop;
create temp table money_month_close_history (like app_private.money_month_close_history) on commit drop;
create temp table money_close_queue (like app_private.money_close_queue including defaults including indexes) on commit drop;
create temp table money_month_reopen (
  tenant_id uuid, month text, status text, reopen_id uuid default gen_random_uuid(),
  opened_by uuid, opened_at timestamptz default now(), expires_at timestamptz,
  closed_at timestamptz, verification jsonb
) on commit drop;
create temp table money_month_audit (
  tenant_id uuid, month text, action text, actor uuid, reopen_id uuid, before jsonb, after jsonb, details jsonb
) on commit drop;
create temp table clinic_close_zones (like app_private.clinic_close_zones including all) on commit drop;
create temp table clinic_close_checkpoint (like app_private.clinic_close_checkpoint including all) on commit drop;
create temp table users(id uuid) on commit drop;
create temp table tenant_members(user_id uuid) on commit drop;
insert into users values ('00000000-0000-4000-8000-000000000003');
create function pg_temp.uid() returns uuid language sql as $$ select id from pg_temp.users $$;
create function pg_temp.my_tenant() returns uuid language sql as $$ select pg_temp.uid() $$;
create function pg_temp.my_clinics() returns text[] language sql as $$ select null::text[] $$;
create function pg_temp.can_reopen_month() returns boolean language sql as $$ select true $$;
create function pg_temp.can_see_row(text,text,text,jsonb) returns boolean language sql as $$ select $3='A' $$;
create function pg_temp.require_finance() returns void language plpgsql as $$ begin return; end $$;
create function pg_temp.test_now() returns timestamptz language sql as $$ select '2025-03-05 01:00:00+00'::timestamptz $$;

-- Clone just the routines being checked into the private test schema.
-- Explicit signatures reject incompatible versions. Copy calculations, not
-- privileges or auth context. No writes to permanent tables or auth claims.
do $copy$
declare
  f text;
  body text;
begin
  foreach f in array array[
    'app_private.fin3_js(jsonb)',
    'app_private.fin3_round(numeric)',
    'app_private.fin3_c(numeric)',
    'app_private.fin3_n0(jsonb)',
    'app_private.fin3_exp_amt(jsonb)',
    'app_private.fin3_full(jsonb)',
    'app_private.fin3_pd_doc(jsonb)',
    'app_private.fin3_pay_lab(jsonb, numeric)',
    'app_private.fin3_pay_doc(jsonb, numeric)',
    'app_private.fin3_pay_clin(jsonb, numeric)',
    'app_private.money_month_decimal(uuid, text, numeric)',
    'app_private.money_month_core_v2(uuid, text, double precision)',
    'app_private.money_doctor_pct(uuid)',
    'app_private.money_month_uses_fb(uuid, text)',
    'public.compute_money_month(text, numeric)',
    'public.treasury_month_summary(text)',
    'public.treasury_single_clinic_summary(text, text)',
    'app_private.money_center_live_from(uuid,timestamptz)',
    'app_private.money_capture_clinics(uuid,text,timestamptz)',
    'public.get_money_months(text[])',
    'app_private.close_money_month(uuid, text, text)',
    'app_private.money_has_activity(uuid, text)',
    'app_private.money_verified_month_activity(uuid, text)',
    'public.get_money_year(text)',
    'public.read_profit_month(text)',
    'app_private.money_close_worker(integer)',
    'app_private.profit_dependency_changed()',
    'app_private.money_enqueue_previous_month()',
    'public.finish_reopen_money_month(uuid)'
  ] loop
    -- After phase 5 the public SQL wrapper refers to a private implementation.
    -- Copy the calculation itself into pg_temp, never the live wrapper.
    if f like 'public.%' and to_regnamespace('clinic_rpc_v5') is not null then
      select replace(pg_get_functiondef(i.oid),
        'FUNCTION clinic_rpc_v5.'||i.proname||'(', 'FUNCTION public.'||p.proname||'(')
        into strict body from pg_proc p join pg_proc i on i.proargtypes=p.proargtypes
         and i.pronamespace='clinic_rpc_v5'::regnamespace
         and i.proname='f'||p.pronargs||'_'||p.proname
        where p.oid=f::regprocedure;
    else
      body := pg_get_functiondef(f::regprocedure);
    end if;
    body := replace(body, 'app_private.financial_sync_rows', 'pg_temp.sync_rows');
    body := replace(replace(replace(body, 'public.', 'pg_temp.'), 'auth.', 'pg_temp.'), 'app_private.', 'pg_temp.');
    body := regexp_replace(body, 'pg_temp[.](m_ws|m_truthy|m_next_month|m_cash|money_live_from|money_close_cutoff_month)[(]', 'app_private.\1(', 'g');
    body := replace(body, 'SECURITY DEFINER', 'SECURITY INVOKER');
    body := replace(body, 'now()', 'pg_temp.test_now()');
    body := replace(body, 'perform set_config(''request.jwt.', '-- perform set_config(''request.jwt.');
    if body not like 'CREATE OR REPLACE FUNCTION pg_temp.%' or body ~ '(public|auth|clinic_rpc_v5)[.]' then
      raise exception 'Isolation failed for %', f;
    end if;
    execute body;
  end loop;
end $copy$;
create trigger profit_dependency_changed after insert or delete or update on pg_temp.sync_rows
for each row execute function pg_temp.profit_dependency_changed();
insert into pg_temp.sync_rows(entity,id,payload) values
('settings','app.config','{"value":{"doctorPct":50,"ratesEnabled":true}}'),
('records','v','{"date":"2025-01-04","clinic":"A","amount":"١٫٠٠٥","payment":"كاش","_rateSnapshot":{"doctorPct":40.5}}'),
('records','v2','{"date":"2025-01-05","clinic":"A","amount":9.99}'),
('records','visit','{"date":"2025-01-05","clinic":"A","amount":20,"payment":"دين","isDebt":1}'),
('records','review','{"date":"2025-01-05","clinic":"A","amount":5,"payment":"كاش","service":"مراجعة"}'),
('debts','d','{"date":"2025-01-05","clinic":"A","type":"regular","total":20}'),
('records','p1','{"date":"2025-01-06","clinic":"A","amount":7.25,"payment":"كاش","isDebtPayment":1,"debtId":"d"}'),
('records','p2','{"date":"2025-02-01","clinic":"A","amount":12.75,"payment":"تحويل","isDebtPayment":1,"debtId":"d"}'),
('records','refund','{"date":"2025-01-07","clinic":"A","amount":-1.005,"payment":"كاش"}'),
('records','analysis','{"date":"2025-01-31","incomeDate":"2025-02-02","clinic":"A","isAnalysis":1,"amount":4.50,"payment":"كاش"}'),
('expenses','e','{"date":"2025-01-08","clinic":"A","amount":"2.675","payment":"كاش"}'),
('prosthetics','s','{"date":"2025-01-09","clinic":"A","total":30,"labValue":10,"doctorShare":8,"clinicShare":12,"payment":"كاش"}'),
('debts','pd','{"date":"2025-01-25","clinic":"A","type":"prosthetic","total":60}'),
('records','pp','{"date":"2025-02-09","clinic":"A","amount":17,"_fullAmount":17,"_docAmount":5,"_labAmount":7,"isDebtPayment":1,"debtId":"pd","payment":"كاش"}');
insert into pg_temp.sync_rows(user_id,entity,id,payload) values
('00000000-0000-4000-8000-000000000004','records','v','{"date":"2025-01-04","clinic":"A","amount":7777,"payment":"كاش"}');
-- Expected integer journal, independent of both server calculation functions.
-- Jan receipts     101 + 999 + 725 - 101 + 3000 = 4724
-- Feb receipts    1275 + 1700 = 2975. Analysis 450 posted on Feb income day.
-- Starting balance 1234, net flows 4456 and 3425, closing 5690 and 9115.
create temp table journal(m text, opening bigint, receipts bigint, doctor bigint,
  clinic bigint, lab bigint, anal bigint, expense bigint, closing bigint) on commit drop;
insert into journal values ('2025-01',1234,4724,1700,2024,1000,0,268,5690),
  ('2025-02',5690,2975,1100,1175,700,450,0,9115);
create function pg_temp.check_it(p boolean, step text) returns void language plpgsql as $$
begin
  if p is distinct from true then raise exception 'finance fixture failed at %', step; end if;
end $$;
do $tests$
declare
  t uuid := pg_temp.uid(); j record; f jsonb; c jsonb; a jsonb;
  v_open bigint := 1234; v_close bigint; rid uuid; rev integer;
begin
  perform pg_temp.check_it(app_private.money_close_cutoff_month('2025-03-05 02:59:59') = '2025-02'
    and app_private.money_close_cutoff_month('2025-03-05 03:00:00') = '2025-03'
    and app_private.money_live_from('2025-03-05 00:59:59+00') = '2025-02'
    and app_private.money_live_from('2025-03-05 01:00:00+00') = '2025-03','day five');
  perform pg_temp.check_it(pg_temp.fin3_c(1.005)=101 and pg_temp.fin3_c(-1.005)=-101,'signed ties');
  perform pg_temp.check_it(pg_temp.money_enqueue_previous_month()=1,'first schedule');
  perform pg_temp.check_it(pg_temp.money_enqueue_previous_month()=0,'queue replay');
  perform pg_temp.check_it(pg_temp.money_close_worker()=1,'close February');
  perform pg_temp.check_it(pg_temp.money_enqueue_previous_month()=0,'schedule after close');
  perform pg_temp.check_it(pg_temp.money_close_worker()=0,'worker replay');
  for j in select * from pg_temp.journal order by m loop
    select fields,revision into f,rev from pg_temp.read_profit_month(j.m) where clinic_key='*';
    perform pg_temp.check_it(rev=1 and (f->>'report/grandTotal')::bigint=j.receipts
      and (f->>'report/doctorTotal')::bigint=j.doctor
      and (f->>'report/clinicTotal')::bigint=j.clinic
      and (f->>'report/prosLabCost')::bigint=j.lab
      and (f->>'yr/analyses')::bigint=j.anal
      and (f->>'exp/total')::bigint=j.expense
      and (f->>'treasury/grand')::bigint=j.receipts
      and (f->>'archive/total')::bigint=j.receipts
      and j.doctor+j.clinic+j.lab=j.receipts,'monthly '||j.m);
    select fields into c from pg_temp.read_profit_month(j.m) where clinic_key='c:A';
    perform pg_temp.check_it((c->>'revenue')::bigint=j.receipts and
      (c->>'doctor')::bigint=j.doctor and (c->>'clinicShare')::bigint=j.clinic,'clinic');
    perform pg_temp.check_it(pg_temp.close_money_month(t,j.m,'backfill')=0,'locked replay');
    a := pg_temp.treasury_month_summary(j.m);
    v_close := v_open + (a->>'clinicCash')::bigint + (a->>'clinicXfer')::bigint
      + (a->>'prosCash')::bigint + (a->>'prosXfer')::bigint
      + (a->>'analCash')::bigint + (a->>'analXfer')::bigint
      - (a->>'expCash')::bigint - (a->>'expXfer')::bigint;
    perform pg_temp.check_it(v_open=j.opening and v_close=j.closing
      and (a#>>'{clinics,A}')::bigint=j.receipts,'carry '||j.m);
    v_open := v_close;
  end loop;
  perform pg_temp.check_it((select count(*)=0 from pg_temp.money_month_close_history),'no re-close');
  perform pg_temp.check_it((select count(distinct month)=12 and
    sum((fields->>'report/grandTotal')::bigint)=7699 and
    sum((fields->>'report/doctorTotal')::bigint)=2800 and
    sum((fields->>'report/clinicTotal')::bigint)=3199 and
    sum((fields->>'yr/analyses')::bigint)=450 and
    sum((fields->>'exp/total')::bigint)=268
    from pg_temp.get_money_year('2025') where clinic_key in ('*','')),'year');
  update pg_temp.sync_rows set payload=jsonb_set(payload,'{date}','"2025-02-06"') where id='p1';
  perform pg_temp.check_it((select count(*)=2 from pg_temp.money_close_queue),'both months queued');
  perform pg_temp.check_it((select bool_and(pending_reclose) from pg_temp.get_money_months(array['2025-01','2025-02'])),'stale signal');
  perform pg_temp.check_it(pg_temp.money_close_worker()=2,'move');
  perform pg_temp.check_it((select (fields->>'report/grandTotal')::int=3999 and revision=2
    from pg_temp.read_profit_month('2025-01') where clinic_key='*'),'old month');
  perform pg_temp.check_it((select (fields->>'report/grandTotal')::int=3700 and revision=2
    from pg_temp.read_profit_month('2025-02') where clinic_key='*'),'new month');
  update pg_temp.sync_rows set _deleted=true where id='p1';
  perform pg_temp.check_it(pg_temp.money_close_worker()=1,'void');
  perform pg_temp.check_it((select (fields->>'report/grandTotal')::int=2975 and revision=3
    from pg_temp.read_profit_month('2025-02') where clinic_key='*'),'void total');
  insert into pg_temp.money_month_reopen(tenant_id,month,status,expires_at)
    values(t,'2025-01','open',pg_temp.test_now()+interval '1 hour') returning reopen_id into rid;
  update pg_temp.sync_rows set payload=jsonb_set(payload,'{amount}','4.25') where id='e';
  perform pg_temp.check_it(pg_temp.money_close_worker()=0,'wait for reopen');
  perform pg_temp.check_it((pg_temp.finish_reopen_money_month(rid)->>'ok')::bool,'finish');
  perform pg_temp.check_it(pg_temp.money_close_worker()=1,'reclose once');
  perform pg_temp.check_it((select revision=3 and (fields->>'exp/total')::int=425 and not pending_reclose
    from pg_temp.read_profit_month('2025-01') where clinic_key='*'),'expense');
  perform pg_temp.check_it((select count(*)=6 from pg_temp.money_month_audit where action='verify_ok'),'verification audit');
  perform pg_temp.check_it((select count(*)=0 from pg_temp.money_close_queue),'queue drained');
end $tests$;
create or replace function pg_temp.my_clinics() returns text[] language sql as $$ select array['A']::text[] $$;
select pg_temp.check_it((pg_temp.treasury_single_clinic_summary('2025-02','A')#>>'{clinics,A}')::int=2975,'single-clinic');
select 'ok' as finance_check, count(*) as verified_closes from pg_temp.money_month_audit where action='verify_ok';
rollback;
