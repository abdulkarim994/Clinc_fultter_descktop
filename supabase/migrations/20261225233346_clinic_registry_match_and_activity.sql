-- Bounded visit-editor identity check. Preserve the same projected rows and
-- membership checks as search_patients_by_name. ID lookup is independent of rank.
set local lock_timeout = '3s';
create or replace function public.clinic_registry_match(p_name text, p_id text default null)
returns setof public.sync_rows language plpgsql stable security definer
set search_path = '' set plan_cache_mode = force_custom_plan as $$
declare
  t uuid := app_private.my_tenant();
  n text := public.norm_name(p_name);
begin
  if auth.uid() is null or t is null or coalesce(n,'') = '' then return; end if;
  if p_id is not null then
    return query select s.* from public.member_sync_rows s
      where s.user_id=t and s.entity='patients' and s.id=p_id and not s._deleted
        and public.norm_name(s.payload->>'name')=n limit 1;
    return;
  end if;
  -- Exact names only. A 51st result signals ambiguity to the client.
  if t=auth.uid() and app_private.my_clinics() is null then
    return query select s.* from public.sync_rows s
      where s.user_id=t and s.entity='patients' and not s._deleted
        and public.norm_name(s.payload->>'name') collate "C"=n collate "C"
      order by s.id collate "C" limit 51;
    return;
  end if;
  return query select s.* from public.member_sync_rows s
    where s.user_id=t and s.entity='patients' and not s._deleted
      and public.norm_name(s.payload->>'name')=n
    order by s.id collate "C" limit 51;
end $$;
revoke all on function public.clinic_registry_match(text,text) from public,anon;
grant execute on function public.clinic_registry_match(text,text) to authenticated;

-- Account-wide search must not infer the source clinic from clinic_ids[1].
-- Non-owners and delegated readers cannot use this owner history endpoint.
create or replace function public.clinic_activity_page(
  p_patient_id text,p_clinic_id text,p_after_txid bigint default null,p_after_id text default null)
returns table(item_key text,change_id bigint,visit_date text,description text,source_clinic text)
language plpgsql stable security definer set search_path='' set plan_cache_mode=force_custom_plan as $$
declare t uuid:=app_private.my_tenant();
begin
  if auth.uid() is null or auth.uid() is distinct from t or app_private.my_clinics() is not null
    or coalesce(btrim(p_patient_id),'')='' or (p_clinic_id is not null and btrim(p_clinic_id)='')
    or (p_after_id is null) <> (p_after_txid is null) then
    raise exception 'invalid activity scope' using errcode='42501';
  end if;
  return query
    select s.entity||':'||s.id, s.txid, coalesce(s.payload->>'date',''),
      case when s.entity='debts' then 'دين'
           when s.entity='appointments' then 'موعد'
           when s.entity='queue_patients' then 'دور انتظار'
           when s.payload->>'isDebtPayment' in ('true','1') then 'دفعة دين'
           else coalesce(nullif(s.payload->>'service',''),nullif(s.payload->>'type',''),
             case s.entity when 'records' then 'زيارة' else 'تركيبة' end) end,
      s.clinic_id
    from public.sync_rows s
    where s.user_id=t and (p_clinic_id is null or s.clinic_id=p_clinic_id)
      and s.entity in ('records','prosthetics','debts','appointments','queue_patients')
      and not s._deleted and nullif(btrim(s.payload->>'patient_id'),'')=p_patient_id
      and (p_after_txid is null or (s.txid,(s.entity||':'||s.id) collate "C") <
        (p_after_txid,p_after_id collate "C"))
    order by s.txid desc,(s.entity||':'||s.id) collate "C" desc limit 21;
end $$;
revoke all on function public.clinic_activity_page(text,text,bigint,text) from public,anon;
grant execute on function public.clinic_activity_page(text,text,bigint,text) to authenticated;
