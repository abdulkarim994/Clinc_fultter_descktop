-- ============================================================================
--  0133b — فهارس الشرائح CONCURRENTLY + ATTACH + REINDEX trigram (خارج معاملة)
-- ============================================================================
--  ⚠ يُنفَّذ خارج معاملة (psql autocommit؛ بعد تطبيق 0133_speed_scale_audit_fixes.sql).
--  لا يحجب الكتابة: CONCURRENTLY لكل شريحة من p0..p63 ثم ATTACH PARTITION.
--  كما يُعيد بناء فهرس trigram لـ norm_name بعد تحديث طيّ الفراغات في 0133.
-- ============================================================================
set lock_timeout = '10s';
set statement_timeout = 0;

-- 1) أسقط أيَّ فهارس شريحة INVALID من محاولةٍ سابقةٍ منقطعة
select format('drop index concurrently if exists %I.%I', n.nspname, c.relname)
  from pg_index x
  join pg_class c on c.oid = x.indexrelid
  join pg_namespace n on n.oid = c.relnamespace
  join pg_inherits i on i.inhrelid = x.indrelid and i.inhparent = 'public.sync_rows'::regclass
 where not x.indisvalid
   and c.relname ~ '_(uedc|ridc|pfpc)_idx$'
\gexec

-- 2) أنشئ لكلِّ شريحةٍ (p0..p63) الفهارسَ الثلاثة الجديدة (مطابقةٌ للأب في 0133)
select format('create index concurrently if not exists %I on public.%I using btree %s',
              c.relname || d.suffix, c.relname, d.def)
  from pg_inherits i
  join pg_class c on c.oid = i.inhrelid
 cross join (values
  ('_uedc_idx', $d$(user_id, entity, ((payload ->> 'date') collate "C"), id) where not _deleted and (payload ->> 'date') is not null$d$),
  ('_ridc_idx', $d$(user_id, ((payload ->> 'incomeDate') collate "C"), id) where entity = 'records' and not _deleted and (payload ->> 'incomeDate') is not null$d$),
  ('_pfpc_idx', $d$(user_id, (upper(btrim(coalesce(payload ->> 'file_code', ''))) collate "C") text_pattern_ops, id) where entity = 'patients'$d$)
 ) as d(suffix, def)
 where i.inhparent = 'public.sync_rows'::regclass
 order by c.relname, d.suffix
\gexec

-- 3) ألحق كلَّ فهرس شريحةٍ بفهرس الأب (يتخطّى ما أُلحق سلفاً)
select format('alter index public.%I attach partition public.%I', m.parent_idx, c.relname || m.suffix)
  from pg_inherits i
  join pg_class c on c.oid = i.inhrelid
 cross join (values
  ('idx_sync_rows_user_entity_date_c',   '_uedc_idx'),
  ('idx_sync_rows_records_incomedate_c', '_ridc_idx'),
  ('idx_sync_rows_pat_file_prefix_c',    '_pfpc_idx')
 ) as m(parent_idx, suffix)
 where i.inhparent = 'public.sync_rows'::regclass
   and not exists (select 1 from pg_inherits ii
                    where ii.inhrelid = to_regclass(format('public.%I', c.relname || m.suffix)))
   and to_regclass(format('public.%I', c.relname || m.suffix)) is not null
\gexec

-- 4) أعد بناء فهارس norm_name (idx_sync_rows_pat_name_trgm) CONCURRENTLY بعد تحديث جسمها
select format('reindex index concurrently %I.%I', n.nspname, c.relname)
  from pg_inherits i
  join pg_class c on c.oid = i.inhrelid
  join pg_namespace n on n.oid = c.relnamespace
 where to_regclass('public.idx_sync_rows_pat_name_trgm') is not null
   and i.inhparent = 'public.idx_sync_rows_pat_name_trgm'::regclass
 order by c.relname
\gexec

select format('reindex index concurrently %I.%I', n.nspname, c.relname)
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where c.oid = to_regclass('public.idx_sync_rows_pat_name_trgm')
   and c.relkind = 'i'
\gexec

-- 5) تحقّق: يجب ألّا يُرجع أيَّ صفّ INVALID
select indexrelid::regclass as invalid_index
  from pg_index
 where not indisvalid
   and (indexrelid::regclass::text in (
          'idx_sync_rows_user_entity_date_c',
          'idx_sync_rows_records_incomedate_c',
          'idx_sync_rows_pat_file_prefix_c'
        )
        or indexrelid::regclass::text ~ '_(uedc|ridc|pfpc)_idx$');

reset lock_timeout;
reset statement_timeout;

-- 6) تحديث إحصاءات المخطِّط (لا يحجب الكتابة)
analyze public.sync_rows;
