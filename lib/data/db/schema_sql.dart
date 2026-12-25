/// ============================================================================
///  Shared DB Schema — literal Dart port of src/platform/db/schema.js
/// ============================================================================
///
///  Single source of truth for the relational schema and the additive
///  migration definitions. The [schemaSql] string below is byte-identical to
///  `SCHEMA_SQL` in the Vue project (same tables, same indexes, same order),
///  so a database created by this Flutter app is indistinguishable from one
///  created by the existing desktop/mobile app — the key requirement for the
///  side-by-side parallel-run rollout strategy.
library;

import '../../core/utils/ar_normalize.dart';

const String dbName = 'dental_clinic_offline';
const int dbVersion = 101;

/// Relational schema (CREATE TABLE / INDEX) — verbatim from schema.js.
const String schemaSql = '''
-- Local-only activity metadata, never included in sync entity tables.
-- Existing databases receive this additive table via bootstrapSchema.
CREATE TABLE IF NOT EXISTS active_patient_cache_activity (
  owner_uid TEXT NOT NULL,
  clinic_id TEXT NOT NULL,
  patient_id TEXT NOT NULL,
  last_mutation_ms INTEGER NOT NULL,
  last_view_ms INTEGER,
  generation TEXT NOT NULL,
  PRIMARY KEY(owner_uid, clinic_id, patient_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS idx_active_patient_cache_age
  ON active_patient_cache_activity(owner_uid, last_mutation_ms);

-- Materialization provenance only: never a completeness or eviction proof.
CREATE TABLE IF NOT EXISTS active_patient_cache_provenance (
  owner_uid TEXT NOT NULL,
  clinic_id TEXT NOT NULL,
  patient_id TEXT NOT NULL,
  generation TEXT NOT NULL,
  entity TEXT NOT NULL CHECK(entity IN ('records','prosthetics','appointments')),
  row_id TEXT NOT NULL,
  server_seq INTEGER NOT NULL CHECK(server_seq > 0),
  hlc TEXT NOT NULL CHECK(length(hlc) > 0),
  PRIMARY KEY(entity, row_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS idx_active_cache_provenance_scope
 ON active_patient_cache_provenance(owner_uid, clinic_id, patient_id, generation);
CREATE INDEX IF NOT EXISTS idx_active_cache_provenance_patient
 ON active_patient_cache_provenance(patient_id);

-- Independent server-confirmed appointment display projections only.
CREATE TABLE IF NOT EXISTS active_patient_appointment_snapshot (
  owner_uid TEXT NOT NULL, clinic_id TEXT NOT NULL, patient_id TEXT NOT NULL,
  generation TEXT NOT NULL, row_id TEXT NOT NULL,
  server_seq INTEGER NOT NULL CHECK(server_seq > 0),
  hlc TEXT NOT NULL CHECK(length(hlc) > 0),
  deleted INTEGER NOT NULL CHECK(deleted IN (0,1)),
  date TEXT, time TEXT, service TEXT, status TEXT,
  PRIMARY KEY(owner_uid,clinic_id,patient_id,generation,row_id)
) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS active_patient_appointment_suppressed (
  owner_uid TEXT NOT NULL,clinic_id TEXT NOT NULL,patient_id TEXT NOT NULL,generation TEXT NOT NULL,
  PRIMARY KEY(owner_uid,clinic_id,patient_id,generation)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS idx_independent_appointment_row
 ON active_patient_appointment_snapshot(owner_uid,row_id);

CREATE TABLE IF NOT EXISTS patients (
  id TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  phone TEXT,
  notes TEXT,
  last_visit TEXT,
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _deleted INTEGER DEFAULT 0,
  data TEXT,
  file_code TEXT
);

CREATE INDEX IF NOT EXISTS idx_patients_name ON patients(name);
CREATE INDEX IF NOT EXISTS idx_patients_last_visit ON patients(last_visit);
-- م383 — رقمُ الملفّ: يُنشأ فهرسه في migrations.dart بعد التأكد من إضافة عمود file_code.

CREATE TABLE IF NOT EXISTS appointments (
  id TEXT PRIMARY KEY,
  patient_name TEXT,
  date TEXT,
  time TEXT,
  service TEXT,
  clinic TEXT,
  notes TEXT,
  status TEXT DEFAULT 'pending',
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _deleted INTEGER DEFAULT 0,
  data TEXT
);

CREATE INDEX IF NOT EXISTS idx_appts_date ON appointments(date);
CREATE INDEX IF NOT EXISTS idx_appts_patient ON appointments(patient_name);
-- A1 — فهرسُ تعبيرٍ على مجموعة التكرار (المواعيد الدورية) داخل الكتلة، على
-- نفس التعبير حرفياً الذي يستعمله `getByRepeatGroup` (بنمط idx_debts_data_date).
-- FX2 — بحارس json_valid (كتلةٌ فاسدةٌ تعطي NULL بدل أن تُفشل CREATE INDEX
-- أو الإدراجَ، فيتوقّف بقيةُ السكربت). الفهرسُ القديمُ بلا حارسٍ يُسقَط،
-- والاستعلامُ في `getByRepeatGroup` بالتعبير نفسه حرفياً.
DROP INDEX IF EXISTS idx_appts_repeat_group;
CREATE INDEX IF NOT EXISTS idx_appts_repeat_group_v2
  ON appointments((CASE WHEN json_valid(data) THEN json_extract(data, '\$.repeatGroup') END));

CREATE TABLE IF NOT EXISTS xrays (
  id TEXT PRIMARY KEY,
  patient_name TEXT,
  file_key TEXT,
  thumbnail_data TEXT,
  upload_status TEXT DEFAULT 'pending',
  created_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _deleted INTEGER DEFAULT 0,
  data TEXT
);

CREATE INDEX IF NOT EXISTS idx_xrays_patient ON xrays(patient_name);

CREATE TABLE IF NOT EXISTS records (
  id TEXT PRIMARY KEY,
  patient_name TEXT,
  date TEXT,
  service TEXT,
  amount REAL DEFAULT 0,
  clinic TEXT,
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _deleted INTEGER DEFAULT 0,
  data TEXT
);

CREATE INDEX IF NOT EXISTS idx_records_date ON records(date);
CREATE INDEX IF NOT EXISTS idx_records_patient ON records(patient_name);

CREATE TABLE IF NOT EXISTS debts (
  id TEXT PRIMARY KEY,
  patient_name TEXT,
  total_amount REAL DEFAULT 0,
  paid_amount REAL DEFAULT 0,
  remaining REAL DEFAULT 0,
  status TEXT DEFAULT 'unpaid',
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _deleted INTEGER DEFAULT 0,
  data TEXT
);

CREATE INDEX IF NOT EXISTS idx_debts_patient ON debts(patient_name);
CREATE INDEX IF NOT EXISTS idx_debts_status ON debts(status);

-- م225 — فهرسُ تعبيرٍ على تاريخ الدَّين المخزَّن في المدوّنة.
--
-- لا عمودَ `date` في `debts` (بخلاف بقية الجداول)، فتقريرُ الديون الشهري
-- كان الاستعلامَ الوحيدَ الذي بقي يمسح الجدولَ كاملاً بعد م216: شرطُه
-- `json_extract(data,'\$.date') LIKE 'YYYY-MM%'` — و`LIKE` على تعبيرٍ لا
-- فهرسَ له إطلاقاً (قِيس عند 20 ألف صف: `SCAN debts`).
--
-- والفهرسُ على **نفسِ التعبير حرفياً** يجعل SQLite يستعمله متى استُعمل
-- التعبيرُ عينُه في شرطِ نطاق. ولذلك لا عمودَ جديدٌ ولا تغييرَ شكلِ صف:
-- إضافةُ فهرسٍ فقط، ويصل الأجهزةَ القائمةَ عند أول فتحٍ لأن المخطَّط
-- يُشغَّل في كل إقلاع (`bootstrapSchema`).
CREATE INDEX IF NOT EXISTS idx_debts_data_date
  ON debts(json_extract(data, '\$.date')) WHERE json_valid(data);

CREATE TABLE IF NOT EXISTS sync_queue (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  action TEXT NOT NULL,
  table_name TEXT NOT NULL,
  record_id TEXT,
  user_id TEXT,
  data TEXT,
  status TEXT DEFAULT 'pending',
  retries INTEGER DEFAULT 0,
  max_retries INTEGER DEFAULT 5,
  created_at TEXT DEFAULT (datetime('now')),
  last_attempt TEXT,
  error_msg TEXT
);

CREATE INDEX IF NOT EXISTS idx_sync_status ON sync_queue(status);
CREATE INDEX IF NOT EXISTS idx_sync_user ON sync_queue(user_id);

CREATE TABLE IF NOT EXISTS pending_uploads (
  id TEXT PRIMARY KEY,
  file_key TEXT NOT NULL,
  patient_name TEXT,
  file_path TEXT,
  file_size INTEGER DEFAULT 0,
  mime_type TEXT,
  status TEXT DEFAULT 'pending',
  retries INTEGER DEFAULT 0,
  max_retries INTEGER DEFAULT 5,
  created_at TEXT DEFAULT (datetime('now')),
  last_attempt TEXT,
  error_msg TEXT
);

CREATE INDEX IF NOT EXISTS idx_uploads_status ON pending_uploads(status);

CREATE TABLE IF NOT EXISTS sync_meta (
  key TEXT PRIMARY KEY,
  value TEXT,
  user_id TEXT,
  updated_at TEXT DEFAULT (datetime('now'))
);

CREATE INDEX IF NOT EXISTS idx_sync_meta_user ON sync_meta(user_id);

CREATE TABLE IF NOT EXISTS metadata (
  key TEXT PRIMARY KEY,
  value TEXT,
  updated_at TEXT DEFAULT (datetime('now'))
);

-- Phase 2: prosthetics as a first-class relational table (was missing).
CREATE TABLE IF NOT EXISTS prosthetics (
  id TEXT PRIMARY KEY,
  clinic_id TEXT,
  patient_name TEXT,
  date TEXT,
  type TEXT,
  amount REAL DEFAULT 0,
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _hlc TEXT,
  _deleted INTEGER DEFAULT 0,
  _dirty INTEGER DEFAULT 0,
  _origin TEXT,
  server_seq INTEGER,
  data TEXT
);
CREATE INDEX IF NOT EXISTS idx_pros_clinic_date ON prosthetics(clinic_id, date);
CREATE INDEX IF NOT EXISTS idx_pros_patient ON prosthetics(patient_name);
CREATE INDEX IF NOT EXISTS idx_pros_date ON prosthetics(date);
CREATE INDEX IF NOT EXISTS idx_pros_dirty ON prosthetics(_dirty);

-- Phase 2: settings as one row per key (field-level, never a single blob).
CREATE TABLE IF NOT EXISTS settings (
  id TEXT PRIMARY KEY,
  clinic_id TEXT,
  value TEXT,
  data TEXT,
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _hlc TEXT,
  _deleted INTEGER DEFAULT 0,
  _dirty INTEGER DEFAULT 0,
  _origin TEXT,
  server_seq INTEGER
);
CREATE INDEX IF NOT EXISTS idx_settings_clinic ON settings(clinic_id);

-- Phase 2: conflict log keeps the discarded side of every resolved conflict.
CREATE TABLE IF NOT EXISTS conflict_log (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  entity TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  local_json TEXT,
  remote_json TEXT,
  resolved_to TEXT,
  created_at TEXT DEFAULT (datetime('now')),
  -- م81 — هل عُرض هذا التعارض على المستخدم؟ بلا هذا العمود كان الجدول
  -- يكتب بلا قارئ: كل تعارض يُحسم صامتاً ويُدفن هنا إلى الأبد.
  seen INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_conflict_entity ON conflict_log(entity, entity_id);
CREATE INDEX IF NOT EXISTS idx_conflict_seen ON conflict_log(seen, id DESC);

-- ── م79 — سجلّ التدقيق: من فعل ماذا بأي سجلّ ومتى ──────────────────────
--
--  لماذا جدول منفصل ولم يكفِ `_audit` على الصف
--  ───────────────────────────────────────────
--  المصفوفة القائمة على الصف تسجّل **تغيّر الحقول فقط**، وتفتقر إلى ثلاثة
--  أمور يسأل عنها أي تدقيق تنظيمي:
--    • **من** — لا هوية فاعل إطلاقاً، فلا يُعرف من غيّر المبلغ.
--    • **الاطّلاع** — فتحُ ملف مريض لا يُسجَّل، وهو أكثر ما يُسأل عنه في
--      تحقيق تسريب: «من اطّلع على ملف فلان؟».
--    • **الثبات** — تعيش على الصف المتزامن، فمن يكتب الصف يعيد كتابة
--      تاريخه، وسقفها خمسون قيداً تُسقط الأقدم صامتةً.
--
--  هذا الجدول **يُضاف إليه ولا يُعدَّل ولا يُحذف منه** محلياً، ويُدفع إلى
--  جدول خادمي بسياسة إدراج فقط — فحتى المالك لا يُعيد كتابة التاريخ.
--
--  ⚠ لا أسماء مرضى هنا. `entity_id` معرّفٌ يكفي للربط، والاسم يتغيّر
--  فيصير السجلّ كاذباً. و`detail` مقصور على بنية غير شخصية (أسماء حقول،
--  أعداد) — لا نصوص حرّة.
CREATE TABLE IF NOT EXISTS audit_events (
  id TEXT PRIMARY KEY,
  at INTEGER NOT NULL,
  actor_uid TEXT,
  device_id TEXT,
  action TEXT NOT NULL,
  entity TEXT,
  entity_id TEXT,
  detail TEXT,
  pushed INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS idx_audit_pushed ON audit_events(pushed, at);
CREATE INDEX IF NOT EXISTS idx_audit_entity ON audit_events(entity, entity_id, at);

-- Queue System (نظام الدور): fully isolated from the rest of the app.
-- One row per queued/archived patient, scoped by clinic + date + period.
CREATE TABLE IF NOT EXISTS queue_patients (
  id TEXT PRIMARY KEY,
  clinic TEXT,
  clinic_id TEXT,
  date TEXT,
  period TEXT DEFAULT 'morning',
  seq INTEGER DEFAULT 0,
  patient_name TEXT,
  phone TEXT,
  status TEXT DEFAULT 'new',
  est_time TEXT,
  est_manual INTEGER DEFAULT 0,
  notes TEXT,
  state TEXT DEFAULT 'waiting',
  archive_seq INTEGER,
  entered_at TEXT,
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _hlc TEXT,
  _deleted INTEGER DEFAULT 0,
  _dirty INTEGER DEFAULT 0,
  _origin TEXT,
  server_seq INTEGER,
  owner_uid TEXT,
  data TEXT
);
CREATE INDEX IF NOT EXISTS idx_queue_scope ON queue_patients(clinic, date, period, state);
CREATE INDEX IF NOT EXISTS idx_queue_date ON queue_patients(date);
CREATE INDEX IF NOT EXISTS idx_queue_dirty ON queue_patients(_dirty);
CREATE INDEX IF NOT EXISTS idx_queue_owner ON queue_patients(owner_uid);

-- ── المصروفات (م — دفعة المصروفات): موظفون + بنود مصروفات ────────────────
--  كيانان جديدان يتزامنان عبر sync_rows العام (لا جدول خادم جديد: تحقّقنا أن
--  apply_changes بلا قائمة كيانات، والمفتاح (user_id, entity, id) نصّي حر).
--  يُنشآن هنا بكل أعمدة المزامنة أصلاً (كنمط prosthetics/queue_patients)،
--  فلا يحتاجان صفَّ [migrationTables]. وبفضل CREATE ... IF NOT EXISTS يجريان
--  على القواعد القائمة أيضاً عند أول إقلاع (bootstrapSchema يُنفَّذ كل مرة).
CREATE TABLE IF NOT EXISTS employees (
  id TEXT PRIMARY KEY,
  clinic_id TEXT,
  name TEXT,
  role TEXT,
  base_salary REAL DEFAULT 0,
  active INTEGER DEFAULT 1,
  sort INTEGER DEFAULT 0,
  note TEXT,
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _hlc TEXT,
  _deleted INTEGER DEFAULT 0,
  _dirty INTEGER DEFAULT 0,
  _origin TEXT,
  server_seq INTEGER,
  owner_uid TEXT,
  data TEXT
);
CREATE INDEX IF NOT EXISTS idx_employees_dirty ON employees(_dirty);
CREATE INDEX IF NOT EXISTS idx_employees_owner ON employees(owner_uid);

-- بند مصروف واحد. category ∈ (salary_withdrawal | cleaning | dental | other).
-- سحب الراتب = صفٌّ category='salary_withdrawal' مع employee_id وdate السحب،
-- فيدخل الإجمالي وطباعة اليوم مع بقية المصروفات باستعلام واحد.
CREATE TABLE IF NOT EXISTS expenses (
  id TEXT PRIMARY KEY,
  clinic_id TEXT,
  category TEXT,
  title TEXT,
  amount REAL DEFAULT 0,
  date TEXT,
  employee_id TEXT,
  payment TEXT,
  note TEXT,
  created_at TEXT DEFAULT (datetime('now')),
  updated_at TEXT DEFAULT (datetime('now')),
  _mod INTEGER DEFAULT 0,
  _hlc TEXT,
  _deleted INTEGER DEFAULT 0,
  _dirty INTEGER DEFAULT 0,
  _origin TEXT,
  server_seq INTEGER,
  owner_uid TEXT,
  data TEXT
);
CREATE INDEX IF NOT EXISTS idx_expenses_clinic_date ON expenses(clinic_id, date);
CREATE INDEX IF NOT EXISTS idx_expenses_cat_date ON expenses(category, date);
CREATE INDEX IF NOT EXISTS idx_expenses_employee ON expenses(employee_id);
CREATE INDEX IF NOT EXISTS idx_expenses_date ON expenses(date);
CREATE INDEX IF NOT EXISTS idx_expenses_dirty ON expenses(_dirty);
CREATE INDEX IF NOT EXISTS idx_expenses_owner ON expenses(owner_uid);

-- ══════════════════════════════════════════════════════════════════════
--  م389 — سجلُّ دمجِ الملفّات: اللقطةُ التي يُفكّ بها الدمج
-- ══════════════════════════════════════════════════════════════════════
--
--  🔴 **جدولٌ محليٌّ غيرُ متزامنٍ عن قصد** — وليس في `syncEntities`:
--   ① صفرُ تغييرٍ على الخادم (ولا إذنَ لتغييره).
--   ② صفرُ استهلاكٍ لمساحةِ حسابِ المالك (864.8ك من 1.0م — 86٪ مقيسٌ).
--   ③ ونتيجةُ الدمجِ نفسُها تتزامن طبيعياً كصفوفٍ أُعيدت تسميتُها.
--  ⚠️ واللازمُ المصرَّحُ به: فكُّ الدمج يعمل **من الجهاز الذي دمج** وحدَه.
--
--  و`payload` لقطةٌ JSON فيها: معرّفاتُ الصفوف المنقولةِ لكلِّ جدول ·
--  صفُّ الملفِّ الذاهبِ كاملاً · رقما الملفَّين قبل الدمج · وشريحتا
--  البطاقةِ الطبيةِ والخطةِ العلاجية للملفَّين.
CREATE TABLE IF NOT EXISTS merge_log (
  id TEXT PRIMARY KEY,
  created_at TEXT DEFAULT (datetime('now')),
  from_name TEXT,
  into_name TEXT,
  kept_code TEXT,
  payload TEXT,
  undone INTEGER DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_merge_log_undone ON merge_log(undone);


-- Any direct, repository, migration, sync or acknowledgement write invalidates
-- sparse-only provenance. A scoped transaction may restore it only after
-- proving the exact before/after revisions. Shared registry rows are never
-- marked; an identity rewrite also revokes child provenance.
CREATE TRIGGER IF NOT EXISTS active_cache_records_insert
AFTER INSERT ON records BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'records' AND row_id IN (NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_records_update
AFTER UPDATE ON records BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'records' AND row_id IN (OLD.id, NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_records_delete
AFTER DELETE ON records BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'records' AND row_id IN (OLD.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_prosthetics_insert
AFTER INSERT ON prosthetics BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'prosthetics' AND row_id IN (NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_prosthetics_update
AFTER UPDATE ON prosthetics BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'prosthetics' AND row_id IN (OLD.id, NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_prosthetics_delete
AFTER DELETE ON prosthetics BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'prosthetics' AND row_id IN (OLD.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_appointments_insert
AFTER INSERT ON appointments BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'appointments' AND row_id IN (NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_appointments_update
AFTER UPDATE ON appointments BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'appointments' AND row_id IN (OLD.id, NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_appointments_delete
AFTER DELETE ON appointments BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE entity = 'appointments' AND row_id IN (OLD.id);
END;
-- Canonical writes invalidate only an overlapping projection of the same owner.
CREATE TRIGGER IF NOT EXISTS independent_appointment_canonical_insert
AFTER INSERT ON appointments BEGIN
 DELETE FROM active_patient_appointment_snapshot WHERE owner_uid=NEW.owner_uid AND row_id=NEW.id;
END;
CREATE TRIGGER IF NOT EXISTS independent_appointment_canonical_update
AFTER UPDATE ON appointments BEGIN
 DELETE FROM active_patient_appointment_snapshot
  WHERE (owner_uid=OLD.owner_uid AND row_id=OLD.id) OR (owner_uid=NEW.owner_uid AND row_id=NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS independent_appointment_canonical_delete
AFTER DELETE ON appointments BEGIN
 DELETE FROM active_patient_appointment_snapshot WHERE owner_uid=OLD.owner_uid AND row_id=OLD.id;
END;

CREATE TRIGGER IF NOT EXISTS active_cache_patients_insert
AFTER INSERT ON patients BEGIN
 DELETE FROM active_patient_cache_provenance WHERE patient_id IN (NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_patients_update
AFTER UPDATE ON patients BEGIN
 DELETE FROM active_patient_cache_provenance WHERE patient_id IN (OLD.id, NEW.id);
END;
CREATE TRIGGER IF NOT EXISTS active_cache_patients_delete
AFTER DELETE ON patients BEGIN
 DELETE FROM active_patient_cache_provenance WHERE patient_id IN (OLD.id);
END;

CREATE TRIGGER IF NOT EXISTS active_cache_generation_update
AFTER UPDATE ON active_patient_cache_activity
WHEN OLD.generation <> NEW.generation OR OLD.owner_uid <> NEW.owner_uid
 OR OLD.clinic_id <> NEW.clinic_id OR OLD.patient_id <> NEW.patient_id BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE owner_uid = OLD.owner_uid AND clinic_id = OLD.clinic_id
   AND patient_id = OLD.patient_id AND generation = OLD.generation;
END;
CREATE TRIGGER IF NOT EXISTS active_cache_generation_delete
AFTER DELETE ON active_patient_cache_activity BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE owner_uid = OLD.owner_uid AND clinic_id = OLD.clinic_id
   AND patient_id = OLD.patient_id AND generation = OLD.generation;
END;
CREATE TRIGGER IF NOT EXISTS active_cache_generation_insert
AFTER INSERT ON active_patient_cache_activity BEGIN
 DELETE FROM active_patient_cache_provenance
  WHERE owner_uid = NEW.owner_uid AND clinic_id = NEW.clinic_id
   AND patient_id = NEW.patient_id AND generation <> NEW.generation;
END;
''';

