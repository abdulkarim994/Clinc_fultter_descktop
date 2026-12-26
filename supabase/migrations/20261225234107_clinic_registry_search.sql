-- Reuse the normalized expression indexes from 0110/0133b. Keep wire
-- buckets 0..3. A secondary key separates whole words from substrings.
set local lock_timeout='5s';
set local statement_timeout='5s';
-- Skip history-only keys before ranking or limiting the visit editor.
create or replace function public.clinic_registry_search(
 p_q text,p_after_bucket integer default null,p_after_key text default null,
 p_after_id text default null,p_limit integer default 20,p_clinic text default null)
returns table(id text,name text,file_code text,clinic_id text,bucket integer,sort_key text,registered boolean,last_activity text)
language plpgsql stable security definer
set search_path = pg_catalog, extensions, pg_temp
set plan_cache_mode = force_custom_plan
as $$
declare
 tenant uuid := app_private.my_tenant();
 q text := public.norm_name(regexp_replace(translate(p_q,'٠١٢٣٤٥٦٧٨٩۰۱۲۳۴۵۶۷۸۹','01234567890123456789'),'[[:space:]]+',' ','g'));
 digits text := public.norm_phone(p_q);
 phone_mode boolean := btrim(p_q) ~ '^[0-9٠-٩۰-۹ +()./-]+$' and length(digits)>=3;
 code text := lower(btrim(p_q));
 words text[] := string_to_array(q,' ');
 anchor text;
begin
 if tenant is null or auth.uid() is null or length(btrim(coalesce(p_q,''))) < 2
    or length(p_q)>200 or q='' then return; end if;
 select replace(replace(replace(w,'!','!!'),'%','!%'),'_','!_')
 into anchor from unnest(words) w order by length(w) desc limit 1;
 -- Members and delegated sessions keep the server's security-barrier
 -- projection. Never expose a raw payload outside the authenticated owner.
 if tenant is distinct from auth.uid() or app_private.my_clinics() is not null then
   return query select r.id,r.name,r.file_code,r.clinic_id,r.bucket,r.sort_key,true,''::text
   from public.search_patients_v2(p_q,p_after_bucket,p_after_key,p_after_id,p_limit) r;
   return;
 end if;
 return query
 with candidates as materialized (
   select s.id pid, coalesce(s.payload->>'name','') nm,
          coalesce(s.payload->>'file_code','') fc, coalesce(p_clinic,nullif(s.clinic_id,''),d.clinic_ids[1],'') cl,
          public.norm_name(s.payload->>'name') nn,
          case when phone_mode then public.norm_phone(s.payload->>'phone') end ph,
          true as registered, coalesce(d.last_activity,'') last_activity
   from public.sync_rows s
   left join app_private.patient_directory d on d.tenant_id=s.user_id and d.patient_key=s.id
   where (p_clinic is null or s.clinic_id=p_clinic or d.clinic_ids @> array[p_clinic])
     and s.user_id=tenant and s.entity='patients' and not s._deleted
     and (
       public.norm_name(s.payload->>'name') like '%'||anchor||'%' escape '!'
       or (q !~ '[0-9]' and length(q)>=3 and public.norm_name(s.payload->>'name') operator(extensions.%) q)
       or (phone_mode and public.norm_phone(s.payload->>'phone') like '%'||digits||'%')
       or lower(btrim(coalesce(s.payload->>'file_code',''))) like
          replace(replace(replace(code,'!','!!'),'%','!%'),'_','!_')||'%' escape '!'
     )
 ), ranked as materialized (
   select c.*,case
     when nn=q or ph=digits or lower(btrim(fc))=code then 0
     when starts_with(nn,q) or starts_with(lower(btrim(fc)),code) then 1
     when string_to_array(nn,' ') @> words then 2
     when strpos(ph,digits)>0 or not exists
        (select 1 from unnest(words) w where strpos(nn,w)=0) then 3
     when q !~ '[0-9]' and length(q)>=3 and extensions.similarity(nn,q)>=0.3 then 4
   end tier from candidates c
 ), keyed as (
   select r.*,case when tier=3 then 2 when tier=4 then 3 else tier end b,
     case tier when 2 then '0:' when 3 then '1:' when 4 then
       lpad((1000000-round(extensions.similarity(nn,q)*1000000)::int)::text,7,'0')||':'
       else '' end || nn k
   from ranked r where tier is not null
 )
 select a.pid,a.nm,a.fc,a.cl,a.b,a.k,a.registered,a.last_activity
 from keyed a
 where p_after_bucket is null or
   (a.b,a.k collate "C",a.pid collate "C") >
   (p_after_bucket,p_after_key collate "C",p_after_id collate "C")
 order by 5, a.k collate "C",a.pid collate "C"
 limit greatest(1,least(coalesce(p_limit,20),50));
end $$;
revoke all on function public.clinic_registry_search(text,integer,text,text,integer,text) from public,anon;
grant execute on function public.clinic_registry_search(text,integer,text,text,integer,text) to authenticated;
