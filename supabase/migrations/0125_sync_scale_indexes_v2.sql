-- ============================================================================
--  S1 / هجرة 0125 — فهارسُ جزئيّةٌ للصفوف الحيّة + debt_is_open  (مسودة — غير مطبَّقة)
--  (معدَّلة FX3: B1 B2 M3 M4 M5 M6)
-- ============================================================================
--  ⚠ ملفٌّ فقط. لم يُنفَّذ على أيّ قاعدة. المشرف يقرّر التطبيق بموافقة المالك.
--  لا كتابة بيانات. idempotent. لا DROP. لا يلمس أيَّ دالةٍ يناديها البناء 2416.
--
--  ## ترتيب التطبيق (انظر scale/patches/D1_SQL_VERIFY.md)
--     1) هذا الملف (معاملة قصيرة): الدالة + فهارس **الأب فقط** (ON ONLY ⇒ INVALID، فوريّ).
--     2) 0125b_sync_scale_indexes_partitions.sql (خارج معاملة، psql autocommit):
--        CREATE INDEX CONCURRENTLY لكلّ شريحة ثم ALTER INDEX … ATTACH PARTITION.
--     3) 0126 ثم 0127.   فهارس الأب تبقى غير صالحة حتى إلحاق كلّ الشرائح — الدوالُّ تعمل
--        (أبطأ) بلا فهارس؛ لا شيء يفشل.
--
--  ## الفهارس (كلُّها WHERE NOT _deleted — الدوالُّ الجديدة تكتب `not _deleted` حرفياً)
--   (1) [أُسقط — M6] idx_sync_rows_live_entity_date: العميل يرسل p_include_deleted=true دائماً
--        فيستعمل فهرس 0114؛ الفهرس الجديد لم يكن يُستعمل (كلفة كتابة بلا فائدة).
--        ⚠ مرحلة bootstrap المؤرَّخة (3–8) تستعمل 0114 كذلك (بلا شرط not _deleted في فهرسه
--        فتُرشَّح الحيّةُ بعد القراءة)؛ إن أظهر EXPLAIN بطئاً أُعيد (1) في هجرة لاحقة.
--   (2) idx_sync_rows_live_patient_key
--        (user_id, entity, (nullif(trim(payload->>'patient_id'),'')), txid, id)
--        WHERE NOT _deleted AND nullif(trim(payload->>'patient_id'),'') IS NOT NULL
--        التعبيرُ **حرفيٌّ** كما في fetch_patient_history القديمة (0124). الشرطُ الجزئيّ مضمَّنٌ
--        بـ `expr = $x` (المعامل strict) ⇒ يُستعمل مع فرع UNION ALL الخاصّ به (M4، 0126).
--        لم نقيّد entity بقائمة: المخطِّط لا يستطيع إثباتها مع entity = e.ent (lateral).
--   (3) idx_sync_rows_live_patient_name  — نفسُه لـ patient_name.
--   (4) idx_sync_rows_live_patients_name
--        (user_id, (nullif(trim(payload->>'name'),''))) WHERE entity='patients' AND NOT _deleted
--   (5) idx_sync_rows_live_debt_link
--        (user_id, (payload->>'debtId'), id) WHERE entity='records' AND NOT _deleted
--   (6) idx_sync_rows_open_debts
--        (user_id, id) WHERE entity='debts' AND NOT _deleted AND public.debt_is_open(payload)
--   (7) idx_sync_rows_live_undated  (B1)
--        (user_id, entity, id) WHERE NOT _deleted AND coalesce(payload->>'date','') = ''
--        يخدم المرحلة 12 من bootstrap_window (صفوفٌ بلا تاريخ لكيانات مؤرَّخة).
--
--  ## ما لم يُنشأ عمداً
--   • (user_id, txid, server_seq) الجزئي للسحب: pull_changes يجب أن يُعيد الشواهد ⇒ الفهرس الكامل
--     idx_sync_rows_user_txid_seq (0016/0121) يخدمه. يتحقّق منه الـDO أدناه (تحذير).
--   • btree على norm_name(name): لا مستدعٍ (درس 0018/0114).
--
--  ## debt_is_open(payload) — IMMUTABLE ومكتفيةٌ بذاتها (B2). مفتوح (متحفّظ: عند الشكّ مفتوح) =
--     status ≠ 'paid'  أو  remaining > 0.01
--     أو (مصفوفة installments موجودة وإجمالي − مجموع amount للعناصر غير المحذوفة (_deleted≠1) > 0.01)
--     الإجمالي = total ?? totalAmount ?? total_amount (كما recomputeDebts في recompute.dart؛
--     JSON null = غائب؛ غير الرقميّ = 0). الدفعاتُ المحذوفةُ لا تُحتسب مدفوعةً (متحفّظ).
--     ⚠ M5: هذا الجسمُ هو الإصدار v2 (تعليق الدالة). إن وُجدت نسخةٌ سابقةٌ بجسمٍ مختلفٍ في القاعدة
--     يطلق الـDO أدناه WARNING: نفّذ `REINDEX INDEX CONCURRENTLY` لفهرس (6) على كلّ شريحة (أو
--     أسقطه وأعد 0125b). هذه المسودة لم تُطبَّق قط ⇒ لا حاجة اليوم، لكن التحذير يمنع الصمت لاحقاً.
--     بقيّة ثغرة معروفة: دينٌ بلا مصفوفة installments وحالةٌ 'paid' مكتوبة وremaining=0 يُعدّ مغلقاً
--     (recomputeDebts كانت ستجعله unpaid إن كان total>0) — تحقّق بالاستعلام في D1_SQL_VERIFY.
--
--  ## القفل
--   الأب: CREATE INDEX ... ON ONLY فوريّ (لا مسح). الشرائح: CONCURRENTLY (لا حجب للكتابة).
--
--  ## التراجع: supabase/rollback/0125_sync_scale_indexes_v2.sql
-- ============================================================================

