-- Optimize scoped v3 without changing its wire contract or rank keys.
-- No schema/index DDL, data mutation, result cap, or RLS change.
begin;
set local lock_timeout='5s';
CREATE OR REPLACE FUNCTION public.search_patients_scoped_v3(p_q text, p_after_bucket integer DEFAULT NULL::integer, p_after_key text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 20, p_clinic text DEFAULT NULL, p_allowed_clinics text[] DEFAULT NULL)
 RETURNS TABLE(id text, name text, file_code text, clinic_id text, bucket integer, sort_key text)
 LANGUAGE plpgsql
 SECURITY DEFINER
 STABLE
 SET search_path TO ''
AS $function$
declare
  v_tenant   uuid := app_private.my_tenant();
  v_trimmed  text := btrim(coalesce(p_q, ''));
  v_qlen     integer := char_length(v_trimmed);
  v_nq       text := public.norm_name(p_q);
  v_dq       text := public.norm_phone(p_q);
  v_cq       text := upper(v_trimmed);
  v_nq_esc   text;
  v_dq_esc   text;
  v_cq_esc   text;
  v_is_phone boolean;
  v_lim      integer := greatest(1, least(coalesce(p_limit, 20), 50));
  v_hi_c     text;
  v_terms    text[];
  v_anchor_esc text;
  v_cl text[] := app_private.my_clinics();
  v_selected text := nullif(btrim(p_clinic),'');
  v_hit record;
  v_proven_clinic text;
  v_emitted integer := 0;
