-- ============================================================================
--  0133c — بديلُ 0133b داخل معاملة (لمحرّر Supabase SQL Editor / apply_migration)
-- ============================================================================
--  ⚠ يُنفَّذ بعد تطبيق 0133_speed_scale_audit_fixes.sql.
--  على النمط نفسه لـ 0125c: يبني فهارس كلّ شريحةٍ (p0..p63) ويربطها بفهارس الأب
--  (ON ONLY من 0133) ثم يعيد فهرسة idx_sync_rows_pat_name_trgm داخل كتلة DO.
--  للجداول الضخمة جداً في الإنتاج بلا توقّفٍ للكتابة، استعمل 0133b عبر psql.
-- ============================================================================
set local lock_timeout = '10s';

do $do$
declare
  r  record;
  d  record;
  nm text;
  ix record;
begin
  for r in
    select c.relname
      from pg_inherits i
      join pg_class c on c.oid = i.inhrelid
     where i.inhparent = 'public.sync_rows'::regclass
     order by 1
  loop
    for d in select * from (values
      ('idx_sync_rows_user_entity_date_c',   '_uedc_idx',
       $x$(user_id, entity, ((payload ->> 'date') collate "C"), id) where not _deleted and (payload ->> 'date') is not null$x$),
      ('idx_sync_rows_records_incomedate_c', '_ridc_idx',
       $x$(user_id, ((payload ->> 'incomeDate') collate "C"), id) where entity = 'records' and not _deleted and (payload ->> 'incomeDate') is not null$x$),
      ('idx_sync_rows_pat_file_prefix_c',    '_pfpc_idx',
       $x$(user_id, (upper(btrim(coalesce(payload ->> 'file_code', ''))) collate "C") text_pattern_ops, id) where entity = 'patients'$x$)
    ) v(parent_idx, suffix, def) loop
      nm := r.relname || d.suffix;
      execute format('create index if not exists %I on public.%I using btree %s', nm, r.relname, d.def);
      if not exists (
        select 1 from pg_inherits
         where inhrelid = to_regclass(format('public.%I', nm))
      ) then
        execute format('alter index public.%I attach partition public.%I', d.parent_idx, nm);
      end if;
    end loop;
  end loop;

  if to_regclass('public.idx_sync_rows_pat_name_trgm') is not null then
    for ix in
      select n.nspname, c.relname
        from pg_inherits i
        join pg_class c on c.oid = i.inhrelid
        join pg_namespace n on n.oid = c.relnamespace
       where i.inhparent = 'public.idx_sync_rows_pat_name_trgm'::regclass
       order by c.relname
    loop
      execute format('reindex index %I.%I', ix.nspname, ix.relname);
    end loop;
    if exists (
      select 1 from pg_class
       where oid = to_regclass('public.idx_sync_rows_pat_name_trgm')
         and relkind = 'i'
    ) then
      reindex index public.idx_sync_rows_pat_name_trgm;
    end if;
  end if;

  if exists (
    select 1 from pg_index
     where not indisvalid
       and (indexrelid::regclass::text in (
              'idx_sync_rows_user_entity_date_c',
              'idx_sync_rows_records_incomedate_c',
              'idx_sync_rows_pat_file_prefix_c'
            )
            or indexrelid::regclass::text ~ '_(uedc|ridc|pfpc)_idx$')
  ) then
    raise exception '0133c: parent index still invalid';
  end if;
end
$do$;
