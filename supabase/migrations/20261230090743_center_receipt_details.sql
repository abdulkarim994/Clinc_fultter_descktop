-- Extend the existing bounded, owner-authorized treasury projection only.
-- Do not return notes or turn an unlinked receipt into a patient reference.
do $$
declare
  src text := pg_get_functiondef('clinic_rpc_v5.f5_treasury_detail_page(text,text,text,text,integer)'::regprocedure);
  updated text;
begin
  if strpos(src,'''extraRevenuePatientName''')=0 then
    updated := replace(src,'''extraRevenueTypeId'',''incomeDate''',
      '''extraRevenueTypeId'',''extraRevenueScope'',''extraRevenuePatientName'',''extraRevenueKind'',''extraRevenueQuantity'',''extraRevenueUnitPrice'',''incomeDate''');
    if updated=src then raise exception 'Unexpected treasury projection'; end if;
    execute updated;
  end if;
end $$;