begin
  if auth.uid() is null or v_tenant is null or v_qlen < 2 then
    return;
  end if;

  if p_allowed_clinics is not null then
    v_cl := array(select distinct a from unnest(p_allowed_clinics) a
      where a is not null and a <> '' and (v_cl is null or a = any(v_cl)));
  end if;
  if v_selected is not null then
    if v_cl is not null and not (v_selected = any(v_cl)) then return; end if;
    v_cl := array[v_selected];
  end if;
  if v_cl is not null and cardinality(v_cl) = 0 then return; end if;
  if (p_after_bucket is null) <> (p_after_key is null)
     or (p_after_bucket is null) <> (p_after_id is null)
     or (p_after_bucket is not null and (p_after_bucket not between 0 and 3 or p_after_id = '')) then
    raise exception 'invalid_patient_search_cursor' using errcode='22023';
  end if;

  v_nq_esc   := replace(replace(replace(v_nq, '\', '\\'), '%', '\%'), '_', '\_');
  v_dq_esc   := replace(replace(replace(v_dq, '\', '\\'), '%', '\%'), '_', '\_');
  v_cq_esc   := replace(replace(replace(v_cq, '\', '\\'), '%', '\%'), '_', '\_');
  v_is_phone := (v_trimmed ~ '^[0-9٠-٩۰-۹ +()./-]+$') and char_length(v_dq) >= 3;
  v_hi_c     := v_cq || chr(1114111);
  v_terms := string_to_array(v_nq, ' ');
  -- One literal, longest query token provides an indexed candidate predicate.
  -- Array containment then checks every token regardless of word order.
  select replace(replace(replace(term, '\', '\\'), '%', '\%'), '_', '\_')
    into v_anchor_esc
    from unnest(v_terms) term
   order by char_length(term) desc, term collate "C" limit 1;

  for v_hit in
  with candidates as materialized (
    -- Index-eligible superset of every original ranking branch. Compute the
    -- expensive Arabic normalization once per candidate, not per bucket.
    -- Phone-only, file prefix and fuzzy candidates are still included.
    select s.id as h_id,coalesce(s.payload->>'name','') as h_name,
      coalesce(s.payload->>'file_code','') as h_fc,s.clinic_id as h_home,
      public.norm_name(s.payload->>'name') as nn,
      public.norm_phone(s.payload->>'phone') as np,
      upper(btrim(coalesce(s.payload->>'file_code',''))) as fc
    from public.sync_rows s
    where s.user_id=v_tenant and s.entity='patients' and not s._deleted
      and (
        (v_nq<>'' and public.norm_name(s.payload->>'name') like '%'||v_nq_esc||'%' escape '\')
        or (cardinality(v_terms)>1 and public.norm_name(s.payload->>'name') like '%'||v_anchor_esc||'%' escape '\')
        or (v_is_phone and public.norm_phone(s.payload->>'phone') like '%'||v_dq_esc||'%' escape '\')
        or (v_cq<>'' and upper(btrim(coalesce(s.payload->>'file_code',''))) collate "C" like v_cq_esc||'%' escape '\')
        or (char_length(v_nq)>=3 and public.norm_name(s.payload->>'name') operator(extensions.%) v_nq)
      )
  ), flags as materialized (
    select c.*,
      ((v_nq<>'' and c.nn=v_nq) or (v_is_phone and c.np=v_dq) or (v_cq<>'' and c.fc collate "C"=v_cq)) as exact_match,
      (v_cq<>'' and c.fc collate "C" like v_cq_esc||'%' escape '\') as file_prefix,
      (c.fc collate "C" ~>=~ v_cq and c.fc collate "C" ~<=~ v_hi_c) as file_in_range,
      (v_nq<>'' and c.nn like v_nq_esc||'%' escape '\') as name_start,
      (v_nq<>'' and (c.nn like v_nq_esc||'%' escape '\' or ' '||c.nn like '% '||v_nq_esc||'%' escape '\')) as name_prefix,
      (v_nq<>'' and c.nn like '%'||v_nq_esc||'%' escape '\') as name_contains,
      (cardinality(v_terms)>1 and c.nn like '%'||v_anchor_esc||'%' escape '\' and string_to_array(c.nn,' ') @> v_terms) as token_match,
      (v_is_phone and c.np like '%'||v_dq_esc||'%' escape '\') as phone_contains,
      case when char_length(v_nq)>=3 then extensions.similarity(c.nn,v_nq) else 0 end as sim,
      (char_length(v_nq)>=3 and c.nn operator(extensions.%) v_nq) as fuzzy_match
    from candidates c
  ), classified as materialized (
    select f.*,case
      when f.exact_match then 0
      when f.file_prefix and f.file_in_range then 1
      when f.name_contains and f.name_prefix and not f.file_prefix then 1
      when (f.name_contains or f.token_match or f.phone_contains)
           and not (f.file_prefix or f.name_prefix) then 2
      when f.fuzzy_match and f.sim>=0.3
           and not (f.name_contains or f.token_match or f.phone_contains or f.file_prefix) then 3
      end as r_bucket
    from flags f
  ), ranked as materialized (
    select r.h_id,r.h_name,r.h_fc,r.h_home,r.r_bucket,
      case r.r_bucket
        when 0 then r.nn
        when 1 then (case when r.file_prefix or r.name_start then '0:' else '1:' end)||r.nn
        when 2 then (case when r.token_match then '0:' else '1:' end)||r.nn
        when 3 then lpad((1000000-least(1000000,greatest(0,round(r.sim*1000000)::int)))::text,7,'0')||':'||r.nn
      end as r_sort_key
    from classified r
    where r.r_bucket is not null
  )
  select r.* from ranked r
  where p_after_bucket is null
    or (r.r_bucket,r.r_sort_key collate "C",r.h_id collate "C")
        >(p_after_bucket,p_after_key collate "C",p_after_id collate "C")
  order by r.r_bucket,r.r_sort_key collate "C",r.h_id collate "C"
  loop
    -- Iterate rank order without a raw candidate cap. Only a clinic/registry
    -- authorized identity spends the page budget. This avoids proving remote
    -- scope on thousands of worse-ranked hits but still traverses past every
    -- denied candidate when necessary (no hidden-prefix starvation).
    if exists (
      select 1 from public.sync_rows s
      where s.user_id=v_tenant and s.entity='patients' and s.id=v_hit.h_id
        and not s._deleted
        and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
    ) then
      v_proven_clinic := app_private.patient_search_live_clinic_v3(
        v_tenant,v_hit.h_id,v_hit.h_home,v_cl);
      if v_proven_clinic is not null then
        id := v_hit.h_id;
        name := v_hit.h_name;
        file_code := v_hit.h_fc;
        clinic_id := v_proven_clinic;
        bucket := v_hit.r_bucket;
        sort_key := v_hit.r_sort_key;
        return next;
        v_emitted := v_emitted + 1;
        exit when v_emitted >= v_lim;
      end if;
    end if;
  end loop;
  return;
end
$function$;
revoke all on function public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[]) from public,anon;
grant execute on function public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[]) to authenticated;
notify pgrst,'reload schema';
commit;