/// The 15 relational tables created by [schemaSql] (used by parity tests).
const List<String> expectedTables = [
  'patients', 'appointments', 'xrays', 'records', 'debts',
  'sync_queue', 'pending_uploads', 'sync_meta', 'metadata',
  'prosthetics', 'settings', 'conflict_log', 'queue_patients',
  'employees', 'expenses',
];

// ── Additive, idempotent migration definitions (verbatim port) ─────────────

/// Sync/isolation columns ALTER-added to pre-Phase-2 tables.
const List<String> syncColumns = [
  'clinic_id TEXT',
  '_hlc TEXT',
  '_dirty INTEGER DEFAULT 0',
  '_origin TEXT',
  'server_seq INTEGER',
  'owner_uid TEXT',
];

/// Tables that receive the [syncColumns].
const List<String> migrationTables = [
  'patients', 'appointments', 'records', 'debts',
  'xrays', 'prosthetics', 'settings', 'queue_patients',
];

/// Indexes for the dirty/owner/clinic columns (idempotent).
const List<String> migrationIndexes = [
  'CREATE INDEX IF NOT EXISTS idx_patients_dirty ON patients(_dirty)',
  'CREATE INDEX IF NOT EXISTS idx_records_dirty ON records(_dirty)',
  'CREATE INDEX IF NOT EXISTS idx_appts_dirty ON appointments(_dirty)',
  'CREATE INDEX IF NOT EXISTS idx_debts_dirty ON debts(_dirty)',
  'CREATE INDEX IF NOT EXISTS idx_patients_owner ON patients(owner_uid)',
  'CREATE INDEX IF NOT EXISTS idx_records_owner ON records(owner_uid)',
  'CREATE INDEX IF NOT EXISTS idx_pros_owner ON prosthetics(owner_uid)',
  'CREATE INDEX IF NOT EXISTS idx_appts_owner ON appointments(owner_uid)',
  'CREATE INDEX IF NOT EXISTS idx_debts_owner ON debts(owner_uid)',
  'CREATE INDEX IF NOT EXISTS idx_xrays_owner ON xrays(owner_uid)',
  'CREATE INDEX IF NOT EXISTS idx_settings_owner ON settings(owner_uid)',
  'CREATE INDEX IF NOT EXISTS idx_appts_clinic_date ON appointments(clinic_id, date)',
  'CREATE INDEX IF NOT EXISTS idx_xrays_clinic ON xrays(clinic_id)',
  // م355/أ — قراءةُ المصغّرة من الصف (`getThumbnail`) وحرّاسُ الرفع يسألون
  // `WHERE file_key = ?` بلا فهرسٍ ⇒ مسحٌ كاملٌ لكل بلاطة. إضافةٌ آمنة.
  'CREATE INDEX IF NOT EXISTS idx_xrays_file_key ON xrays(file_key)',
  // م469 — `getDirtyRows` يسأل `WHERE _dirty = 1` على الأشعة 3–4 مرّاتٍ في
  // كلِّ دورة مزامنة، ولم يكن لها وحدَها فهرسُ `_dirty` (السجلاتُ والمرضى
  // والمواعيد والديون لها) ⇒ مسحٌ كاملٌ يمرّ بصفحات المصغّرات المضمَّنة.
  'CREATE INDEX IF NOT EXISTS idx_xrays_dirty ON xrays(_dirty)',
];

