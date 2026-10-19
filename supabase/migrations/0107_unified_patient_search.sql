-- 0107 — توحيد البحث الخادمي للمرضى (م492): تطبيعٌ كامل + فهارس trigram.
--
-- توسعةٌ للأصل 0102 (لا دالة ثانية موازية):
--   • الاسم: بادئةُ الاسم المطبَّع (norm_name الجديدة — توأم العميل المقيس
--     حرفاً بحرف: نزع التشكيل والتطويل + طي الهمزات/التاء/الياء + trim/lower).
--   • الهاتف: **أي جزء** من الهاتف المطبَّع (norm_phone القائمة، ≥3 أرقام).
--   • الكود: بادئةُ الكود المطبَّع (lower/trim).
-- والمسارات الثلاثة تُدمَج في مسندٍ واحد بغضّ النظر عن p_kind (يبقى في
-- التوقيع للتوافق الخلفي) — فلا يضيع مريضٌ لأنّ المصنِّف اختار نوعاً آخر.
--
-- الفهارس GIN/trigram تخدم LIKE على التعابير نفسها. SECURITY INVOKER +
-- STABLE كما في 0102: لا كتابة ولا تجاوز RLS. anon ممنوع.

create extension if not exists pg_trgm with schema extensions;

-- التوأم الخادمي للتطبيع المحلي patientNameNormSql (schema_sql.dart).
-- immutable ليصلح للتعبير المفهرس.
create or replace function public.norm_name(p text) returns text
language sql
immutable
set search_path = public, extensions, pg_temp
as $$
  select REPLACE(LOWER(TRIM(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(coalesce(p, ''),'ً',''),'ٌ',''),'ٍ',''),'َ',''),'ُ',''),'ِ',''),'ّ',''),'ْ',''),'ٓ',''),'ٔ',''),'ٕ',''),'ٖ',''),'ٗ',''),'٘',''),'ٙ',''),'ٚ',''),'ٛ',''),'ٜ',''),'ٝ',''),'ٞ',''),'ٟ',''),'ٰ',''),'أ','ا'),'إ','ا'),'آ','ا'),'ٱ','ا'),'ة','ه'),'ى','ي'),'ئ','ي'),'ؤ','و'))),'ـ','')
$$;

create index if not exists idx_sync_rows_pat_name_trgm
  on public.sync_rows
  using gin (public.norm_name(payload->>'name') extensions.gin_trgm_ops)
  where entity = 'patients';

create index if not exists idx_sync_rows_pat_phone_trgm
  on public.sync_rows
  using gin (public.norm_phone(payload->>'phone') extensions.gin_trgm_ops)
  where entity = 'patients';

create index if not exists idx_sync_rows_pat_file_trgm
  on public.sync_rows
  using gin (lower(btrim(coalesce(payload->>'file_code', ''))) extensions.gin_trgm_ops)
  where entity = 'patients';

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
    and char_length(btrim(coalesce(p_q, ''))) >= 2
    and (
      (public.norm_name(p_q) <> ''
         and public.norm_name(payload->>'name') like public.norm_name(p_q) || '%')
      or
      (char_length(public.norm_phone(p_q)) >= 3
         and public.norm_phone(payload->>'phone')
             like '%' || public.norm_phone(p_q) || '%')
      or
      (lower(btrim(coalesce(payload->>'file_code', '')))
         like lower(btrim(p_q)) || '%')
    )
  order by id
  limit greatest(1, least(coalesce(p_limit, 25), 50));
$$;

revoke all on function public.search_patients_paged(text, text, text, integer)
  from public, anon;
grant execute on function public.search_patients_paged(text, text, text, integer)
  to authenticated;
