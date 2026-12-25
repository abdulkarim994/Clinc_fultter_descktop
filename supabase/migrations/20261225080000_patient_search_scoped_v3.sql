-- New optional scoped ranked RPC. v2 remains untouched for older clients.
-- Scope is proven from live exact-ID row links before EACH ranking bucket limit.
-- No name-based association, local history dependency, writes, or payload output.
begin;
set local lock_timeout = '5s';

-- Private helper called only inside the authenticated scoped RPC. The caller
-- already intersects v_cl with live membership and verifies registry visibility.
create or replace function app_private.patient_search_live_clinic_v3(
  p_tenant uuid,p_id text,p_home text,p_clinics text[])
returns text language sql stable security invoker set search_path = ''
as $$
  select case when p_clinics is null and nullif(btrim(p_home),'') is not null then p_home
    when p_home = any(p_clinics) then p_home
    else coalesce((
      select h.clinic_id from public.sync_rows h
      where h.user_id=p_tenant and not h._deleted
        and h.payload->>'patient_id'=p_id
        and nullif(btrim(h.clinic_id),'') is not null
        and (p_clinics is null or h.clinic_id=any(p_clinics))
        and h.entity in ('records','prosthetics','debts','appointments','queue_patients')
        and app_private.can_see_row(h.entity,h.id,h.clinic_id,h.payload)
      order by h.clinic_id collate "C" limit 1),
      case when p_clinics is null then '' end)
  end;