/// Phase 1b: entities whose sync flags are promoted from the `data` blob.
const List<String> phase1bTables = ['patients', 'appointments', 'debts'];
const List<String> phase1bTextCols = ['_hlc', '_origin', 'server_seq', 'clinic_id'];

/// دفعة صفر/د (م66) — الجداول التي فاتها ردم علم التعديل.
///
/// `records` و`xrays` أُضيف لهما `_dirty` بـ ALTER بقيمة افتراضية صفر، لكن
/// ردم المرحلة 1ب غطّى patients/appointments/debts فقط. فصفٌّ قديم (من تطبيق
/// Vue أو ما قبل الهجرة) يحمل `_dirty:1` داخل كتلته يحصل على عمودٍ = 0،
/// فيستبعده مسار الدفع السريع `WHERE _dirty = 1` ولا يُرفع **أبداً** بينما
/// الواجهة تعرضه «بانتظار المزامنة» — زيارات وأشعة تُفقد بصمت.
///
/// يُردَم بعلمٍ منفصل كي يسري على النسخ القائمة التي ثبّتت علم 1ب سابقاً.
/// (prosthetics/queue_patients/settings عمودها في المخطط الأساس فلا فجوة
/// لديها، لكن إدراجها آمن — حرّاس WHERE تجعلها بلا أثر.)
const List<String> phase1bRestTables = [
  'records', 'xrays', 'prosthetics', 'queue_patients',
];

