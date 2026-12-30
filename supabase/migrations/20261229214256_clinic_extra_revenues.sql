-- One ledger, one sync key and one monthly contribution per receipt.
-- The existing partial index idx_sync_rows_analysis_income_scope orders
-- (tenant, incomeDate, id). NULL dates in legacy receipts are paged last.
set local lock_timeout='3s';
create or replace function clinic_rpc_v5.revenue_page(p_after jsonb)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  tenant uuid := app_private.my_tenant();
  cursor_day text := p_after->>'day';
  cursor_id text := p_after->>'id';
  result jsonb;
begin
  perform clinic_rpc_v5.require_session();
  if auth.uid() is null or tenant is distinct from auth.uid()
      or app_private.my_clinics() is not null then
    raise exception 'owner_required' using errcode='42501';
  end if;
  perform app_private.require_finance();
  if p_after is not null and (coalesce(cursor_id,'')='' or not p_after ? 'day') then
    raise exception 'invalid_cursor' using errcode='22023';
  end if;
  with batch as materialized (
    select s.id, s.payload->>'incomeDate' as day, s.server_seq, s.txid, s._hlc,
           s.clinic_id, s._origin, s.payload
    from public.sync_rows s
    where s.user_id=tenant and not s._deleted and s.entity='records'
      and s.payload->'isAnalysis' in ('true'::jsonb,'1'::jsonb,'"1"'::jsonb,'"true"'::jsonb)
      and (p_after is null or
        (s.payload->>'incomeDate' is null and (cursor_day is not null or s.id>cursor_id)) or
        ((s.payload->>'incomeDate') collate "C",s.id) > (cursor_day collate "C",cursor_id))
    order by (s.payload->>'incomeDate') collate "C", s.id
    limit 200
  )
  select jsonb_build_object('tenant',tenant,'version',1,
    'rows',coalesce(jsonb_agg((to_jsonb(b)-'day') || jsonb_build_object('entity','records','_deleted',false)
      order by b.day collate "C",b.id),'[]'::jsonb),
    'next',case when count(*)=200 then (
       select jsonb_build_object('day',day,'id',id) from batch
       order by day collate "C" desc,id desc limit 1) end)
  into result from batch b;
  return result;
end $$;
revoke all on function clinic_rpc_v5.revenue_page(jsonb) from public,anon;
grant execute on function clinic_rpc_v5.revenue_page(jsonb) to authenticated;
create or replace function public.clinic_extra_revenues_v1(p_after jsonb default null)
returns jsonb language sql stable security invoker set search_path=''
begin atomic
  select clinic_rpc_v5.revenue_page(p_after);
end;
revoke all on function public.clinic_extra_revenues_v1(jsonb) from public,anon;
grant execute on function public.clinic_extra_revenues_v1(jsonb) to authenticated;

-- Preserve the deployed owner/session guards and the bounded detail query.
-- Only extend its allowed projection, without exposing notes or internal metadata.
do $$
declare
  src text := pg_get_functiondef('clinic_rpc_v5.f5_treasury_detail_page(text,text,text,text,integer)'::regprocedure);
  updated text;
begin
  if strpos(src,'''extraRevenueTypeId''')=0 then
    updated := replace(src,'''amount'',''isAnalysis'',''incomeDate''',
      '''amount'',''isAnalysis'',''analysisName'',''extraRevenueTypeId'',''incomeDate''');
    if updated=src then raise exception 'Unexpected treasury projection'; end if;
    execute updated;
  end if;
end $$;
