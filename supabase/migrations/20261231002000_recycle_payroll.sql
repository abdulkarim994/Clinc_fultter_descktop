-- Tenant-only recycle journal. Closed group ids are small durable fences
-- against re-publication by offline devices. Never erase sync tombstones.
set local lock_timeout='3s';
create sequence if not exists app_private.bin_revision;
create table if not exists app_private.recycle_v7(
 actor uuid not null references auth.users(id) on delete cascade,
 group_id text not null,
 revision bigint not null default nextval('app_private.bin_revision'),
 deleted_at timestamptz not null default now(),
 manifest jsonb,
 state text not null check(state in ('open','purged','restored')),
 primary key(actor,group_id)
);
create index if not exists recycle_cursor on app_private.recycle_v7(actor,revision);
create table if not exists app_private.recycle_media_v7(
 actor uuid not null references auth.users(id) on delete cascade,
 group_id text not null, media_key text not null, part_no int not null,
 body bytea not null, staged_at timestamptz not null default now(),
 primary key(actor,group_id,media_key,part_no)
);
alter table app_private.recycle_v7 enable row level security;
alter table app_private.recycle_media_v7 enable row level security;
revoke all on app_private.recycle_v7,app_private.recycle_media_v7 from public, anon, authenticated;
revoke all on sequence app_private.bin_revision from public, anon, authenticated;

create or replace function clinic_rpc_v5.recycle_v7(request jsonb)
returns jsonb language plpgsql volatile security definer set search_path='' as $fn$
declare
 u uuid:=auth.uid(); a text:=request->>'action'; k text:=request->>'key';
 media text:=request->>'media'; n int:=coalesce((request->>'part')::int,0);
 data jsonb; item jsonb; m jsonb; entry app_private.recycle_v7%rowtype;
 current_row public.sync_rows%rowtype; response jsonb; ttl integer;
