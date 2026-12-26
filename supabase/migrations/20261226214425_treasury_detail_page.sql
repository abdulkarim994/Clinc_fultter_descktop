-- Read-only companion to treasury_month_summary. The owner may request one
-- ledger and one month. No change cursors, coverage markers or patient blobs.
create or replace function public.treasury_detail_page(
  p_month text, p_section text, p_after_entity text default null,
  p_after_id text default null, p_limit integer default 200
) returns jsonb
language plpgsql stable security definer set search_path = ''
as $fn$
declare
  tenant uuid := app_private.my_tenant();
  lim integer := least(200, greatest(1, coalesce(p_limit,200)));
  result jsonb;
  fields constant text[] := array[
    'date','name','patient_name','patient_id','clinic','service','payment',
    'amount','isAnalysis','incomeDate','isDebt','isPros','isDebtPayment','debtId',
    '_fullAmount','_docAmount','_labAmount','total','labName','labValue',
    'doctorShare','clinicShare','prosType','prosUnits','title','category'
  ];
begin
  if auth.uid() is null or tenant is distinct from auth.uid()
     or app_private.my_clinics() is not null then
    raise exception 'treasury_owner_scope_required' using errcode='42501';
  end if;
  perform app_private.require_finance();
  if p_month is null or p_month !~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
     or p_section is null or not (p_section in ('exp','anal') or
       (left(p_section,2)='c:' and btrim(substr(p_section,3)) <> ''))
     or (p_after_entity is null) <> (p_after_id is null) then
    raise exception 'invalid_treasury_scope' using errcode='22023';
  end if;
  with candidates as (
    select s.entity,s.id,s.payload p
    from public.sync_rows s
    where s.user_id=tenant and not s._deleted
      and s.entity=any(case p_section when 'exp' then array['expenses']
        when 'anal' then array['records'] else array['records','prosthetics'] end)
      and substr(s.payload->>'date',1,7)=p_month
      and (s.entity,s.id) > (coalesce(p_after_entity,''), coalesce(p_after_id,''))
      and case p_section
        when 'exp' then true
        when 'anal' then s.payload->'isAnalysis' in ('true','1','"1"','"true"')
          and (coalesce(btrim(s.payload->>'incomeDate'),'')='' or s.payload->>'incomeDate'='null')
        else s.payload->>'clinic'=substr(p_section,3)
      end
    union all
    select s.entity,s.id,s.payload
    from public.sync_rows s
    where p_section='anal' and s.user_id=tenant and s.entity='records' and not s._deleted
      and substr(s.payload->>'incomeDate',1,7)=p_month
      and s.payload->'isAnalysis' in ('true','1','"1"','"true"')
      and (s.entity,s.id) > (coalesce(p_after_entity,''), coalesce(p_after_id,''))
  ), batch as materialized (
    select entity,id,p from candidates order by entity,id limit lim
  ), links as materialized (
    select d.id,d.payload p from public.sync_rows d
    where left(p_section,2)='c:' and d.user_id=tenant and d.entity='debts' and not d._deleted
      and d.id in (select p->>'debtId' from batch where entity='records' and p->>'debtId' <> '')
    union
    select d.id,d.payload from public.sync_rows d
    where d.user_id=tenant and d.entity='debts' and not d._deleted
      and d.payload->>'prostheticId' in (select id from batch where entity='prosthetics')
  ), origins as (
    select s.id,s.payload p from public.sync_rows s
    where s.user_id=tenant and s.entity='prosthetics' and not s._deleted
      and s.id in (select p->>'prostheticId' from links where p->>'prostheticId'<>'')
  )
  select jsonb_build_object('actor',tenant,'month',p_month,'section',p_section,
    'rows',coalesce((select jsonb_agg(jsonb_build_object('entity',entity,'id',id,
      'data',coalesce((select jsonb_object_agg(k,v) from jsonb_each(p) e(k,v)
        where k=any(fields)), '{}'::jsonb)) order by entity,id) from batch),'[]'::jsonb),
    'debts',coalesce((select jsonb_agg(jsonb_build_object(
      'id',id,'date',p->'date','type',p->'type','service',p->'service',
      'prostheticId',p->'prostheticId','patient_id',p->'patient_id',
      'remaining',p->'remaining','paidAmount',p->'paidAmount','status',p->'status',
      'installments',(select jsonb_agg(jsonb_build_object('date',i->'date','amount',i->'amount'))
        from jsonb_array_elements(case when jsonb_typeof(p->'installments')='array'
          then p->'installments' else '[]'::jsonb end) i)
    ) order by id) from links),'[]'::jsonb),
    'origins',coalesce((select jsonb_agg(jsonb_build_object('id',id,'labName',p->'labName',
      'prosUnits',p->'prosUnits','prosType',p->'prosType','patient_id',p->'patient_id'))
      from origins),'[]'::jsonb)) into result;
  return result;
end
$fn$;
revoke all on function public.treasury_detail_page(text,text,text,text,integer)
  from public, anon, authenticated;
grant execute on function public.treasury_detail_page(text,text,text,text,integer)
  to authenticated;
notify pgrst, 'reload schema';