/// Phase 2a: hot financial columns promoted on `records`.
const List<(String, String)> hotRecordColumns = [
  ('payment', 'TEXT'),
  ('isDebt', 'INTEGER'),
  ('isPros', 'INTEGER'),
  ('isDebtPayment', 'INTEGER'),
  ('debtId', 'TEXT'),
];

/// Phase 4.1: stable patient_id link column tables.
const List<String> pidTables = [
  'patients', 'appointments', 'records', 'debts', 'prosthetics', 'xrays',
];
const List<String> pidChildTables = [
  'appointments', 'records', 'debts', 'prosthetics', 'xrays',
];

/// One-time migration guard flags (metadata table).
abstract final class MigrationFlags {
  static const phase1b = 'phase1b_sync_cols_backfilled';
  static const phase1bRest = 'phase1b_rest_dirty_backfilled'; // م66/دفعة صفر-د
  static const phase2a = 'phase2a_record_cols_backfilled';
  static const phase41 = 'phase41_patient_id_backfilled';
  static const phaseA = 'phoneA_identity_backfilled';
  static const phaseH = 'phaseH_clinic_scope_backfilled';
  static const phase42 = 'phase42_fts_built';

  /// م306/ي-5 — فهرسُ الثلاثيات (بحثُ المقاطع في أيِّ موضع).
  static const phase43 = 'phase43_trigram_built';

