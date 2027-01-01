-- Isolation, stated independently of the implementation: every row a clinic
-- account can read is checked against the plain rule on the stored tables.
\set ON_ERROR_STOP 1
\pset format unaligned
\pset tuples_only on
begin;
create temp table seen(u int, src text, entity text, id text, uid uuid, payload jsonb);
grant all on seen to public;
create temp table who(u int, tenant uuid, cl text[], rec boolean, fin boolean);
insert into who values (2,t_uid(1),'{C03}',false,false),(3,t_uid(1),'{C03}',true,true),(4,t_uid(1),'{C03,C04}',true,false),
 (5,t_uid(1),'{C03}',false,true),(7,null,'{}',false,false),(8,t_uid(1),'{}',true,true),(12,t_uid(11),'{C03}',true,true);
grant select on who to public;
do $$ declare w who; r jsonb; nx jsonb; pt bigint; ps bigint; k int; begin
  for w in select * from who loop
    perform t_as(w.u); set local role authenticated;
    insert into seen select w.u,'view',m.entity,m.id,m.user_id,m.payload from public.member_sync_rows m;
    insert into seen select w.u,'tail',m.entity,m.id,m.user_id,m.payload from public.pull_tail(2000) m;
    insert into seen select w.u,'active',m.entity,m.id,m.user_id,m.payload from public.list_active_patients(36,null,500) m;
    nx := '{"phase":0}'; k := 0;
    while nx is not null and nx <> 'null'::jsonb and k < 400 loop
      r := public.bootstrap_window((now()-interval '3 years')::date,(nx->>'phase')::int,nx->>'a',nx->>'b',9000000000,1000);
      insert into seen select w.u,'bootstrap',x->>'entity',x->>'id',(x->>'user_id')::uuid,x->'payload' from jsonb_array_elements(r->'rows') x;
      nx := r->'next'; k := k+1; end loop;
    pt := null; ps := 0;
    loop r := public.pull_changes_v2(0,pt,ps,9000000000,2000); exit when jsonb_array_length(r->'rows')=0;
      insert into seen select w.u,'pull',x->>'entity',x->>'id',(x->>'user_id')::uuid,x->'payload' from jsonb_array_elements(r->'rows') x;
      pt := (r->'rows'->-1->>'txid')::bigint; ps := (r->'rows'->-1->>'server_seq')::bigint; end loop;
    reset role;
  end loop;
end $$;
create function pg_temp.ok(c boolean, name text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %',name; end if; raise notice 'ok   %',name; end $$;
create temp view allowed as select w.u,s.entity,s.id from who w join sync_rows s on s.user_id=w.tenant where case
  when s.entity='settings' then s.id in ('app.config','cfg:s:centerName','cfg:s:setupStep','cfg:s:bookingSystem') or s.id like 'cfg:l:clinics:%' and s.payload->'value'->>'v'=any(w.cl)
  when s.id='app.config' or s.id like 'staff%' then false
  when s.entity in ('appointments','queue_patients') then s.clinic_id=any(w.cl)
  when s.entity in ('records','prosthetics') then s.clinic_id=any(w.cl) and (w.rec or w.fin)
  when s.entity in ('expenses','debts') then s.clinic_id=any(w.cl) and w.fin
  when s.entity='patients' then s.clinic_id=any(w.cl) or s.id in (select c.payload->>'patient_id' from sync_rows c where c.user_id=w.tenant and not c._deleted and c.clinic_id=any(w.cl)
    and (c.entity in ('appointments','queue_patients') or w.rec and c.entity in ('records','prosthetics') or w.fin and c.entity='debts'))
  else false end;
create temp table allow as select * from allowed; analyze allow; analyze seen;
do $$ declare s text; begin
  perform pg_temp.ok((select count(*) from seen)>3000,'there is something to check');
  foreach s in array array['view','tail','active','bootstrap','pull'] loop
    perform pg_temp.ok(not exists(select 1 from seen x where src=s and not exists(select 1 from allow a where (a.u,a.entity,a.id)=(x.u,x.entity,x.id))),s||': no row outside the account''s clinics and permissions');
  end loop;
  perform pg_temp.ok(not exists(select 1 from seen x join who w using(u) where x.uid is distinct from w.tenant),'no row of another tenant');
  foreach s in array array['view','pull'] loop
    perform pg_temp.ok(not exists(select 1 from allow a where not exists(select 1 from seen x where src=s and (a.u,a.entity,a.id)=(x.u,x.entity,x.id))),s||': nothing the account may see is missing');
  end loop;
  perform pg_temp.ok(not exists(select 1 from seen where u in (7)),'a revoked account reads nothing');
  perform pg_temp.ok(not exists(select 1 from seen where u=8 and entity<>'settings'),'an account without a clinic reads no clinic rows');
  perform pg_temp.ok(not exists(select 1 from seen where u in (2,4) and entity in ('patients','records','prosthetics','appointments','queue_patients') and payload::text ~ '"(amount|price|total_paid|labValue|cost)'),'no money fields without the finance permission');
  perform pg_temp.ok(not exists(select 1 from seen where u in (2,5) and payload ?| array['diagnosis','tooth']),'no clinical fields without the records permission');
end $$;
-- the same clinic name in another tenant, and writes
do $$ declare r jsonb; begin
  perform t_as(2); set local role authenticated;
  r := public.apply_changes('[{"op_id":"w1","entity":"appointments","id":"w1","hlc":"5","row":{"id":"w1","clinic":"C04","clinic_id":"C04"}},{"op_id":"w2","entity":"records","id":"w2","hlc":"5","row":{"id":"w2","clinic":"C03","clinic_id":"C03"}},{"op_id":"w3","entity":"appointments","id":"a2","action":"delete","hlc":"9","row":{"id":"a2"}}]');
  reset role;
  perform pg_temp.ok((select count(*) from jsonb_path_query(r,'$.**.rejected'))>=3 and not exists(select 1 from sync_rows where id in ('w1','w2')) and not (select _deleted from sync_rows where user_id=t_uid(1) and entity='appointments' and id='a2'),'writes outside the clinic, to records, and deletes are refused');
  begin set local role authenticated; perform 1 from public.sync_rows limit 1; reset role; raise exception 'raw table readable';
  exception when insufficient_privilege then reset role; end;
  perform pg_temp.ok(true,'the raw table stays closed');
end $$;
rollback;
