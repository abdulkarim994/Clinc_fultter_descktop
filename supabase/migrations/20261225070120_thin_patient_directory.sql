-- Thin live registry page. Existing 0148 directory accumulates historical clinic
-- links and may not be backfilled; never use those stale links as authorization.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

create index if not exists idx_sync_rows_live_patient_directory_name
  on public.sync_rows (user_id, (public.norm_name(payload->>'name') collate "C"), (id collate "C"))
  where entity = 'patients' and not _deleted;

create or replace function public.list_thin_patients_v1(
  p_clinic text default null, p_allowed_clinics text[] default null,
  p_after_name text default null, p_after_id text default null,
  p_limit integer default 20
)
returns table(id text, name text, file_code text, clinic_id text, sort_key text)
language plpgsql stable security definer set search_path = ''
as $$
declare v_tenant uuid := app_private.my_tenant();
        v_cl text[] := app_private.my_clinics();
        v_limit integer := greatest(1,least(coalesce(p_limit,20),20));
begin
  if v_tenant is null or auth.uid() is null then return; end if;
  if p_allowed_clinics is not null then
    v_cl := case when v_cl is null then p_allowed_clinics else
      array(select a from unnest(v_cl) a where a = any(p_allowed_clinics)) end;
  end if;
  if p_clinic is not null then
    if v_cl is not null and not p_clinic = any(v_cl) then return; end if;
    v_cl := array[p_clinic];
  end if;
  return query
  select s.id, coalesce(s.payload->>'name',''), coalesce(s.payload->>'file_code',''),
         coalesce(c.clinic,''), public.norm_name(s.payload->>'name')
    from public.sync_rows s
    cross join lateral (
      select case when v_cl is null or s.clinic_id = any(v_cl) then s.clinic_id
        else (select h.clinic_id from public.sync_rows h
          where h.user_id = v_tenant and not h._deleted
            and h.payload->>'patient_id' = s.id and h.clinic_id = any(v_cl)
            and h.entity in ('records','prosthetics','debts','appointments','queue_patients')
            and app_private.can_see_row(h.entity,h.id,h.clinic_id,h.payload)
          order by h.clinic_id collate "C" limit 1) end as clinic
    ) c
   where s.user_id = v_tenant and s.entity = 'patients' and not s._deleted
     and public.norm_name(s.payload->>'name') <> ''
     and (p_after_id is null or (public.norm_name(s.payload->>'name') collate "C",s.id collate "C")
          > (p_after_name collate "C",p_after_id collate "C"))
     and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
     and (v_cl is null or c.clinic = any(v_cl))
   order by public.norm_name(s.payload->>'name') collate "C", s.id collate "C"
   limit v_limit;
end;
$$;
revoke all on function public.list_thin_patients_v1(text,text[],text,text,integer) from public,anon;
grant execute on function public.list_thin_patients_v1(text,text[],text,text,integer) to authenticated;
notify pgrst,'reload schema';
commit;