  /// م382 — 🔴 **إصلاحُ عمود `patient_name` المتخلّف عن الاسم المعروض.**
  ///
  ///   قبل م380 كانت إعادةُ التسمية تكتب `data.name` **ولا تلمس العمود**
  ///   (`base_repository` يملؤه مرّةً واحدةً فقط، و`pull.dart` كذلك). فكلُّ
  ///   مريضٍ أُعيدت تسميتُه **قبل** 2308 بقيت صفوفُه بعمودٍ قديم:
  ///     • الملخّصُ الماليُّ يراها (يقرأ `r['name']` من الحمولة) ✅
  ///     • وسجلاتُ الملفِّ لا تراها (`WHERE patient_name = ?`) ❌
  ///   وهو بلاغُ المالك «1,250 ما طلعت بالسجلات» حرفياً.
  ///
  ///   🔴 وم380 **تمنع الانكسارَ مستقبلاً ولا تُصلح ما انكسر** — فهذا
  ///   الإصلاحُ لِما مضى، مرّةً واحدةً.
  static const phase382 = 'phase382_patient_name_column_repaired';
}

/// م306/ي-5 — فهرسُ **الثلاثيات** لأسماء المرضى: بحثُ مقطعٍ في أيِّ موضع.
///
/// ## لماذا فهرسٌ ثانٍ ولم يكفِ `patients_fts`
///
/// م305 قاس الفجوةَ على 7,500 مريضاً: `patients_fts` مبنيٌّ بـ`unicode61`
/// فيطابق **بادئاتِ الكلمات** وحدَها. والبحثُ الحاليُّ أوّلُ شرطٍ فيه
/// `n.contains(q)` — مقطعٌ في **أيِّ** موضع. فالفرقُ مقيسٌ لا متوقَّع:
///
/// | ما يكتبه المالك | الحالي | `unicode61` |
/// |---|---|---|
/// | بادئةُ الاسم | 758 | 758 ✅ |
/// | **مقطعٌ من وسطِ كلمة** | 758 | **0** 🔴 |
///
/// ⇒ وصلُ الفهرس القائم كما هو **يُخفي مرضى موجودين**. ومُقطِّعُ الثلاثيات
/// يطابق أيَّ مقطعٍ بطولِ ثلاثةٍ فأكثر — وهي **دلالةُ `contains` نفسُها**.
///
/// 🔴 **ولا يُلمس `patients_fts`**: يبقى كما هو لمن يستعمله، ويُضاف هذا
/// إلى جانبه. وهما **مشتقّان من نفسِ العمود بنفسِ التطبيع** (`arNormSql`)
/// وتبنيهما القاعدةُ بمحفّزاتها ⇒ **لا مصدرَ حقيقةٍ ثانياً يتقادم**.
///
/// ⚠️ **وحدُّ الثلاثة أحرفٍ بنيويٌّ في FTS5**: استعلامٌ أقصرُ لا يُخدَم
/// بهذا الفهرس، فيبقى لمساره القديم. وذاك مطابقٌ للسلوك الحالي لا انتقاصٌ
/// منه: `fuzzyMatch` نفسُها تفرّع عند `q.length <= 2`.
List<String> patientsTrigramStatements() {
  final norm = arNormSql('new.name');
  return [
    '''CREATE VIRTUAL TABLE IF NOT EXISTS patients_tri USING fts5(
         pid UNINDEXED, norm, tokenize = 'trigram'
       );''',
    '''CREATE TRIGGER IF NOT EXISTS patients_tri_ai AFTER INSERT ON patients BEGIN
         INSERT INTO patients_tri(pid, norm) VALUES (new.id, $norm);
       END;''',
    '''CREATE TRIGGER IF NOT EXISTS patients_tri_au AFTER UPDATE OF name, id ON patients
       WHEN NEW.name IS NOT OLD.name OR NEW.id IS NOT OLD.id BEGIN
         DELETE FROM patients_tri WHERE pid = old.id;
         INSERT INTO patients_tri(pid, norm) VALUES (new.id, $norm);
       END;''',
    '''CREATE TRIGGER IF NOT EXISTS patients_tri_ad AFTER DELETE ON patients BEGIN
         DELETE FROM patients_tri WHERE pid = old.id;
       END;''',
  ];
}

