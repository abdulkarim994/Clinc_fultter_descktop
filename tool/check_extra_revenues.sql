-- Disposable finance CI database, after the phase 3 race checks.
begin;
do $$ begin
  if current_database() <> 'finance_phase3_ci' then
    raise exception 'Expected disposable finance_phase3_ci';
  end if;
end $$;
alter table public.sync_rows add column _hlc text, add column server_seq bigint default 1;
create schema clinic_rpc_v5;
create function clinic_rpc_v5.require_session() returns void language plpgsql as $$
begin
  if current_setting('test.session',true) is distinct from 'valid' then
    raise exception 'session' using errcode='PT401';
  end if;
end $$;
\ir ../supabase/migrations/20261226214425_treasury_detail_page.sql
alter function public.treasury_detail_page(text,text,text,text,integer) set schema clinic_rpc_v5;
alter function clinic_rpc_v5.treasury_detail_page(text,text,text,text,integer) rename to f5_treasury_detail_page;
\ir ../supabase/migrations/20261229214256_clinic_extra_revenues.sql
\ir ../supabase/migrations/20261230090743_center_receipt_details.sql

insert into public.sync_rows(entity,id,payload) values
('records','tri','{"isAnalysis":1,"clinic":"A","date":"2023-04-01","amount":50.1,"payment":"كاش"}'),
('records','opg','{"isAnalysis":1,"clinic":"","clinic_id":"","extraRevenueScope":"center","extraRevenuePatientName":"Example","date":"2023-03-31","incomeDate":"2023-04-01","amount":120.35,"payment":"تحويل","extraRevenueTypeId":"opg","analysisName":"OPG","extraRevenueNote":"private"}');
do $$
declare a jsonb; f jsonb;
begin
  a:=public.treasury_month_summary('2023-04');
  if (a->>'analCash')::bigint is distinct from 5010 or (a->>'analXfer')::bigint is distinct from 12035
    then raise exception 'incorrect totals %',a; end if;
  select fields into strict f from public.read_profit_month('2023-04') where clinic_key='*';
  if (f->>'yr/analyses')::bigint is distinct from 17045 or (f->>'report/doctorTotal')::bigint is distinct from 0
     or (f->>'report/grandTotal')::bigint is distinct from 0 then
    raise exception 'duplicate or omitted income %', f; end if;
  a:=clinic_rpc_v5.f5_treasury_detail_page('2023-04','anal');
  if (a#>>'{rows,0,data,extraRevenueTypeId}') is distinct from 'opg' or
      a#>'{rows,0,data}' ? 'extraRevenueNote' then raise exception 'incorrect projection %',a; end if;
  if (a#>>'{rows,0,data,extraRevenuePatientName}') is distinct from 'Example' then
    raise exception 'missing centre receipt'; end if;
  if has_function_privilege('anon','public.clinic_extra_revenues_v1(jsonb)','execute')
     then raise exception 'anonymous grant'; end if;
end $$;

savepoint pharmacy;
insert into public.sync_rows(entity,id,payload) values
('records','pharmacy','{"isAnalysis":1,"clinic":"","clinic_id":"","date":"2023-05-11","amount":37.05,"payment":"كاش","extraRevenueTypeId":"item","extraRevenueKind":"pharmacy","extraRevenueQuantity":3,"extraRevenueUnitPrice":12.35,"extraRevenueScope":"center","analysisName":"item"}');
do $$
declare a jsonb; f jsonb;
begin
  a:=public.treasury_month_summary('2023-05');
  if (a->>'analCash')::bigint is distinct from 3705 then raise exception 'invalid pharmacy treasury %',a; end if;
  select fields into strict f from public.read_profit_month('2023-05') where clinic_key='*';
  if (f->>'yr/analyses')::bigint is distinct from 3705 or (f->>'report/doctorTotal')::bigint is distinct from 0
    then raise exception 'invalid pharmacy profit %',f; end if;
  a:=clinic_rpc_v5.f5_treasury_detail_page('2023-05','anal');
  if (a#>>'{rows,0,data,extraRevenueQuantity}') is distinct from '3' then raise exception 'missing quantity'; end if;
end $$;
rollback to pharmacy;

insert into public.sync_rows(user_id,entity,id,payload,_deleted,server_seq)
select case when i=402 then gen_random_uuid() else auth.uid() end,
 case when i=403 then 'expenses' else 'records' end, 'r'||i,
 jsonb_build_object('isAnalysis',case when i=404 then 0 else 1 end,
  'incomeDate',case when i<224 then '2026-12-20' end,'amount',11.13), i=405,i
from generate_series(1,405) i;
set local role authenticated;
do $$
declare a jsonb; cursor_value jsonb; ids text[]:='{}'; n int:=0;
begin
  begin
    perform public.clinic_extra_revenues_v1();
    raise exception 'expired session accepted';
  exception when sqlstate 'PT401' then null;
  end;
  perform set_config('test.session','valid',true);
  loop
    n:=n+1;
    a:=public.clinic_extra_revenues_v1(cursor_value);
    if n>3 or jsonb_array_length(a->'rows')>200 then raise exception 'invalid page'; end if;
    ids:=ids||array(select x->>'id' from jsonb_array_elements(a->'rows') x);
    cursor_value:=nullif(a->'next','null'::jsonb);
    exit when cursor_value is null;
  end loop;
  if n<>3 or cardinality(ids)<>403 or (select count(distinct x) from unnest(ids) x)<>403
    or ids && array['r402','r403','r404','r405'] then raise exception 'incorrect scope or pagination'; end if;
end $$;
reset role;
create or replace function app_private.my_tenant() returns uuid language sql as $$ select '00000000-0000-0000-0000-000000000001'::uuid $$;
set local role authenticated;
do $$ begin
  perform public.clinic_extra_revenues_v1();
  raise exception 'foreign tenant accepted';
exception when insufficient_privilege then null;
end $$;
rollback;
