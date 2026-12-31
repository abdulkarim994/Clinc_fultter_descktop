-- Server-owned original instant. Never restamp an UPDATE (including ON CONFLICT).
set local lock_timeout='3s';
create or replace function app_private.ledger_created_v8() returns trigger
language plpgsql security definer set search_path='' as $fn$
declare stamp text; zone_name text; at_time timestamptz; delta integer;
begin
 if new.entity not in ('expenses','records','prosthetics','debts') then return new; end if;
 new.payload:=coalesce(new.payload,'{}') - 'ledgerPending' - 'ledgerUtc' - 'ledgerOffset';
 if tg_op='UPDATE' then
   -- Old rows have no server receipt. Keep their original timestamp, even
   -- when it is absent. A later edit must not acquire today's timestamp.
   new.payload:=new.payload || jsonb_build_object('created_at',old.payload->'created_at');
   if old.payload->>'ledgerUtc' is not null then
     new.payload:=new.payload || jsonb_build_object('ledgerUtc',old.payload->'ledgerUtc',
        'ledgerOffset',old.payload->'ledgerOffset');
   end if;
   return new;
 end if;
 at_time:=clock_timestamp();
 select zone into zone_name from app_private.clinic_close_zones
 where tenant_id=new.user_id and clinic_key in ('*','c:'||coalesce(nullif(new.payload->>'clinic',''),new.clinic_id))
 order by (clinic_key='*') limit 1;
 zone_name:=coalesce(zone_name,'Africa/Tripoli');
 delta:=extract(epoch from ((at_time at time zone zone_name)-(at_time at time zone 'UTC')))/60;
 stamp:=to_char(at_time at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"');
 new.payload:=new.payload || jsonb_build_object('created_at',stamp,'ledgerUtc',stamp,'ledgerOffset',delta);
 return new;
end $fn$;
revoke all on function app_private.ledger_created_v8() from public,anon,authenticated;
create trigger ledger_created_v8 before insert or update on public.sync_rows
 for each row execute function app_private.ledger_created_v8();

-- A free booking has no directory key. Preserve legacy matching for older clients.
create or replace function app_private.patient_key_of(p_entity text, p_id text, p jsonb)
returns text language sql immutable set search_path='' as $fn$
 select case
 when p_entity in ('appointments','queue_patients') and p->>'freeBooking'='1' then null
 when p_entity='patients' then p_id
 when nullif(btrim(p->>'patient_id'),'') is not null then btrim(p->>'patient_id')
 when nullif(public.norm_name(coalesce(p->>'patient_name',p->>'name')),'') is not null
 then 'n:'||public.norm_name(coalesce(p->>'patient_name',p->>'name')) end
$fn$;

-- Extend only the existing validated acknowledgements, including replay. No
-- second lookup, no new RPC or access to any other tenant's rows.
do $patch$
declare src text:=pg_get_functiondef('clinic_rpc_v5.f1_apply_changes(jsonb)'::regprocedure);
begin
 if strpos(src,'returning server_seq, _hlc into v_fin_seq, v_fin_hlc;')=0 or
    strpos(src,'''applied'', did_apply')=0 or strpos(src,'''skipped'', true')=0 then
   raise exception 'Unknown apply_changes contract';
 end if;
 src:=replace(src,'returning server_seq, _hlc into v_fin_seq, v_fin_hlc;',
    'returning server_seq, _hlc, payload into v_fin_seq, v_fin_hlc, v_payload;');
 src:=replace(src,'''applied'', did_apply', $s$'applied', did_apply,
    'ledgerUtc', case when did_apply then v_payload->'ledgerUtc' else cur.payload->'ledgerUtc' end,
    'ledgerOffset', case when did_apply then v_payload->'ledgerOffset' else cur.payload->'ledgerOffset' end$s$);
 src:=replace(src,'''skipped'', true',$s$'skipped', true,
    'ledgerUtc', case when v_cur_found then cur.payload->'ledgerUtc' end,
    'ledgerOffset', case when v_cur_found then cur.payload->'ledgerOffset' end$s$);
 execute src;
end $patch$;