/// Build the FTS5 DDL (virtual table + triggers) using the shared arNorm SQL.
/// Verbatim port of `ftsStatements()` in schema.js.
List<String> ftsStatements() {
  final norm = arNormSql('new.name');
  return [
    '''CREATE VIRTUAL TABLE IF NOT EXISTS patients_fts USING fts5(
         pid UNINDEXED, norm, tokenize = 'unicode61 remove_diacritics 2'
       );''',
    '''CREATE TRIGGER IF NOT EXISTS patients_fts_ai AFTER INSERT ON patients BEGIN
         INSERT INTO patients_fts(pid, norm) VALUES (new.id, $norm);
       END;''',
    '''CREATE TRIGGER IF NOT EXISTS patients_fts_au AFTER UPDATE OF name, id ON patients
       WHEN NEW.name IS NOT OLD.name OR NEW.id IS NOT OLD.id BEGIN
         DELETE FROM patients_fts WHERE pid = old.id;
         INSERT INTO patients_fts(pid, norm) VALUES (new.id, $norm);
       END;''',
    '''CREATE TRIGGER IF NOT EXISTS patients_fts_ad AFTER DELETE ON patients BEGIN
         DELETE FROM patients_fts WHERE pid = old.id;
       END;''',
  ];
}

// ═══════════════════════════════════════════════════════════════════════════
//  S4 — لقطاتُ المال الشهرية (محليةٌ فقط · لا تُزامَن أبداً)
// ═══════════════════════════════════════════════════════════════════════════

