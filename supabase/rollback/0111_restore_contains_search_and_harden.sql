-- Rollback لـ 0111_restore_contains_search_and_harden.sql
-- يعيد تعريف search_patients_paged كما في 0102_search_patients_paged.sql
-- (مع الإبقاء على سحب صلاحية التنفيذ عن public/anon — لا يُعاد فتح ثغرة السطح).
begin;

create or replace function public.search_patients_paged(
  p_q text,
  p_kind text,
  p_after_id text default null,
  p_limit integer default 25
)
returns setof public.sync_rows
language sql
stable
security invoker
set search_path = public, extensions, pg_temp
as $$
  select *
  from public.sync_rows
  where user_id = auth.uid()
    and entity = 'patients'
    and _deleted = false
    and (p_after_id is null or id > p_after_id)
    and (
      (p_kind = 'phone'
         and nullif(public.norm_phone(p_q), '') is not null
         and public.norm_phone(payload->>'phone') = public.norm_phone(p_q))
      or
      (p_kind = 'file'
         and nullif(btrim(p_q), '') is not null
         and upper(coalesce(payload->>'file_code', ''))
             like upper(btrim(p_q)) || '%')
      or
      (p_kind = 'name'
         and nullif(btrim(p_q), '') is not null
         and strpos(lower(coalesce(payload->>'name', '')),
                    lower(btrim(p_q))) > 0)
    )
  order by id
  limit greatest(1, least(coalesce(p_limit, 25), 50));
$$;

revoke all on function public.search_patients_paged(text, text, text, integer)
  from public, anon;
grant execute on function public.search_patients_paged(text, text, text, integer)
  to authenticated;

commit;
