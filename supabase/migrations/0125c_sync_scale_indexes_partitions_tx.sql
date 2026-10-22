-- 0125c — بديلُ 0125b داخل معاملة (لأداة التطبيق التي لا تدعم psql \gexec ولا CONCURRENTLY).
-- آمنٌ لحجم الخادم الحالي (~116 ألف صف عبر 64 قسماً: ثوانٍ). للأحجام الكبيرة استعمل 0125b.
-- يبني فهارسَ كلِّ قسم (غير متزامن) ثم يربطها بفهارس الأب (ON ONLY من 0125) ⇒ تصبح صالحة.
set local lock_timeout = '10s';
do $do$
declare
  r record;
  d record;
  nm text;
begin
  for r in select c.relname from pg_inherits i join pg_class c on c.oid = i.inhrelid
            where i.inhparent = 'public.sync_rows'::regclass order by 1 loop
    for d in select * from (values
      ('idx_sync_rows_live_patient_key',   '_lpk_idx',  $x$(user_id, entity, (nullif(trim(payload ->> 'patient_id'), '')), txid, id) where not _deleted and nullif(trim(payload ->> 'patient_id'), '') is not null$x$),
      ('idx_sync_rows_live_patient_name',  '_lpn_idx',  $x$(user_id, entity, (nullif(trim(payload ->> 'patient_name'), '')), txid, id) where not _deleted and nullif(trim(payload ->> 'patient_name'), '') is not null$x$),
      ('idx_sync_rows_live_patients_name', '_lpnm_idx', $x$(user_id, (nullif(trim(payload ->> 'name'), ''))) where entity = 'patients' and not _deleted$x$),
      ('idx_sync_rows_live_debt_link',     '_ldl_idx',  $x$(user_id, (payload ->> 'debtId'), id) where entity = 'records' and not _deleted$x$),
      ('idx_sync_rows_open_debts',         '_lod_idx',  $x$(user_id, id) where entity = 'debts' and not _deleted and public.debt_is_open(payload)$x$),
      ('idx_sync_rows_live_undated',       '_lund_idx', $x$(user_id, entity, id) where not _deleted and coalesce(payload ->> 'date', '') = ''$x$)
    ) v(parent_idx, suffix, def) loop
      nm := r.relname || d.suffix;
      execute format('create index if not exists %I on public.%I using btree %s', nm, r.relname, d.def);
      if not exists (select 1 from pg_inherits where inhrelid = to_regclass(format('public.%I', nm))) then
        execute format('alter index public.%I attach partition public.%I', d.parent_idx, nm);
      end if;
    end loop;
  end loop;
  if exists (select 1 from pg_index where not indisvalid and (indexrelid::regclass::text like 'idx_sync_rows_live_%' or indexrelid::regclass::text = 'idx_sync_rows_open_debts')) then
    raise exception '0125c: parent index still invalid';
  end if;
end
$do$;
