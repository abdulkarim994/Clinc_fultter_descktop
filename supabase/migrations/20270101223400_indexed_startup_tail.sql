-- Preserve the session gate and the exact visibility/projection rules of
-- member_sync_rows. A global sort above its security barrier used to project
-- the entire tenant before selecting the last 1,500 changes.
set local lock_timeout='2s';
create or replace function clinic_rpc_v5.f1_pull_tail(p_count integer)
returns setof public.sync_rows
language plpgsql stable security definer set search_path='' set plan_cache_mode='force_custom_plan' as $$
declare
  tenant uuid:=app_private.my_tenant();
  clinics text[]:=app_private.my_clinics();
  n integer:=least(greatest(coalesce(p_count,1000),1),2000);
begin
  if tenant is null or not app_private.client_session_v5() then return; end if;
  if clinics is null then
    -- idx_sync_rows_user_txid_seq can stop at the limit, including tombstones.
    return query
    select s.user_id,s.entity,s.id,coalesce(s.payload,'{}'::jsonb),s.clinic_id,
           s._hlc,s._deleted,s._origin,s.server_seq,s.updated_at,s.txid
    from public.sync_rows s where s.user_id=tenant
    order by s.txid desc,s.server_seq desc limit n;
    return;
  end if;
  return query
  with candidates as materialized (
    (select s.* from public.sync_rows s
     where s.user_id=tenant and s.entity in ('settings','patients')
       and case when s.entity in ('settings','patients') then
         app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload) else false end
     order by s.txid desc,s.server_seq desc limit n)
    union all
    (select s.* from public.sync_rows s
     where s.user_id=tenant and s.clinic_id=any(clinics)
       and s.entity not in ('settings','patients')
       and case when s.clinic_id=any(clinics) and s.entity not in ('settings','patients')
         then app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload) else false end
     order by s.txid desc,s.server_seq desc limit n)
  ), visible as materialized (
    select c.* from candidates c
     order by c.txid desc,c.server_seq desc limit n
  )
  select v.user_id,v.entity,v.id,app_private.project_member_payload(v.entity,v.id,v.payload),
         v.clinic_id,v._hlc,v._deleted,v._origin,v.server_seq,v.updated_at,v.txid
    from visible v order by v.txid desc,v.server_seq desc;
end $$;
