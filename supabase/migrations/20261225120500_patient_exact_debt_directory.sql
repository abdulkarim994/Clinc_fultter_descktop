-- Sparse-mode positive recorded debt filter. Exact registry IDs and live
-- authorized debt rows only. This is NOT a historical balance/completeness
-- claim: unidentified legacy or inconsistent debts are deliberately excluded.
begin;
set local lock_timeout='5s';

create or replace function public.list_patients_exact_debt_v1(
  p_clinic text default null,
  p_allowed_clinics text[] default null,
  p_after_name text default null,
  p_after_id text default null,
  p_limit integer default 20
)
returns table(id text,name text,file_code text,clinic_id text,sort_key text)
language plpgsql stable security definer set search_path=''
as $fn$
declare
  v_tenant uuid := app_private.my_tenant();
  v_cl text[] := app_private.my_clinics();
  v_selected text := nullif(btrim(p_clinic),'');
  v_limit integer := least(greatest(coalesce(p_limit,20),1),20);
begin
  if auth.uid() is null or v_tenant is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;
  if not app_private.member_has_permission('patients_records')
     or not app_private.member_has_permission('finance') then
    raise exception 'patient_debt_filter_forbidden' using errcode='42501';
  end if;
  if (p_after_name is null) <> (p_after_id is null)
     or (p_after_id is not null and p_after_id='') then
    raise exception 'invalid_patient_debt_cursor' using errcode='22023';
  end if;
  if p_allowed_clinics is not null then
    v_cl := array(select distinct a from unnest(p_allowed_clinics) a
      where a is not null and a<>'' and (v_cl is null or a=any(v_cl)));
  end if;
  if v_selected is not null then
    if v_cl is not null and not(v_selected=any(v_cl)) then return; end if;
    v_cl := array[v_selected];
  end if;
  if v_cl is not null and cardinality(v_cl)=0 then return; end if;

  -- Registry directory index provides deterministic normalized-name keyset.
  -- For each candidate registry identity, seek only its exact live debt keys
  -- (idx_sync_rows_live_patient_key / idx_sync_rows_legacy_diag_key).
  -- Choose one qualifying clinic deterministically, not a registry home that
  -- may be unrelated to the debt. No sums and no payloads leave the server.
  return query
  select s.id,s.payload->>'name',case when jsonb_typeof(s.payload->'file_code')='string' then s.payload->>'file_code' else '' end,
    qualifying.clinic,public.norm_name(s.payload->>'name')
  from public.sync_rows s
  cross join lateral (
    select d.clinic_id as clinic
    from public.sync_rows d
    cross join lateral (
      -- Same priority as recomputeDebts: total, totalAmount, total_amount.
      select app_private.patient_exact_cents(coalesce(
          nullif(d.payload->'total','null'::jsonb),
          nullif(d.payload->'totalAmount','null'::jsonb),
          d.payload->'total_amount')) gross,
        app_private.patient_exact_cents(d.payload->'paidAmount') paid,
        app_private.patient_exact_cents(d.payload->'remaining') remaining
    ) money
    cross join lateral (
      select coalesce(sum(app_private.patient_exact_cents(i->'amount')),0) paid,
        count(*) filter (where jsonb_typeof(i)<>'object'
          or app_private.patient_exact_cents(i->'amount') is null
          or app_private.patient_exact_cents(i->'amount') < 0) invalid
      from jsonb_array_elements(case when jsonb_typeof(d.payload->'installments')='array'
        then d.payload->'installments' else '[]'::jsonb end) i
      where not app_private.m_truthy(i->'_deleted')
    ) payments
    where d.user_id=v_tenant and d.entity='debts' and not d._deleted
      and nullif(btrim(d.payload->>'patient_id'),'')=s.id
      and nullif(btrim(d.clinic_id),'') is not null
      and (v_cl is null or d.clinic_id=any(v_cl))
      and app_private.can_see_row(d.entity,d.id,d.clinic_id,d.payload)
      -- recomputeDebts treats <= one cent as paid. All known active
      -- installments must agree with paidAmount; absent history with a
      -- nonzero paid balance is unverified rather than silently inferred.
      and money.gross>=0 and money.paid>=0 and money.remaining>1
      and money.gross-money.paid=money.remaining
      and (jsonb_typeof(d.payload->'installments')='array'
        or (d.payload->'installments' is null and money.paid=0))
      and payments.invalid=0 and payments.paid=money.paid
      and (nullif(btrim(d.payload->>'status'),'') is null
        or d.payload->>'status'=case when money.paid>1 then 'partial' else 'unpaid' end)
    order by d.clinic_id collate "C" limit 1
  ) qualifying
  where s.user_id=v_tenant and s.entity='patients' and not s._deleted
    and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
    and jsonb_typeof(s.payload->'name')='string'
    and public.norm_name(s.payload->>'name')<>''
    and (p_after_id is null or (public.norm_name(s.payload->>'name') collate "C",s.id collate "C")
      >(p_after_name collate "C",p_after_id collate "C"))
  order by public.norm_name(s.payload->>'name') collate "C",s.id collate "C"
  limit v_limit;
end
$fn$;
revoke all on function public.list_patients_exact_debt_v1(text,text[],text,text,integer) from public,anon;
grant execute on function public.list_patients_exact_debt_v1(text,text[],text,text,integer) to authenticated;
comment on function public.list_patients_exact_debt_v1(text,text[],text,text,integer) is
'Thin exact-ID directory of patients with a live authorized debt row whose recorded cents are positive and internally consistent. Excludes unlinked legacy and inconsistent amounts; no completeness or final balance claim.';
notify pgrst,'reload schema';
commit;
