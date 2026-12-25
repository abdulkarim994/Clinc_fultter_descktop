-- Additive, opt-in sparse pull. Legacy pull and bootstrap contracts stay intact.
-- A control cursor covers only settings/employees. A patient cursor covers only
-- the exact registered patient and exact-clinic linked child rows (including
-- tombstones). Neither cursor is a whole-account replication/compaction horizon.
-- Do NOT publish as a device_sync_state cursor. Clients must separately reconcile
-- legacy name-only links and access changes before enabling sparse mode.
create or replace function public.pull_sparse_scope_v1(
  p_lower bigint default 0,
  p_page_txid bigint default null,
  p_page_seq bigint default 0,
  p_upto bigint default null,
  p_limit integer default 500,
  p_patient_id text default null,
  p_clinic_id text default null
) returns jsonb
language plpgsql stable security invoker
set search_path = ''
as $function$
declare
  v_tenant uuid;
  v_now bigint := pg_catalog.pg_snapshot_xmin(pg_catalog.pg_current_snapshot())::text::bigint;
  v_safe bigint := coalesce(p_upto, v_now);
  v_rows jsonb;
  v_limit integer := least(greatest(coalesce(p_limit, 500), 1), 500);
begin
  if auth.uid() is null then
    raise exception 'sparse pull: not authenticated' using errcode = '28000';
  end if;
  v_tenant := app_private.my_tenant();
  if v_tenant is null then
    return jsonb_build_object('error','membership_revoked','rows','[]'::jsonb,'safe',0);
  end if;
  if (p_patient_id is null) <> (p_clinic_id is null)
     or (p_patient_id is not null and (btrim(p_patient_id) = '' or btrim(p_clinic_id) = ''
         or btrim(p_patient_id) <> p_patient_id or btrim(p_clinic_id) <> p_clinic_id))
     or p_lower is null or p_lower < 0 or v_safe < p_lower or v_safe > v_now
     or p_page_seq is null or p_page_seq < 0
     or (p_page_txid is not null and (p_page_txid < p_lower or p_page_txid >= v_safe))
  then
    raise exception 'sparse pull: invalid scope or position' using errcode = '22023';
  end if;

  -- member_sync_rows projects sensitive payload fields and checks current
  -- tenant, clinic and section permissions before any client receives a row.
  if p_patient_id is null then
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid,t.server_seq),'[]'::jsonb)
      into v_rows
      from (
        select s.* from public.member_sync_rows s
         where s.user_id = v_tenant and s.entity in ('settings','employees')
           and s.txid >= p_lower and s.txid < v_safe
           and (p_page_txid is null or (s.txid,s.server_seq) > (p_page_txid,p_page_seq))
         order by s.txid,s.server_seq limit v_limit
      ) t;
  else
    select coalesce(jsonb_agg(to_jsonb(t) order by t.txid,t.server_seq),'[]'::jsonb)
      into v_rows
      from (
        select s.* from public.member_sync_rows s
         where s.user_id = v_tenant
           and s.txid >= p_lower and s.txid < v_safe
           and (p_page_txid is null or (s.txid,s.server_seq) > (p_page_txid,p_page_seq))
           and ((s.entity = 'patients' and s.id = p_patient_id)
             or (s.entity in ('records','prosthetics','debts','appointments','xrays','queue_patients')
                 and s.clinic_id = p_clinic_id
                 and nullif(btrim(s.payload->>'patient_id'),'') = p_patient_id))
         order by s.txid,s.server_seq limit v_limit
      ) t;
  end if;
  return jsonb_build_object('rows',v_rows,'safe',v_safe);
end;
$function$;

revoke all on function public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text) from public, anon;
grant execute on function public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text) to authenticated;

comment on function public.pull_sparse_scope_v1(bigint,bigint,bigint,bigint,integer,text,text) is
'Opt-in scoped replication, exact patient+clinic or control settings/employees. Includes linked tombstones; does not advance global replication, archive or compaction coverage.';
