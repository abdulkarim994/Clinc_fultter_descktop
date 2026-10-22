-- ============================================================================
--  م-P9 / هجرة 0115 — fetch_entity_month بنطاقِ تاريخٍ بدل LIKE (مسودة — غير مطبَّقة)
-- ============================================================================
--
--  ⚠ مسودةٌ لم تُطبَّق. تعتمد على فهرس 0114 (idx_sync_rows_user_entity_date)
--    كي تكسب؛ وبدونه تبقى صحيحةً بالسلوك نفسه (مسحٌ كما اليوم).
--
--  ## لماذا
--  الجسمُ الحيُّ: `(payload->>'date') like p_month || '%'` تحت ترتيب en_US.
--  LIKE لا يُحوَّل إلى نطاق btree إلا بترتيب "C" أو text_pattern_ops، وبمعاملٍ
--  غير ثابت لا يُحوَّل أصلاً ⇒ EXPLAIN على الشريحة الكبرى (p21):
--      Seq Scan on sync_rows_p21  Filter: (... ~~ '2026-10%')    cost 13318
--  و pg_stat_statements: 160 نداءً بمتوسط 1091 ms وأقصى 7782 ms.
--
--  ## الدلالة — مطابقةٌ حرفياً
--  * التوقيع والإرجاع والقيمة الافتراضية كما هي:
--      fetch_entity_month(p_entity text, p_month text, p_limit integer default 5000)
--      returns setof public.sync_rows
--  * المجموعة المعادة = المجموعة القديمة بالضبط: يبقى `like p_month || '%'`
--    شرطاً **مُعاد الفحص**، والنطاقُ [p_month, الشهر التالي) مجرّد مرشِّحٍ
--    فهرسيٍّ أوسع منه أو مساوٍ له لكلّ قيمة تبدأ بـ YYYY-MM (أيُّ نصٍّ يبدأ
--    بـ '2026-10' هو >= '2026-10' و < '2026-11' في en_US وفي C).
--    الحدُّ الأدنى p_month (لا p_month||'-01') عمداً: يطابق LIKE حتى لقيمةٍ
--    شاذّةٍ مثل '2026-10' بلا يوم. البياناتُ الحيّة 100% ^YYYY-MM-DD$ على أيّ حال.
--  * p_month بصيغةٍ غير YYYY-MM (فارغ، فيه % أو _، سنة 0000، أو 9999-12 حيث
--    لا شهر تالياً بأربع خانات) ⇒ المسارُ القديم حرفياً (LIKE وحده).
--  * _deleted = false كما كان (هذه الدالة لا تعيد الشواهد؛ fetch_entity_range تعيدها).
--  * الحدّ: least(coalesce(p_limit, 5000), 20000) كما كان حرفياً (بما فيه خطأ
--    LIMIT السالب — لا تغيير سلوك).
--  * الترتيب: كان `order by date` بلا كاسرِ تعادل ⇒ أُضيف `, id` فقط. أيُّ
--    ترتيبٍ جديد كان ترتيباً قديماً ممكناً؛ والآن حتميٌّ ويطابق الفهرس فلا Sort.
--    (العميلُ يدمج بالمعرّف — محايدُ الترتيب.)
--
--  ## الأمان
--  * SECURITY INVOKER (RLS + user_id = auth.uid() صريحاً كما كان).
--  * search_path مثبَّت = public (auth.uid مؤهَّلٌ بمخطّطه).
--  * الحيُّ اليوم: ممنوحٌ لـ PUBLIC و anon (proacl: =X, anon=X) ⇒ يُسحب هنا.
--    (anon كان يرجع صفراً لأنّ auth.uid() عدم، لكن السطح لا لزوم له.)
--
--  ## لماذا plpgsql لا sql
--  التفرّع (صيغة صحيحة ⇒ نطاق؛ غير ذلك ⇒ LIKE القديم) بفرعين صريحين يجعل كلَّ
--  فرعٍ خطةً بسيطة: فرعُ النطاق يعطي Index Cond: date >= $lo AND date < $hi
--  حتى في الخطة العامة. (دالة sql بـCASE في الشرط تمنع استخراج شرط الفهرس.)
--
--  ## التراجع
--  أعد الجسمَ الحيَّ السابق حرفياً (CHANGES.md، قسم Rollback):
--    create or replace function public.fetch_entity_month(p_entity text, p_month text, p_limit integer default 5000)
--     returns setof sync_rows language sql stable
--     set search_path to 'public', 'extensions', 'pg_temp'
--    as $f$ select * from sync_rows where user_id = auth.uid() and entity = p_entity
--      and _deleted = false and (payload->>'date') like p_month || '%'
--      order by (payload->>'date') limit least(coalesce(p_limit, 5000), 20000) $f$;
--  (والمنحُ القديم لـ public/anon لا يُعاد — كان ثغرةَ سطحٍ لا ميزة.)
-- ============================================================================

create or replace function public.fetch_entity_month(
  p_entity text,
  p_month  text,
  p_limit  integer default 5000
)
returns setof public.sync_rows
language plpgsql
stable
security invoker
set search_path = public
as $function$
declare
  v_lim integer := least(coalesce(p_limit, 5000), 20000);
  v_hi  text;
begin
  if p_month ~ '^[0-9]{4}-(0[1-9]|1[0-2])$'
     and left(p_month, 4) <> '0000'
     and p_month <> '9999-12' then
    -- الشهر التالي بصيغة YYYY-MM (2026-12 ⇒ 2027-01).
    v_hi := to_char(to_date(p_month || '-01', 'YYYY-MM-DD') + interval '1 month',
                    'YYYY-MM');

    return query
      select s.*
        from public.sync_rows s
       where s.user_id = auth.uid()
         and s.entity = p_entity
         and s._deleted = false
         and (s.payload ->> 'date') >= p_month       -- نطاقٌ فهرسيّ (0114)
         and (s.payload ->> 'date') <  v_hi
         and (s.payload ->> 'date') like p_month || '%'  -- إعادةُ فحصٍ: الدلالة القديمة حرفياً
       order by (s.payload ->> 'date'), s.id
       limit v_lim;
  else
    -- صيغةٌ غير YYYY-MM ⇒ السلوكُ القديم حرفياً (LIKE وحده).
    return query
      select s.*
        from public.sync_rows s
       where s.user_id = auth.uid()
         and s.entity = p_entity
         and s._deleted = false
         and (s.payload ->> 'date') like p_month || '%'
       order by (s.payload ->> 'date'), s.id
       limit v_lim;
  end if;
end;
$function$;

comment on function public.fetch_entity_month(text, text, integer) is
  'P9/0115 — rows of (entity, month YYYY-MM), live only. Range [month, next month) '
  'served by idx_sync_rows_user_entity_date, LIKE kept as exact recheck; '
  'non YYYY-MM input falls back to the legacy LIKE path. INVOKER, auth.uid().';

revoke all on function public.fetch_entity_month(text, text, integer) from public;
revoke all on function public.fetch_entity_month(text, text, integer) from anon;
grant execute on function public.fetch_entity_month(text, text, integer) to authenticated;