/// ثابتُ نسخةِ الحساب. يُرفع عند أيِّ تغييرِ صيغةٍ في profits_logic /
/// treasury_logic / month_stats فتسقط كلُّ اللقطاتِ القديمة (تُعدّ قديمة).
/// (يُقرأ أيضاً في [MoneySnapshotService] — مصدرٌ واحد.)
/// النسخة 3 حد منشأ جديد؛ النسختان 1 و2 تاريخيتان وغير موثوقتين لهذا الحد.
const int kMoneySnapshotCalcVersion = 3;

/// جدولا اللقطات + محفِّزاتُ الإبطال. **تُشغَّل بعد الهجرات** (أعمدةُ
/// `records.payment/debtId` الساخنة تُضاف بالهجرة، ومحفّزٌ يشير إلى عمودٍ
/// غائبٍ يُفسد كلَّ كتابة) — لذلك تُستدعى من `runMigrations` لا من [schemaSql]
/// (الذي يبقى نسخةً حرفيةً من الأصل).
///
/// ## قرارات الإبطال (الأمانُ أولاً)
///
/// * الإبطالُ **للشهر كلِّه بكلِّ مفاتيحه** (`*` وكلُّ العيادات) — خشنٌ عمداً.
/// * `records`: تاريخُ الصفّ **القديمُ والجديد** + شهرُ `incomeDate` (إيرادُ
///   التحاليل يُحتسب بيوم الدخل) القديمُ والجديد.
/// * `debts`: لا يتغيّر رقمٌ مخزَّنٌ إلا بتغيّر `type` (isProsDebtPay) أو
///   الحذف/الإدراج/تاريخ الدَّين؛ والمتبقّي `debtRem` **لا يُخزَّن أصلاً**
///   فدفعةٌ جديدةٌ لا تُبطل شيئاً. ويُبطَل **كلُّ شهرٍ فيه سجلٌّ يشير إلى الدَّين**
///   (`records.debtId`) ولو بعيداً عن تاريخه.
/// * تغييرُ النسبةِ الحيّة `doctorPct` لا محفّزَ له: كلُّ لقطةٍ تحمل النسبةَ
///   التي بُنيت بها و`uses_fallback`، وتُرفض عند القراءة إن اختلفت النسبةُ
///   الحاليةُ والصفوفُ تعتمد عليها (انظر MoneySnapshotService.readValid).
/// * `money_snapshot_ctl.suspend`: لا يُرفع إلا داخل معاملةِ إخلاءٍ مستقبلية
///   عبر `MoneySnapshotService.runWithTriggersSuspended` (يرفض خارج معاملة).
/// جدولُ التحكّم (علم التوقيف). يُنشأ **قبل** أيِّ محفّزٍ يقرؤه (patient_activity
/// ومحفّزات اللقطات) — وإلا فشلت كتابةُ الصفوف.
List<String> moneySnapshotCtlStatements() => const [
      '''CREATE TABLE IF NOT EXISTS money_snapshot_ctl (
  k TEXT PRIMARY KEY,
  v INTEGER
) WITHOUT ROWID;''',
      // فكُّ التعليق: لا يبقى توقيفٌ عالقٌ من انهيارٍ سابق.
      "INSERT OR REPLACE INTO money_snapshot_ctl(k, v) VALUES ('suspend', 0);",
    ];

/// أسماءُ محفّزات اللقطات المتوقَّعة (يتحقّق منها readValid).
List<String> moneySnapshotTriggerNames() => [
      for (final s in moneySnapshotStatements())
        if (RegExp(r'CREATE TRIGGER IF NOT EXISTS (\w+)').firstMatch(s)
            case final m?)
          m.group(1)!,
    ];

