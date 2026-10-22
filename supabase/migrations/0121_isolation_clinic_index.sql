-- ============================================================================
--  م-P10a / هجرة 0121 — فهرس clinic_id على sync_rows (مسودة — غير مطبَّقة)
-- ============================================================================
--  ⚠ مسودة. تُقاس على staging (EXPLAIN) قبل الإنتاج.
--
--  (1) idx_sync_rows_user_clinic_txid_seq (user_id, clinic_id, txid, server_seq)
--      يخدم pull_changes لعضو clinic (0123): user_id = tenant AND clinic_id = ANY(..)
--      مع ترتيب (txid, server_seq) — بنفس منهج idx_sync_rows_user_txid_seq.
--      المالك لا يستعمله (فرعه بلا شرط clinic_id).
--
--  (2) تأكيد (من الكتالوج الحيّ): الفهرس القائم
--        idx_sync_rows_patient_id ON sync_rows (user_id, entity, ((payload ->> 'patient_id')))
--      يغطّي EXISTS في can_see_row تماماً: user_id = $t AND entity IN (5 كيانات)
--      AND payload->>'patient_id' = $p. لا فهرس إضافي لهذا الفرع. (التعبير مطابق حرفيّاً.)
--      ثمن الفحص: 5 مجسّات فهرس لكل مريض + جلب heap للتحقّق من clinic_id/_deleted.
--      إن ثبت بطؤه على staging: فهرس تغطية اختياري
--        (user_id, entity, (payload->>'patient_id')) INCLUDE (clinic_id, _deleted)
--      — مؤجَّل عمداً (لا فهرس بلا قياس، درس 0018).
--
--  القفل: CREATE INDEX على الأب المقسَّم لا يقبل CONCURRENTLY ⇒ قفل SHARE على الأب
--  و64 شريحة طوال البناء (الكتابات محجوبة، القراءات تستمر). lock_timeout يفشل بسرعة.
--  عند الكِبَر: نفّذ الإجراء أدناه أولاً (psql autocommit خارج معاملة) فتصبح هذه
--  الهجرة إلحاقاً فورياً.
--
--  ── إجراء CONCURRENTLY لكل شريحة (مُعلَّق — نفّذه يدويّاً) ──
--  -- 1) بناء فهرس لكل شريحة (واحدة تلو الأخرى)
--  -- select format(
--  --   'create index concurrently if not exists %I on public.%I using btree (user_id, clinic_id, txid, server_seq)',
--  --   c.relname || '_ucts_idx', c.relname)
--  -- from pg_inherits i join pg_class c on c.oid = i.inhrelid
--  -- where i.inhparent = 'public.sync_rows'::regclass order by c.relname
--  -- \gexec
--  --
--  -- 2) أي فهرس فاشل يبقى INVALID ⇒ أسقطه concurrently وأعد الخطوة 1
--  -- select indexrelid::regclass from pg_index i join pg_inherits h on h.inhrelid = i.indrelid
--  --  where h.inhparent = 'public.sync_rows'::regclass and not i.indisvalid;
--  --
--  -- 3) طبّق هذه الهجرة كما هي (تُلحق الـ64 فهرساً المطابقة).
--  --
--  -- 4) تحقّق: الأب صالح و64 ابناً ملحقاً
--  -- select indexrelid::regclass, indisvalid from pg_index
--  --  where indexrelid = 'public.idx_sync_rows_user_clinic_txid_seq'::regclass;
--  -- select inhparent::regclass, count(*) from pg_inherits
--  --  where inhparent = 'public.idx_sync_rows_user_clinic_txid_seq'::regclass group by 1; -- 64
--  ⚠ IF NOT EXISTS يتخطّى فهرس أب موجوداً لكنه INVALID — نفّذ خطوة التحقّق دائماً.
--
--  التراجع: drop index if exists public.idx_sync_rows_user_clinic_txid_seq;
-- ============================================================================

set lock_timeout = '10s';

create index if not exists idx_sync_rows_user_clinic_txid_seq
  on public.sync_rows
  using btree (user_id, clinic_id, txid, server_seq);

reset lock_timeout;

analyze public.sync_rows;

comment on index public.idx_sync_rows_user_clinic_txid_seq is
  'P10a/0121 — pull_changes for clinic members (user_id, clinic_id = ANY(..), txid/server_seq order).';