begin
 perform clinic_rpc_v5.require_session();
 if u is null or request->>'actor' is distinct from u::text
    or exists(select 1 from app_private.tenant_members where user_id=u)
    or not exists(select from auth.sessions where user_id=u and id::text=auth.jwt()->>'session_id' and (not_after is null or not_after>now())) then
   raise insufficient_privilege;
 end if;
 -- Serialize revisions so that a page cannot advance past an uncommitted write.
 perform pg_advisory_xact_lock(hashtextextended('trash/'||u,0));
 if a='changes' then
   select jsonb_agg(to_jsonb(t) order by revision) into response from (
     select group_id,revision,state,manifest from app_private.recycle_v7
      where actor=u and revision>coalesce((request->>'after')::bigint,0)
      order by revision limit 20) t;
   return coalesce(response,'[]'::jsonb);
 end if;
 if a='read' then
   select to_jsonb(encode(b.body,'base64')) into response from app_private.recycle_media_v7 b
    join app_private.recycle_v7 r using(actor,group_id)
    where b.actor=u and b.group_id=k and r.state='open' and b.media_key=media and b.part_no=n;
   return response;
 end if;
 if app_private.write_license_state() is distinct from 'ok' then raise insufficient_privilege; end if;
 if a='expire' then
   select case when (payload#>>'{value,v}') ~ '^[1-9][0-9]{0,3}$' then (payload#>>'{value,v}')::int end into ttl
    from public.sync_rows where user_id=u and entity='settings' and id='cfg:s:trashRetentionDays' and not _deleted;
   if ttl is not null then
     update app_private.recycle_v7 set manifest=null,state='purged',revision=nextval('app_private.bin_revision')
      where actor=u and state='open' and deleted_at<=now()-make_interval(days=>ttl);
   end if;
   delete from app_private.recycle_media_v7 b where actor=u and (
     exists(select from app_private.recycle_v7 r where r.actor=u and r.group_id=b.group_id and r.state<>'open')
     or (b.staged_at<now()-interval '1 day' and not exists(select from app_private.recycle_v7 r where r.actor=u and r.group_id=b.group_id)));
   return 'true';
 end if;
 if k is null or k not like 'local.trash.v1.%' or length(k)>200 then raise invalid_parameter_value; end if;
 select * into entry from app_private.recycle_v7 where actor=u and group_id=k for update;
 if entry.state in ('restored','purged') then return to_jsonb(entry.state); end if;
 if a='stage' then
   if entry.state is not null then return '"open"'; end if;
   if media is null or length(media)>200 or media not like 'local.trash.image.%' or n not between 0 and 1023
      or coalesce(length(request->>'data'),0) not between 1 and 400000 then raise invalid_parameter_value; end if;
   insert into app_private.recycle_media_v7(actor,group_id,media_key,part_no,body)
     values(u,k,media,n,decode(request->>'data','base64'))
     on conflict(actor,group_id,media_key,part_no) do update set body=excluded.body,staged_at=now();
   return 'true';
 end if;
 if a='publish' then
   if entry.state='open' then return '"open"'; end if;
   m:=request->'manifest';
   if jsonb_typeof(m->'items') is distinct from 'array' or jsonb_array_length(m->'items')=0 then raise invalid_parameter_value; end if;
 elsif a='restore' then
   if entry.state is null then raise exception 'missing_group'; end if;
   if jsonb_typeof(request->'ops') is distinct from 'array' then raise exception 'incomplete_group'; end if;
   m:=entry.manifest;
 elsif a='purge' then
   insert into app_private.recycle_v7(actor,group_id,state) values(u,k,'purged')
    on conflict(actor,group_id) do update set manifest=null,state='purged',revision=excluded.revision;
   delete from app_private.recycle_media_v7 where actor=u and group_id=k;
   return '"purged"';
 else raise invalid_parameter_value;
 end if;
 for item in select value from jsonb_array_elements(m->'items')
   union all select jsonb_build_object('table','settings','id',key,'version',value) from jsonb_each_text(coalesce(m->'plans','{}'))
 loop
   if nullif(item->>'id','') is null or nullif(item->>'version','') is null or item->>'table' is null or item->>'table' not in ('settings','records','patients','appointments','expenses','employees','debts','prosthetics','xrays') then raise invalid_parameter_value; end if;
   select * into current_row from public.sync_rows where user_id=u and entity=item->>'table' and id=item->>'id' for update;
   if not found and a='publish' then return '"waiting"'; end if;
   if found and (current_row._deleted is not true or current_row._hlc is distinct from item->>'version') then
     return '"changed"';
   end if;
   if item->>'table'='xrays' then
     if coalesce((item->>'parts')::int,0) not between 1 and 1024 or item->>'image' not like 'local.trash.image.%' then raise exception 'incomplete_media'; end if;
     if exists(
       select 1 from generate_series(0,(item->>'parts')::int-1) x
       where not exists(select from app_private.recycle_media_v7 where actor=u and group_id=k and media_key=item->>'image' and part_no=x)
     ) then raise exception 'incomplete_media'; end if;
   elsif a='restore' and not exists(select from jsonb_array_elements(request->'ops') op
      where op->>'entity'=item->>'table' and op#>>'{row,id}'=item->>'id' and op->>'action'='upsert') then
     raise exception 'incomplete_group';
   end if;
 end loop;
 if a='publish' then
   insert into app_private.recycle_v7(actor,group_id,state,manifest,deleted_at)
     values(u,k,'open',m,least(now(),to_timestamp((m->>'at')::numeric/1000)));
   return '"open"';
 end if;
 if (select count(*) from jsonb_array_elements(request->'ops') op where op->>'entity'='xrays' and op->>'action'='upsert') <>
    (select count(*) from jsonb_array_elements(m->'items') it where it->>'table'='xrays') then raise exception 'incomplete_images'; end if;
 -- A restore cannot smuggle unrelated financial operations into this group.
 -- Patient configuration is split over leaves, lists and map tombstones.
 for item in select value from jsonb_array_elements(request->'ops') loop
   if nullif(item#>>'{row,id}','') is null then raise exception 'unexpected_restore_op'; end if;
   if item->>'entity'='settings' and m->'config' <> '{}'::jsonb
      and item#>>'{row,id}' ~ '^cfg:[sl]:(patientMedical|treatmentPlans|_tombs)([.:]|$)' then
     continue;
   end if;
   if item->>'action' is distinct from 'upsert' then raise exception 'unexpected_restore_op'; end if;
   if item->>'entity'='settings' and item#>>'{row,id}' like 'tp:%' and (m->'plans') ? (item#>>'{row,id}') then
     continue;
   end if;
   if item->>'entity'='xrays' then
     if exists(select from public.sync_rows where user_id=u and entity='xrays' and id=item#>>'{row,id}') then
       raise exception 'image_collision';
     end if;
     continue;
   end if;
   if not exists(select from jsonb_array_elements(m->'items') x where x->>'table'=item->>'entity'
        and x->>'id'=item#>>'{row,id}') then raise exception 'unexpected_restore_op'; end if;
   if item->>'entity'='patients' and nullif(btrim(item#>>'{row,file_code}'),'') is not null and exists(
      select from public.sync_rows where user_id=u and entity='patients' and not _deleted
        and upper(btrim(payload->>'file_code'))=upper(btrim(item#>>'{row,file_code}'))
   ) then raise exception 'patient_file_in_use'; end if;
 end loop;
 if exists(select from jsonb_array_elements(request->'ops') op
     group by op->>'entity',op#>>'{row,id}' having count(*)>1) then raise exception 'duplicate_restore_op'; end if;
 -- Reuse the application's permission, money, HLC and operation-id gates.
 data:=public.apply_changes(request->'ops');
 if jsonb_array_length(data->'results') is distinct from jsonb_array_length(request->'ops') or
    exists(select from jsonb_array_elements(data->'results') ack where ack->>'applied' is distinct from 'true' or ack ? 'rejected')
    then raise exception 'restore_conflict'; end if;
 update app_private.recycle_v7 set manifest=null,state='restored',revision=nextval('app_private.bin_revision')
  where actor=u and group_id=k;
 delete from app_private.recycle_media_v7 where actor=u and group_id=k;
 return data;
end $fn$;
revoke all on function clinic_rpc_v5.recycle_v7(jsonb) from public, anon,service_role;
grant execute on function clinic_rpc_v5.recycle_v7(jsonb) to authenticated;
create or replace function public.recycle_v7(request jsonb) returns jsonb
 language sql volatile security invoker set search_path=''
 return clinic_rpc_v5.recycle_v7(request);
revoke all on function public.recycle_v7(jsonb) from public,anon,service_role;
grant execute on function public.recycle_v7(jsonb) to authenticated;

-- Two cashiers may submit a last withdrawal for the same salary. Serialize
-- the check per employee and compare numeric minor units on the server.
create or replace function app_private.check_payroll_v7() returns trigger
 language plpgsql security definer set search_path='' as $fn$
declare
 employee text:=new.payload->>'employee_id'; emp jsonb;
 mon date; joined date; months int:=1; carry boolean; overdraw boolean;
 wage numeric; drawn numeric; amount numeric;
begin
 if new._deleted or new.payload->>'category' is distinct from 'salary_withdrawal' or auth.uid() is null then return new; end if;
 if tg_op='UPDATE' and not old._deleted and old.payload->>'category'='salary_withdrawal'
    and old.payload->>'employee_id'=employee and old.payload->>'date'=new.payload->>'date'
    and old.payload->>'amount'=new.payload->>'amount' then return new; end if;
 -- INSERT ... ON CONFLICT fires the insert trigger before the update trigger.
 -- A metadata-only replay must still work for an employee since deactivated.
 if tg_op='INSERT' and exists(
   select from public.sync_rows oldrow where oldrow.user_id=new.user_id and oldrow.entity='expenses'
   and oldrow.id=new.id and not oldrow._deleted and oldrow.payload->>'category'='salary_withdrawal'
   and oldrow.payload->>'employee_id'=employee and oldrow.payload->>'date'=new.payload->>'date'
   and oldrow.payload->>'amount'=new.payload->>'amount'
 ) then return new; end if;
 if nullif(employee,'') is null then raise exception 'employee_unavailable'; end if;
 perform pg_advisory_xact_lock(hashtextextended(new.user_id||'/pay/'||employee,0));
 select payload into emp from public.sync_rows
   where user_id=new.user_id and entity='employees' and id=employee and not _deleted for share;
 if emp is null or emp->>'active' in ('0','false') then raise exception 'employee_unavailable'; end if;
 amount:=(new.payload->>'amount')::numeric;
 if amount is null or amount<=0 or round(amount,2)<>amount or new.payload->>'date' is null then raise check_violation; end if;
 select bool_or(id='cfg:s:salaryCarryover' and payload#>>'{value,v}'='true'),
        bool_or(id='cfg:s:salaryOverdraft' and payload#>>'{value,v}'='true')
 into carry,overdraw from public.sync_rows where user_id=new.user_id and entity='settings'
  and id in ('cfg:s:salaryOverdraft','cfg:s:salaryCarryover') and not _deleted;
 if overdraw then return new; end if;
 mon:=date_trunc('month',(new.payload->>'date')::date)::date;
 if carry and left(emp->>'created_at',7) ~ '^[0-9]{4}-[0-9]{2}$' then
   joined:=(left(emp->>'created_at',7)||'-01')::date;
   months:=greatest(1,12*(extract(year from mon)-extract(year from joined))+extract(month from mon)-extract(month from joined)+1);
 end if;
 wage:=coalesce((emp->>'base_salary')::numeric,0)*months;
 select coalesce(sum((payload->>'amount')::numeric),0) into drawn from public.sync_rows
  where user_id=new.user_id and entity='expenses' and not _deleted and id<>new.id
    and payload->>'category'='salary_withdrawal' and payload->>'employee_id'=employee
    and (coalesce(carry,false) or payload->>'date'>=mon::text) and payload->>'date'<(mon+interval '1 month')::date::text;
 if drawn+amount>wage then raise exception 'salary_limit'; end if;
 return new;
end $fn$;
revoke all on function app_private.check_payroll_v7() from public, anon, authenticated;
create trigger payroll_limit_v7 before insert or update on public.sync_rows
 for each row when (new.entity='expenses' and not new._deleted and new.payload->>'category'='salary_withdrawal')
 execute function app_private.check_payroll_v7();