List<String> moneySnapshotStatements() {
  // محرفٌ مفرَد: شهرُ تاريخِ العمود ( YYYY-MM ).
  String m(String col) => 'substr($col,1,7)';
  // شهرُ حقلٍ داخل الكتلة، بحارس json_valid (json_extract يرمي على JSON فاسد
  // وكان سيُسقط كتابةَ الصفّ نفسِها).
  String jm(String row, String path) =>
      "substr(CASE WHEN json_valid($row.data) THEN json_extract($row.data,'\$.$path') END,1,7)";
  const notSuspended =
      "(SELECT v FROM money_snapshot_ctl WHERE k='suspend') IS NOT 1";
  const upd = 'UPDATE money_snapshots SET stale = 1 WHERE stale = 0 AND ';

  // الصفُّ يمسّ المال إن تغيّر أيٌّ من هذه الأعمدة أو الكتلة.
  String changed(List<String> cols) => [
        for (final c in cols) 'OLD.$c IS NOT NEW.$c',
        'OLD.data IS NOT NEW.data',
      ].join(' OR ');

  // أشهرُ صفٍّ (قديمة/جديدة) لجدولٍ بعمود date.
  String rowMonths(String row, {bool income = false}) => [
        m('$row.date'),
        if (income) jm(row, 'incomeDate'),
      ].join(', ');

  final out = <String>[
    ...moneySnapshotCtlStatements(),
    '''CREATE TABLE IF NOT EXISTS money_snapshots (
  owner_uid TEXT NOT NULL DEFAULT '',
  clinic_key TEXT NOT NULL,
  month TEXT NOT NULL,
  calc_version INTEGER NOT NULL,
  fields TEXT NOT NULL,
  uses_fallback INTEGER NOT NULL DEFAULT 0,
  doctor_pct REAL,
  built_at INTEGER NOT NULL,
  stale INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (owner_uid, clinic_key, month)
) WITHOUT ROWID;''',
    'CREATE INDEX IF NOT EXISTS idx_money_snapshots_month '
        'ON money_snapshots(month);',
  ];

  void table(String t, String abbr, List<String> cols, {bool income = false}) {
    out.addAll([
      '''CREATE TRIGGER IF NOT EXISTS trg_ms_${abbr}_ai AFTER INSERT ON $t
WHEN $notSuspended
BEGIN ${upd}month IN (${rowMonths('NEW', income: income)}); END;''',
      '''CREATE TRIGGER IF NOT EXISTS trg_ms_${abbr}_au AFTER UPDATE ON $t
WHEN $notSuspended AND (${changed(cols)})
BEGIN ${upd}month IN (${rowMonths('OLD', income: income)}, ${rowMonths('NEW', income: income)}); END;''',
      '''CREATE TRIGGER IF NOT EXISTS trg_ms_${abbr}_ad AFTER DELETE ON $t
WHEN $notSuspended
BEGIN ${upd}month IN (${rowMonths('OLD', income: income)}); END;''',
    ]);
  }

  table(
      'records',
      'rec',
      [
        'date', 'amount', 'clinic', 'service', 'payment', 'isDebt', 'isPros',
        'isDebtPayment', 'debtId', '_deleted',
      ],
      income: true);
  table('prosthetics', 'pro', ['date', 'amount', 'type', '_deleted']);
  table('expenses', 'exp', ['date', 'amount', 'payment', '_deleted']);

  // الديون: لا عمودَ تاريخٍ — التاريخُ والنوعُ في الكتلة.
  String debtUpd(String row) =>
      '$upd(month IN (${jm(row, 'date')}) '
      'OR month IN (SELECT substr(date,1,7) FROM records WHERE debtId = $row.id));';
  String debtType(String row) =>
      "CASE WHEN json_valid($row.data) THEN json_extract($row.data,'\$.type') END";
  out.addAll([
    '''CREATE TRIGGER IF NOT EXISTS trg_ms_debt_ai AFTER INSERT ON debts
WHEN $notSuspended
BEGIN ${debtUpd('NEW')} END;''',
    '''CREATE TRIGGER IF NOT EXISTS trg_ms_debt_au AFTER UPDATE ON debts
WHEN $notSuspended AND (OLD._deleted IS NOT NEW._deleted OR OLD.id IS NOT NEW.id
  OR ${debtType('OLD')} IS NOT ${debtType('NEW')}
  OR ${jm('OLD', 'date')} IS NOT ${jm('NEW', 'date')})
BEGIN ${debtUpd('OLD')} ${debtUpd('NEW')}
UPDATE money_snapshots SET stale = 1 WHERE stale = 0
  AND (OLD._deleted IS NOT NEW._deleted OR ${debtType('OLD')} IS NOT ${debtType('NEW')})
  AND month >= MIN(COALESCE(${jm('OLD', 'date')}, ''), COALESCE(${jm('NEW', 'date')}, ''));
END;''',
    '''CREATE TRIGGER IF NOT EXISTS trg_ms_debt_ad AFTER DELETE ON debts
WHEN $notSuspended
BEGIN ${debtUpd('OLD')}
UPDATE money_snapshots SET stale = 1 WHERE stale = 0
  AND month >= COALESCE(${jm('OLD', 'date')}, '');
END;''',
  ]);
  // ترقيةُ أجسام المحفّزات: DROP ثم CREATE (IF NOT EXISTS لا يُحدّث الجسم).
  final withDrops = <String>[];
  for (final st in out) {
    final mm = RegExp(r'CREATE TRIGGER IF NOT EXISTS (\w+)').firstMatch(st);
    if (mm != null) withDrops.add('DROP TRIGGER IF EXISTS ${mm.group(1)};');
    withDrops.add(st);
  }
  out
    ..clear()
    ..addAll(withDrops);
  return out;
}
