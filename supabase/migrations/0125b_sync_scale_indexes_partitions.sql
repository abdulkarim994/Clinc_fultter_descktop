-- ============================================================================
--  S1 / 0125b — فهارس الشرائح CONCURRENTLY + ATTACH  (مسودة — غير مطبَّقة، M3)
-- ============================================================================
--  ⚠ يُنفَّذ **خارج معاملة** (psql بلا -1 / وضع autocommit؛ ليس من محرّر SQL الذي يلفّ بمعاملة).
--  بعد 0125 (الذي أنشأ فهارس الأب ON ONLY وdebt_is_open). idempotent: يمكن إعادة التشغيل.
--  لا يكتب بيانات. بناء CONCURRENTLY لا يحجب الكتابة (لكنه يمرّ مرّتين على الشريحة).
--  الأسماء: <شريحة>_<لاحقة> ≠ اسم الأب. التعريف مطابقٌ حرفياً لتعريف الأب كي ينجح ATTACH.
--
--  INVALID: فشلُ CREATE INDEX CONCURRENTLY يترك فهرساً INVALID بالاسم نفسه؛ IF NOT EXISTS
--  يتخطّاه. الخطوة 1 تُسقط أيَّ فهرس شريحةٍ INVALID من هذه الأسماء كي يعاد بناؤه.
--  إن انقطع الجلسة: أعد تشغيل الملف كاملاً.
-- ============================================================================
set lock_timeout = '10s';
set statement_timeout = 0;   -- البناء قد يطول؛ lock_timeout يحمي من الاصطفاف

-- 1) أسقط فهارس الشرائح INVALID (بقايا محاولةٍ فاشلة)
select format('drop index concurrently if exists %I.%I', n.nspname, c.relname)
  from pg_index x
  join pg_class c on c.oid = x.indexrelid
  join pg_namespace n on n.oid = c.relnamespace
  join pg_inherits i on i.inhrelid = x.indrelid and i.inhparent = 'public.sync_rows'::regclass
 where not x.indisvalid
   and c.relname ~ '_(lpk|lpn|lpnm|ldl|lod|lund)_idx$'
\gexec

-- 2) أنشئ لكلّ شريحةٍ كلَّ فهرس (التعريفُ حرفيٌّ كالأب)
select format('create index concurrently if not exists %I on public.%I using btree %s',
              c.relname || d.suffix, c.relname, d.def)
  from pg_inherits i
  join pg_class c on c.oid = i.inhrelid
 cross join (values
  ('_lpk_idx',  $d$(user_id, entity, (nullif(trim(payload ->> 'patient_id'), '')), txid, id) where not _deleted and nullif(trim(payload ->> 'patient_id'), '') is not null$d$),
  ('_lpn_idx',  $d$(user_id, entity, (nullif(trim(payload ->> 'patient_name'), '')), txid, id) where not _deleted and nullif(trim(payload ->> 'patient_name'), '') is not null$d$),
  ('_lpnm_idx', $d$(user_id, (nullif(trim(payload ->> 'name'), ''))) where entity = 'patients' and not _deleted$d$),
  ('_ldl_idx',  $d$(user_id, (payload ->> 'debtId'), id) where entity = 'records' and not _deleted$d$),
  ('_lod_idx',  $d$(user_id, id) where entity = 'debts' and not _deleted and public.debt_is_open(payload)$d$),
  ('_lund_idx', $d$(user_id, entity, id) where not _deleted and coalesce(payload ->> 'date', '') = ''$d$)
 ) as d(suffix, def)
 where i.inhparent = 'public.sync_rows'::regclass
 order by c.relname, d.suffix
\gexec

-- 3) ألحق كلَّ فهرس شريحةٍ بفهرس الأب (يتخطّى ما أُلحق سلفاً)
select format('alter index public.%I attach partition public.%I', m.parent_idx, c.relname || m.suffix)
  from pg_inherits i
  join pg_class c on c.oid = i.inhrelid
 cross join (values
  ('idx_sync_rows_live_patient_key',   '_lpk_idx'),
  ('idx_sync_rows_live_patient_name',  '_lpn_idx'),
  ('idx_sync_rows_live_patients_name', '_lpnm_idx'),
  ('idx_sync_rows_live_debt_link',     '_ldl_idx'),
  ('idx_sync_rows_open_debts',         '_lod_idx'),
  ('idx_sync_rows_live_undated',       '_lund_idx')
 ) as m(parent_idx, suffix)
 where i.inhparent = 'public.sync_rows'::regclass
   and not exists (select 1 from pg_inherits ii
                    where ii.inhrelid = to_regclass(format('public.%I', c.relname || m.suffix)))
   and to_regclass(format('public.%I', c.relname || m.suffix)) is not null
\gexec

-- 4) تحقّق: يجب ألّا يُرجع أيَّ صفّ (أيُّ INVALID ⇒ أعد الملف)
select indexrelid::regclass as invalid_index
  from pg_index
 where not indisvalid
   and (indexrelid::regclass::text like 'idx_sync_rows_live_%'
        or indexrelid::regclass::text = 'idx_sync_rows_open_debts'
        or indexrelid::regclass::text ~ '_(lpk|lpn|lpnm|ldl|lod|lund)_idx$');

reset lock_timeout;
reset statement_timeout;

-- 5) إحصاءات (لا يحجب الكتابة)
analyze public.sync_rows;
