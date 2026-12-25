-- Optimize the default v2 search, preserving the existing member_sync_rows
-- security barrier, projected payload, home clinic, opaque rank and keyset.
-- No raw table source, new scope semantics, index DDL, or clinical data writes.
begin;
set local lock_timeout='5s';
CREATE OR REPLACE FUNCTION public.search_patients_v2(p_q text, p_after_bucket integer DEFAULT NULL::integer, p_after_key text DEFAULT NULL::text, p_after_id text DEFAULT NULL::text, p_limit integer DEFAULT 20)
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
begin
  if v_tenant is null or v_qlen < 2 then
    return;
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

  return query
  with candidates as materialized (
    -- Superset of every original ranking branch, through the existing
    -- security-barrier member projection. Compute the
    -- expensive Arabic normalization once per candidate, not per bucket.
    -- Phone-only, file prefix and fuzzy candidates are still included.
    select s.id as h_id,coalesce(s.payload->>'name','') as h_name,
      coalesce(s.payload->>'file_code','') as h_fc,coalesce(s.clinic_id::text,'') as h_home,
      public.norm_name(s.payload->>'name') as nn,
      public.norm_phone(s.payload->>'phone') as np,
      upper(btrim(coalesce(s.payload->>'file_code',''))) as fc
    from public.member_sync_rows s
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
  select r.h_id,r.h_name,r.h_fc,r.h_home,r.r_bucket,r.r_sort_key from ranked r
  where p_after_bucket is null
    or (r.r_bucket,r.r_sort_key collate "C",r.h_id collate "C")
        >(p_after_bucket,p_after_key collate "C",p_after_id collate "C")
  order by r.r_bucket,r.r_sort_key collate "C",r.h_id collate "C"
  limit v_lim;
end
$function$;
revoke all on function public.search_patients_v2(text,integer,text,text,integer) from public,anon;
grant execute on function public.search_patients_v2(text,integer,text,text,integer) to authenticated;
notify pgrst,'reload schema';
commit;