$$;
revoke all on function app_private.patient_search_live_clinic_v3(uuid,text,text,text[]) from public,anon,authenticated;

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

  return query
  with
  exact_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      c.clinic                                  as h_clinic,
      0                                          as r_bucket,
      public.norm_name(s.payload ->> 'name')     as r_sort_key
    from public.sync_rows s
    cross join lateral (
      select app_private.patient_search_live_clinic_v3(v_tenant,s.id,s.clinic_id,v_cl) as clinic
    ) c
    where (p_after_bucket is null or p_after_bucket <= 0)
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
      and c.clinic is not null
      and (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') = v_nq)
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') = v_dq)
        or (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") = v_cq)
      )
      and (p_after_bucket is null or p_after_bucket < 0
           or (public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C")
              > (p_after_key collate "C", p_after_id collate "C"))
    order by public.norm_name(s.payload ->> 'name') collate "C", s.id collate "C"
    limit v_lim
  ),
  prefix_file_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      c.clinic                                  as h_clinic,
      1                                          as r_bucket,
      ('0:' || public.norm_name(s.payload ->> 'name')) as r_sort_key
    from public.sync_rows s
    cross join lateral (
      select app_private.patient_search_live_clinic_v3(v_tenant,s.id,s.clinic_id,v_cl) as clinic
    ) c
    where (p_after_bucket is null or p_after_bucket <= 1)
      and v_cq <> ''
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
      and c.clinic is not null
      and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") ~>=~ v_cq
      and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") ~<=~ v_hi_c
      and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") like v_cq_esc || '%' escape '\'
      and not (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') = v_nq)
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') = v_dq)
        or (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") = v_cq
      )
      and (p_after_bucket is null or p_after_bucket < 1
           or (('0:' || public.norm_name(s.payload ->> 'name')) collate "C", s.id collate "C")
              > (p_after_key collate "C", p_after_id collate "C"))
    order by ('0:' || public.norm_name(s.payload ->> 'name')) collate "C", s.id collate "C"
    limit v_lim
  ),
  prefix_name_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      c.clinic                                  as h_clinic,
      1                                          as r_bucket,
      (case when public.norm_name(s.payload ->> 'name') like v_nq_esc || '%' escape '\' then '0:' else '1:' end || public.norm_name(s.payload ->> 'name')) as r_sort_key
    from public.sync_rows s
    cross join lateral (
      select app_private.patient_search_live_clinic_v3(v_tenant,s.id,s.clinic_id,v_cl) as clinic
    ) c
    where (p_after_bucket is null or p_after_bucket <= 1)
      and v_nq <> ''
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
      and c.clinic is not null
      and public.norm_name(s.payload ->> 'name') like '%' || v_nq_esc || '%' escape '\'
      and (public.norm_name(s.payload ->> 'name') like v_nq_esc || '%' escape '\'
           or ' ' || public.norm_name(s.payload ->> 'name') like '% ' || v_nq_esc || '%' escape '\')
      and not (
        public.norm_name(s.payload ->> 'name') = v_nq
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') = v_dq)
        or (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") = v_cq)
      )
      and not (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") like v_cq_esc || '%' escape '\')
      and (p_after_bucket is null or p_after_bucket < 1
           or ((case when public.norm_name(s.payload ->> 'name') like v_nq_esc || '%' escape '\' then '0:' else '1:' end || public.norm_name(s.payload ->> 'name')) collate "C", s.id collate "C")
              > (p_after_key collate "C", p_after_id collate "C"))
    order by (case when public.norm_name(s.payload ->> 'name') like v_nq_esc || '%' escape '\' then '0:' else '1:' end || public.norm_name(s.payload ->> 'name')) collate "C", s.id collate "C"
    limit v_lim
  ),
  prefix_b as (
    select distinct on (u.h_id) u.*
      from (
        select * from prefix_file_b
        union all
        select * from prefix_name_b
      ) u
     order by u.h_id, u.r_sort_key collate "C"
  ),
  prefix_lim as (
    select * from prefix_b
     order by r_sort_key collate "C", h_id collate "C"
     limit v_lim
  ),
  contains_b as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      c.clinic                                  as h_clinic,
      2                                          as r_bucket,
      (case when (cardinality(v_terms) > 1 and public.norm_name(s.payload ->> 'name') like '%' || v_anchor_esc || '%' escape '\' and string_to_array(public.norm_name(s.payload ->> 'name'), ' ') @> v_terms) then '0:' else '1:' end || public.norm_name(s.payload ->> 'name')) as r_sort_key
    from public.sync_rows s
    cross join lateral (
      select app_private.patient_search_live_clinic_v3(v_tenant,s.id,s.clinic_id,v_cl) as clinic
    ) c
    where (p_after_bucket is null or p_after_bucket <= 2)
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
      and c.clinic is not null
      and (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') like '%' || v_nq_esc || '%' escape '\')
        or (cardinality(v_terms) > 1 and public.norm_name(s.payload ->> 'name') like '%' || v_anchor_esc || '%' escape '\' and string_to_array(public.norm_name(s.payload ->> 'name'), ' ') @> v_terms)
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') like '%' || v_dq_esc || '%' escape '\')
      )
      -- استبعادُ الدلوين 0 و 1
      and not (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') = v_nq)
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') = v_dq)
        or (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") like v_cq_esc || '%' escape '\')
        or (v_nq <> '' and (public.norm_name(s.payload ->> 'name') like v_nq_esc || '%' escape '\'
                            or ' ' || public.norm_name(s.payload ->> 'name') like '% ' || v_nq_esc || '%' escape '\'))
      )
      and (p_after_bucket is null or p_after_bucket < 2
           or ((case when (cardinality(v_terms) > 1 and public.norm_name(s.payload ->> 'name') like '%' || v_anchor_esc || '%' escape '\' and string_to_array(public.norm_name(s.payload ->> 'name'), ' ') @> v_terms) then '0:' else '1:' end || public.norm_name(s.payload ->> 'name')) collate "C", s.id collate "C")
              > (p_after_key collate "C", p_after_id collate "C"))
    order by (case when (cardinality(v_terms) > 1 and public.norm_name(s.payload ->> 'name') like '%' || v_anchor_esc || '%' escape '\' and string_to_array(public.norm_name(s.payload ->> 'name'), ' ') @> v_terms) then '0:' else '1:' end || public.norm_name(s.payload ->> 'name')) collate "C", s.id collate "C"
    limit v_lim
  ),
  fuzzy_candidates as (
    select
      s.id                                       as h_id,
      coalesce(s.payload ->> 'name', '')         as h_name,
      coalesce(s.payload ->> 'file_code', '')    as h_fc,
      c.clinic                                  as h_clinic,
      3                                          as r_bucket,
      -- ترميزُ (1 - similarity) بأصفارٍ بادئةٍ يحفظ ترتيب similarity DESC داخل sort_key:
      -- الأعلى تشابهاً يحصل على sort_key أصغر فلا يُفسده الترتيب التصاعدي الخارجي!
      lpad((1000000 - least(1000000, greatest(0,
            round(extensions.similarity(public.norm_name(s.payload ->> 'name'), v_nq) * 1000000)::int)))::text, 7, '0')
        || ':' || public.norm_name(s.payload ->> 'name') as r_sort_key
    from public.sync_rows s
    cross join lateral (
      select app_private.patient_search_live_clinic_v3(v_tenant,s.id,s.clinic_id,v_cl) as clinic
    ) c
    where (p_after_bucket is null or p_after_bucket <= 3)
      and char_length(v_nq) >= 3
      and s.user_id = v_tenant
      and s.entity = 'patients'
      and not s._deleted
      and app_private.can_see_row(s.entity,s.id,s.clinic_id,s.payload)
      and c.clinic is not null
      and public.norm_name(s.payload ->> 'name') operator(extensions.%) v_nq
      and extensions.similarity(public.norm_name(s.payload ->> 'name'), v_nq) >= 0.3
      and not (
        (v_nq <> '' and public.norm_name(s.payload ->> 'name') like '%' || v_nq_esc || '%' escape '\')
        or (cardinality(v_terms) > 1 and public.norm_name(s.payload ->> 'name') like '%' || v_anchor_esc || '%' escape '\' and string_to_array(public.norm_name(s.payload ->> 'name'), ' ') @> v_terms)
        or (v_is_phone and public.norm_phone(s.payload ->> 'phone') like '%' || v_dq_esc || '%' escape '\')
        or (v_cq <> '' and (upper(btrim(coalesce(s.payload ->> 'file_code', ''))) collate "C") like v_cq_esc || '%' escape '\')
      )
  ),
  fuzzy_b as (
    select f.* from fuzzy_candidates f
    where p_after_bucket is null or p_after_bucket < 3
      or (f.r_sort_key collate "C", f.h_id collate "C")
          > (p_after_key collate "C", p_after_id collate "C")
    order by f.r_sort_key collate "C", f.h_id collate "C"
    limit v_lim
  ),
  all_buckets as (
    select * from exact_b
    union all
    select * from prefix_lim
    union all
    select * from contains_b
    union all
    select * from fuzzy_b
  )
  select
    a.h_id       as id,
    a.h_name     as name,
    a.h_fc       as file_code,
    a.h_clinic   as clinic_id,
    a.r_bucket   as bucket,
    a.r_sort_key as sort_key
  from all_buckets a
  where p_after_bucket is null
     or (a.r_bucket, a.r_sort_key collate "C", a.h_id collate "C")
        > (p_after_bucket, p_after_key collate "C", p_after_id collate "C")
  order by a.r_bucket, a.r_sort_key collate "C", a.h_id collate "C"
  limit v_lim;
end
$function$
;
revoke all on function public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[]) from public,anon;
grant execute on function public.search_patients_scoped_v3(text,integer,text,text,integer,text,text[]) to authenticated;
notify pgrst,'reload schema';
commit;