set lock_timeout = '10s';

-- ── M5: سجّل إصدار debt_is_open السابق قبل الاستبدال ─────────────────────────
do $do$
declare v_old text;
begin
  select obj_description(p.oid, 'pg_proc') into v_old
    from pg_proc p where p.oid = to_regprocedure('public.debt_is_open(jsonb)');
  perform set_config('app.debt_is_open_prev', coalesce(v_old, 'none'), false);
end
$do$;

-- ── debt_is_open (v2) ──────────────────────────────────────────────────────
create or replace function public.debt_is_open(p jsonb)
returns boolean
language sql
immutable
parallel safe
set search_path = public, pg_temp
as $$
  select
    -- (أ) الحالةُ المكتوبة ≠ paid (غائبة/فارغة/unpaid/partial ⇒ مفتوح)
    coalesce(btrim(p ->> 'status'), '') <> 'paid'
    -- (ب) remaining > 0.01
    or (case when btrim(coalesce(p ->> 'remaining', '')) ~ '^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$'
             then btrim(p ->> 'remaining')::numeric
             else 0::numeric end) > 0.01
    -- (ج) من مصفوفة installments: الإجمالي − مجموع الدفعات غير المحذوفة
    or (case when jsonb_typeof(p -> 'installments') = 'array' then
          (case when btrim(coalesce(
                 coalesce(nullif(p -> 'total', 'null'::jsonb),
                          nullif(p -> 'totalAmount', 'null'::jsonb),
                          nullif(p -> 'total_amount', 'null'::jsonb)) #>> '{}', ''))
                    ~ '^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$'
                then btrim(coalesce(nullif(p -> 'total', 'null'::jsonb),
                                    nullif(p -> 'totalAmount', 'null'::jsonb),
                                    nullif(p -> 'total_amount', 'null'::jsonb)) #>> '{}')::numeric
                else 0::numeric end)
          - coalesce((
              select sum(case when btrim(coalesce(i ->> 'amount', ''))
                                   ~ '^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$'
                              then btrim(i ->> 'amount')::numeric else 0::numeric end)
                from jsonb_array_elements(p -> 'installments') i
               where jsonb_typeof(i) = 'object'
                 and coalesce(btrim(i ->> '_deleted'), '') not in ('1', '1.0', 'true', 'TRUE')
            ), 0::numeric)
          > 0.01
        else false end)
$$;

comment on function public.debt_is_open(jsonb) is 'v2 — FX3: status/remaining/installments (conservative)';

revoke all on function public.debt_is_open(jsonb) from public, anon;
grant execute on function public.debt_is_open(jsonb) to authenticated;
-- كلُّ دورٍ يكتب صفوف debts يحتاج EXECUTE لصيانة الفهرس (6) (m6).
grant execute on function public.debt_is_open(jsonb) to service_role;

do $do$
declare v_prev text := current_setting('app.debt_is_open_prev', true);
begin
  if v_prev is not null and v_prev not in ('none', 'v2 — FX3: status/remaining/installments (conservative)')
     and to_regclass('public.idx_sync_rows_open_debts') is not null then
    raise warning '0125: debt_is_open تغيّر (السابق: %) — REINDEX INDEX CONCURRENTLY لفهرس idx_sync_rows_open_debts على كلّ شريحة مطلوب (M5).', v_prev;
  end if;
end
$do$;

-- ── فهارس الأب فقط (ON ONLY) — فوريّة؛ تصبح صالحةً بعد 0125b ──────────────
-- ⚠ IF NOT EXISTS يتخطّى فهرس أبٍ موجوداً لكنه INVALID: راقب (D1_SQL_VERIFY).

-- (2)(3) مفتاحُ المريض والاسمُ في السجلات المرتبطة
create index if not exists idx_sync_rows_live_patient_key
  on only public.sync_rows
  using btree (user_id, entity, (nullif(trim(payload ->> 'patient_id'), '')), txid, id)
  where not _deleted and nullif(trim(payload ->> 'patient_id'), '') is not null;

create index if not exists idx_sync_rows_live_patient_name
  on only public.sync_rows
  using btree (user_id, entity, (nullif(trim(payload ->> 'patient_name'), '')), txid, id)
  where not _deleted and nullif(trim(payload ->> 'patient_name'), '') is not null;

-- (4) اسمُ المريض نفسه (مطابقةٌ تامّةٌ بعد trim)
create index if not exists idx_sync_rows_live_patients_name
  on only public.sync_rows
  using btree (user_id, (nullif(trim(payload ->> 'name'), '')))
  where entity = 'patients' and not _deleted;

-- (5) ربطُ السجلّ بالدين
create index if not exists idx_sync_rows_live_debt_link
  on only public.sync_rows
  using btree (user_id, (payload ->> 'debtId'), id)
  where entity = 'records' and not _deleted;

-- (6) الديون المفتوحة
create index if not exists idx_sync_rows_open_debts
  on only public.sync_rows
  using btree (user_id, id)
  where entity = 'debts' and not _deleted and public.debt_is_open(payload);

-- (7) الصفوف بلا تاريخ (B1)
create index if not exists idx_sync_rows_live_undated
  on only public.sync_rows
  using btree (user_id, entity, id)
  where not _deleted and coalesce(payload ->> 'date', '') = '';

reset lock_timeout;

-- ── السحب: الفهرسُ الكاملُ الحيّ مطلوبٌ لـ pull_changes_v2 (تحذيرٌ إن غاب) ──
do $do$
begin
  if to_regclass('public.idx_sync_rows_user_txid_seq') is null then
    raise warning '0125: idx_sync_rows_user_txid_seq غائب — pull_changes_v2 يحتاج فهرس (user_id, txid, server_seq) كاملاً؛ أنشئه (CONCURRENTLY لكلّ شريحة) قبل التفعيل.';
  end if;
end
$do$;

-- (ANALYZE خارج هذا الملف: نفّذه بعد 0125b — SHARE UPDATE EXCLUSIVE لا يحجب الكتابة.)
